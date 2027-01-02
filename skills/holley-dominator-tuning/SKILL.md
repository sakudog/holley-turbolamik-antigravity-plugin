---
name: holley-dominator-tuning
description: >-
  Analyze Holley EFI V6 datalogs (.csv, .dl, .dlz) for Holley Dominator, HP,
  and Terminator X/Max ECUs—including native dual-wideband Bank 1/Bank 2
  balance, Flex-Fuel-safe Lambda VE/Base Fuel corrections, Gen V L8T fast-burn
  spark/VVT audits, DBW idle & electric-fan inrush diagnostics (-AuditEvents),
  0-100 Log Health Scorecard, and integrated TurboLamik V10.76+/V10.77 CAN Bus 2
  (IDs 1824 & 1825) ZF 8HP shift/slip/torque-reduction audits. Use whenever the
  user uploads or references a Holley .gcfg, .dl, .dlz, or .csv datalog or asks
  for Holley EFI fueling, ignition, VVT, idle, or CAN shift-cut tuning.
---

# Holley EFI V6 Log & Calibration Tuning Skill

This skill analyzes Holley EFI V6 datalogs (Dominator, HP, Terminator X/Max) directly using the bundled Windows PowerShell/C# toolkit (`scripts/parse_holley_log.ps1` and `scripts/calc_holley_ve.ps1`) — zero Python dependencies required. For Holley fueling equations, CAN Bus 2 IDs `1824`/`1825`, and Gen V L8T baselines, read [holley_tuning_reference.md](./references/holley_tuning_reference.md).

## Workspace Directory Convention
Maintain the unified folder structure locally (`<ProjectDir>\`) and in optional Google Drive backups:
- **`\LOGS`** — Holley `.dl` / `.dlz` / `.csv` datalogs (and TunerPro `.xdl`/`.csv` logs)
- **`\TUNES\HOLLEY`** — Baseline and versioned `.hefi` / `.gcfg` calibrations (NEVER overwrite baselines)
- **`\TUNES\TURBOLAMIK`** — Baseline and versioned `.bin` calibrations + matching `.xdf`/`.adx`
- **`\CONFIGS`** — Holley I/O, CAN Bus 2, Advanced Ign Retard ICF templates & datalog configs
- **`\ARTIFACTS`** — Analysis reports (`.md`), paste-ready TSV grids, summary JSONs, telemetry charts
- **`HOLLEY & TURBOLAMIK CHANGE SOURCE`** (Optional Google Sheet at project root)

## Workflow

### Step 0: Vehicle Profile & Platform Intake Check (ALWAYS FIRST ON A NEW BUILD)
Confirm the 6 physical blocks from [VEHICLE_PROFILE.md](../../../VEHICLE_PROFILE.md):
1. **Engine Architecture & Combustion Chamber:** Note Gen V **L8T / LT** fast-burn chambers (want `~4–6°` LESS WOT timing than Gen III/IV LS!) vs. LS vs. SBC/BBC, plus **VVT status** (`Locked/Deleted` vs. `Active via Holley VVT ICF`), cam specs, and DBW throttle body.
2. **ECU, Injectors & Fuel System:** Dominator vs. HP vs. Terminator X, **Dual O2 (`O2 #1` & `O2 #2`)** vs. single, injector flow/deadtime table source, FPR type (`1:1 manifold-referenced` vs. `fixed`), fuel pressure sensor, pump octane vs. Flex Fuel.
3. **Exhaust & Cats:** Long-tube headers/dual exhaust, **catted vs. catless** (enforces cat-safe ignition-retard shift cuts instead of raw ignition-drop cuts!), wideband bung position (`pre-cat` vs. `post-cat`).
4. **TurboLamik 8HP CAN Integration:** Confirm **TurboLamik V10.76+ / V10.77** wired to **Holley CAN Bus 2 (`50 Hz`, `IDs 1824 & 1825`)** with TurboLamik I/O + Advanced Ignition Retard (`TQ Reduction TCU × MAP`) ICFs imported.
5. **Drivetrain:** 8HP variant (`8HP45`/`70`/`75`/`90`), converter stall, rear gear, tire diameter, VSS source.
6. **Cooling Fans & Idle Loads:** `PWM soft-start` vs. `On/Off high-inrush relays`, A/C input, alternator voltage stability.

### Step 1: Parse the Holley Datalog
Run `scripts/parse_holley_log.ps1` on the datalog:

```powershell
$parser = "$env:USERPROFILE\.gemini\config\plugins\holley-turbolamik-tuning\skills\holley-dominator-tuning\scripts\parse_holley_log.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File $parser -Path "<path-to-log.csv>" -AuditEvents -JsonSummaryOut "<scratch>\summary.json"
```

**Key options:**
- `-Path "<file>"` — Supports Holley V6 `.csv` exports directly. If passed a raw binary `.dl` / `.dlz`, detects the header/format and instructs exporting CSV from Holley EFI V6 Datalog Viewer (`File → Export to CSV`) until that build's binary channel layout is verified.
- `-MinClt 160` — Minimum coolant temp (°F, auto-detects °C if logged metric; default `160°F` / `71°C`) for steady-state fueling histograms.
- `-MaxDTps 3.0` / `-MaxDMap 8.0` — Transient exclusion thresholds per sample.
- `-PostCatOffset <lambda>` — Optional post-high-flow-cat wideband lean bias (`0.020–0.035 λ`) applied strictly under WOT/high-load without altering stoich cruise readings.
- `-WbLagMs <auto|0|int>` — Wideband exhaust transport-lag shift in ms (default `150` ms at cruise/WOT, `0` to disable).
- `-IncludeLearnInError` — Include active `Learn %` in Total Fuel Error (default `true`; pass `-IncludeLearnInError:$false` ONLY if the user already transferred Learn to Base Fuel and did not zero Learn).
- `-AuditEvents` — Forensic `-2.0 s..+1.0 s` traces around stalls, low-RPM dips (`< 600 RPM`), Fan-ON events, Park↔Gear transitions, and 8HP WOT shifts.
- `-ComparePrev "<prev_summary.json>"` — Side-by-side revision convergence diff (Health Score, Mean CL+Learn Error, B1–B2 Split, WOT Lambda, WOT Fuel Pressure, WOT Knock, Peak IDC, Peak 8HP Slip).
- `-ExportCsv "<normalized.csv>"` — Export clean normalized telemetry for charting.

### Step 2: Apply Holley Fuel Model & True Lambda Math (CRITICAL)
Holley EFI V6 uses a **VE (or lb/hr Base Fuel Flow) × Target AFR/Lambda** model with two active trim layers (**Closed Loop Comp %** and **Learn %**):
- **Always convert gas-scale AFR channels to true Lambda ($\lambda = \text{AFR} / \text{Stoich}_{\text{scale}}$)** before computing error so Flex Fuel ethanol blends never corrupt fueling math.
- **Total Fuel / VE Error %** (steady-state gated: warm CLT, no DFCO + `0.8 s` settling, no AE + `0.5 s` settling, no rev/shift/boost cuts, valid O2 `0.65–1.35 λ`, low `dTPS`/`dMAP`):
  $$\text{Total Fuel Error \%} = \left[\left(1 + \frac{\text{CLComp \%} + \text{Learn \%}}{100}\right) \times \left(\frac{\lambda_{\text{meas}}}{\lambda_{\text{target}}}\right) - 1\right] \times 100$$
- **Never Double-Count `Learn %`:** Verify whether the user has already clicked **Transfer Learn to Base** in Holley V6 before applying `calc_holley_ve.ps1`!
- **Dual-Wideband Balance (Dominator):** Track `O2 #1 (Bank 1)` vs. `O2 #2 (Bank 2)` separately. Flag any steady split **`> 4%`** (long-tube collector leak, individual cylinder/injector issue, or faulty O2 sensor) before trusting averaged fuel corrections.

### Step 3: Calculate Damped Paste-Ready Base Fuel / VE Table Updates
When the user exports or copies their current Base Fuel / VE grid from Holley V6 into a TSV (rows = MAP/Load, cols = RPM):

```powershell
$veCalc = "$env:USERPROFILE\.gemini\config\plugins\holley-turbolamik-tuning\skills\holley-dominator-tuning\scripts\calc_holley_ve.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File $veCalc `
  -BeforeTsv "<scratch>\fuel_before.tsv" `
  -SummaryJson "<scratch>\summary.json" `
  -Damping 0.65 `
  -MinHits 8 `
  -DeadbandPct 1.5 `
  -MaxStepPct 12.0 `
  -OutTsv "<scratch>\fuel_after.tsv" `
  -CopyToClipboard
```
- Always verify **Y-axis orientation** (highest MAP at top vs. bottom in Holley V6) and units (`VE %` vs. `lb/hr`) before instructing the user to paste into Holley EFI V6 and **Save As** a new versioned `.hefi`/`.gcfg`.

### Step 3b: Safe Live Holley EFI V6 `.hefi` Editing on Windows (`holley_v6_ui.ps1`)
When Holley EFI V6 (`6.0 Build 400+`) is installed locally on Windows, use `scripts/holley_v6_ui.ps1` to audit and edit `.hefi` files safely without ever touching the baseline file:

```powershell
$ui = "$env:USERPROFILE\.gemini\config\plugins\holley-turbolamik-tuning\skills\holley-dominator-tuning\scripts\holley_v6_ui.ps1"

# 1. Copy baseline safely to a new versioned file and open ONLY the copy
powershell -NoProfile -ExecutionPolicy Bypass -File $ui -Action launch-copy -BaseHefi "<Base.hefi>" -OutHefi "<Build_V01_Holley.hefi>"

# 2. Navigate ICFs (Fuel, System, Spark, IO, DBW, Advanced) & buttons, paste TSV grids with {ESC} guard + screenshot verification
powershell -NoProfile -ExecutionPolicy Bypass -File $ui -Action click-icf -Icf Fuel
powershell -NoProfile -ExecutionPolicy Bypass -File $ui -Action click-button -ButtonText "Target A/F Ratio"
powershell -NoProfile -ExecutionPolicy Bypass -File $ui -Action paste-grid -TsvPath "<wot_afr.tsv>" -GridMode grid17 -ScreenshotOut "<after_afr.png>"

# 3. Verified MFC ID_FILE_SAVE (57603) — blocks on Unmapped I/O modals & verifies baseline untouched + byte diff
powershell -NoProfile -ExecutionPolicy Bypass -File $ui -Action save -BaseHefi "<Base.hefi>" -OutHefi "<Build_V01_Holley.hefi>"
```

**Mandatory Pre-WOT & Cold-Start Checks Inside `.hefi`:**
- **Pre-WOT Gate (Critical on 0-Knock-Sensor Gen V L8T/LT):** Verify `Target A/F Ratio` (`95–105 kPa` → `12.4–12.6 AFR` / `0.84–0.86 λ` on 93 octane NA — never `13.1+ AFR`), `Base Timing Table` (`20–23°` Gen V pump gas), `Spark Modifiers` (`Timing vs CTS` & `Timing vs MAT`), `Ignition Parameters → Main Over-Rev` (`≥ 300 RPM` above TurboLamik 100% TPS upshift), and `Basic I/O → Secondary Fuel Pump` (`65–70% TPS` pre-WOT spin-up). Never enable unmapped `Basic I/O` outputs (e.g., unpinned `A/C Shutdown`), which trigger Holley's `Unmapped I/O` save warning.
- **Big-Injector Cold-Start Triple-Flood & `IAC Parked` Hold-Cap Autopsy:** On large port injectors (`1000–1650cc`) and cammed builds, inspect BOTH fueling and startup airflow:
  1. **Triple-Flood Fueling:** (a) `Engine Parameters → Fuel Prime Percent` (often inflated to `150–180%`, cut to `100%`), (b) `Startup Enrichment → Cranking Fuel (lb/hr)`, and (c) `Startup Enrichment → After Start Enrichment (%)`. Always check post-decay (`35–90 s`) Closed Loop Comp from `parse_holley_log.ps1` before touching `Fuel Modifiers → Coolant Temp Enrichment`.
  2. **Cold-Start `IAC Parked` Hold-Cap Stumble:** If a cold start fires cleanly with near-zero CL Comp (`-2%..+2%`) yet drops to `450–600 RPM` for 2–4 seconds before abruptly snapping up to target idle when `IAC Position` jumps `+15–20%`, fueling is NOT the cause — `Idle Settings → IAC Parked` is capped too low for the cam's cold air demand and held frozen by `Startup IAC Hold Time` (`3.0 s`). Raise cold `IAC Parked` (`-40..140°F`) to match the post-release IAC % while leaving warm (`160–260°F`) untouched, and shorten `Startup IAC Hold Time` (`3.0 → 0.8 s`) + `Decay Time` (`4.0 → 2.0 s`).
- **WOT Fuel Pressure Drop (Tank Slosh vs. Fixed Non-Vac-Ref FPR):** On NA builds with a fixed non-vacuum-referenced FPR (`~58–60 psi`), manifold vacuum is `~0 inHg` at WOT (so adding a vacuum reference adds `0 psi` at WOT). If WOT FuelP plunges `> 4–6 psi` mid-pull despite healthy dual-pump activation (`>= 65% TPS`), verify fuel tank level (`> 1/3` tank) first to rule out pickup slosh before diagnosing pumps or regulator.
- **Holley `Learn Table (%)` vs. Base Fuel Discipline:** Remind owners that Holley's active `Learn Table (%)` is already applied live during a log (`Closed Loop Comp` + `Learn` = total trim), so they should NOT click **Transfer Learning to Base** mid-tuning before uploading logs. When baking cleaned VE updates directly into Base Fuel, always clear the Learn Table back to `0%` so corrections are never double-counted.
- **Owner-Edit Merge & Byte-Verification:** Before creating a new `.hefi` revision after an owner tweaks I/O (e.g., Fan speed thresholds), byte-diff the owner's uploaded `.hefi` against the last delivered revision to confirm prior edits remain intact and build the next revision directly on top of the owner's file.
- **3-Method Estimated Dyno Cross-Check:** `parse_holley_log.ps1` cross-checks WOT power across (1) Holley `Fuel Flow` (`~0.48 BSFC` NA), (2) Measured Airflow (`FuelFlow × AFR / 60`, `~10.0 HP / lb/min`), and (3) TurboLamik CAN `Engine Torque (ID 1825)` to validate both power output and 8HP clutch clamping accuracy.

### Step 4: Audit Ignition, Gen V L8T Fast-Burn Spark, VVT, DBW Idle & 8HP CAN Shifts
Structure every report by priority:
1. **0–100 Log Health Scorecard & Critical Safety Flags (Lead with these!):**
   - WOT lean excursions (`λ_meas > λ_target + 0.03`), fuel pressure droop (differential `FuelP - MAP`), low oil pressure, high Injector Duty Cycle (`> 80%` warn, `> 85–90%` critical), Knock Retard, excessive IAT, charging sag (`< 13.0V`).
2. **Fueling, Dual-Bank Balance & Learn Convergence:**
   - Steady-state RPM × MAP error table, hit counts, B1 vs. B2 split, and Learn saturation check.
3. **Spark, Knock & VVT (Gen V L8T Specific):**
   - Flag LS-style timing curves on Gen V L8T/LT chambers (`> 24–25°` WOT on pump gas without dyno proof).
   - If VVT is active, audit `Cam Target` vs. `Cam Actual` error and oil-pressure-dependent phaser response.
4. **DBW Idle, Electric-Fan Inrush & Cold 8HP Converter Drag:**
   - Audit `IAC Position / DBW Idle %`, idle spark swing, voltage dip on Fan ON (`< 12.5V` transient dip on high-inrush relays), and cold-trans `Park → Gear` catches.
5. **Integrated TurboLamik 8HP CAN Bus 2 Audit (`IDs 1824 & 1825`):**
   - Verify all 16 CAN parameters are live (not stuck at `0` / flatlined).
   - Cross-check TurboLamik `Engine Torque (ID 1825)` against Holley airflow/fuel-flow crank torque at WOT.
   - Audit **`TQ Reduction %`** vs. Holley **Ignition Timing** during every upshift/downshift: detect mid-throttle high-MAP shift breakup (excessive retard stacked with ign/fuel cut), cat-unsafe ign-drop cuts, clutch slip spikes (`> 5%` post-shift), converter lockup slip, and trans oil temp (`> 210°F` warn / `> 230°F` alert).
   - Coordinate any transmission-side `.bin` changes using the companion **`turbolamik-8hp-tuning`** skill!
