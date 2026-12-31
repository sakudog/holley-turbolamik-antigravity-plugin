---
name: turbolamik-8hp-tuning
description: >-
  Read, audit, cell-diff, and deterministically patch TurboLamik ZF 8HP TCU
  calibrations (.bin) directly via firmware-matched TunerPro .xdf XML schemas
  (including V10.76 / V10.77 external standalone TCUs), and analyze TunerPro
  TCU datalogs (.csv / exported .xdl) for shift timing, clutch slip, fill times,
  line pressure, TCC lockup, and torque model accuracy. Use whenever the user
  uploads or references a TurboLamik .bin, .xdf, .adx, .xdl, or ZF 8HP shift
  tuning issue.
---

# TurboLamik ZF 8HP TCU Calibration & Log Tuning Skill

This skill works natively on TurboLamik `.bin` calibration files using their firmware-matched **TunerPro `.xdf` XML** schema — zero manual hex editing, zero UI clicking, and zero Python dependencies. For ZF 8HP clutch architecture, TurboLamik V10.77 table families, and torque-model guidelines, read [turbolamik_8hp_reference.md](./references/turbolamik_8hp_reference.md).

## Critical Safety Rule: Firmware ↔ XDF Match
**NEVER parse, diff, or patch a `.bin` file with a mismatched `.xdf` version!** Memory offsets shift between TurboLamik firmware versions (`10.75` vs. `10.76` vs. `10.77`). Always confirm the `.xdf` version matches the `.bin` firmware version (and keep both together in `\TUNES\TURBOLAMIK\`).

## Workflow

### Step 1: Parse & Audit the TurboLamik `.bin` Calibration
Run `scripts/parse_turbolamik.ps1` with the `.bin` and its matching `.xdf`:

```powershell
$tlDir = "$env:USERPROFILE\.gemini\config\plugins\holley-turbolamik-tuning\skills\turbolamik-8hp-tuning\scripts"

# List all XDF tables/scalars/flags + run 8HP calibration audit
powershell -NoProfile -ExecutionPolicy Bypass -File "$tlDir\parse_turbolamik.ps1" `
  -BinPath "<path\to\Current.bin>" `
  -XdfPath "<path\to\TCU_10.77.xdf>"

# Filter to specific tables (regex) and dump full 2D/3D table matrices
powershell -NoProfile -ExecutionPolicy Bypass -File "$tlDir\parse_turbolamik.ps1" `
  -BinPath "<path\to\Current.bin>" `
  -XdfPath "<path\to\TCU_10.77.xdf>" `
  -Filter "Shift|Torque|Lockup|Pressure|Fill" `
  -DumpTables
```

**Analyzing a TunerPro TCU Datalog (`.csv` exported from `.xdl`):**
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$tlDir\parse_turbolamik.ps1" `
  -LogPath "<path\to\TCU_Log.csv>"
```

### Step 2: Mandatory Incoming-Tune Diff Check (Returning Vehicles)
Whenever an owner uploads a new `.bin` after a prior revision, ALWAYS diff it against the last delivered `.bin` first:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$tlDir\diff_turbolamik.ps1" `
  -BaseBin "<path\to\LastDelivered.bin>" `
  -TargetBin "<path\to\Incoming.bin>" `
  -XdfPath "<path\to\TCU_10.77.xdf>"
```
Record any owner tweaks in the vehicle's changelog before proposing new edits.

### Step 3: Core ZF 8HP Calibration Audit Pillars
1. **Standalone Torque Model (`MAP / TPS × RPM → Nm`):**
   - Because standalone ECUs (Holley Dominator / HP / Terminator X) do not send an OEM torque curve, TurboLamik estimates engine torque internally.
   - Cross-check TurboLamik's torque table against real Holley airflow/fuel-flow crank torque (especially on a `6.6L L8T` producing `~500–650 Nm` peak torque!).
   - **Rule:** Mild under-reporting at light throttle smooths street shifts, but **severe under-reporting at WOT starves clutch line pressure and causes high-power clutch slip!**
2. **Shift Schedules (Street / Sport / Race / Manual):**
   - Verify shift-point monotonicity (`1→2 < 2→3 < 3→4 ...` across TPS/load rows, no duplicate plateaus), ensure upshift targets stay safely below Holley's `Rev Limit`, and check upshift vs. downshift hysteresis (`≥ 5–10%` speed/RPM gap to prevent gear hunting at cruise!).
3. **Torque Reduction Request & Blip Coordination:**
   - Cross-check TurboLamik's requested `TQ Reduction %` against Holley's Advanced Ignition Retard table (`CAN ID 1824`) so shifts are crisp without mid-throttle breakup or catalytic converter overheating.
   - Verify downshift `Blip` settings match DBW throttle response.
4. **TCC Lockup, Billet Converter 2.5–3 Hz Surge & Cold-Fluid Behavior:**
   - Audit lockup engage/release RPM & TPS thresholds (`Lockup Activation RPM ` — note trailing space in real V10.77 XDF!) so lockup stays above aftermarket cam bucking bands (`~1,450+ RPM` in Gears 3–8).
   - **Aftermarket Billet Converter Surge Playbook (e.g., Circle D 3200 billet clutch):** Disabling `P1–P8 activate limited lockup slip` alone does **NOT** stop 2.5–3 Hz lockup chugging (`+80 ↔ -10 RPM` slip hunt while `TccP` cycles `25% ↔ 32%`)! TurboLamik's main closed-loop TCC PID still targets slip unless ALL FOUR tables are updated together:
     1. **`Lockup Slip RPM`** (`Lock 0 / Lock 1 / Lock 2`): Zero all cells to **`0 RPM`** (prevents PID from bleeding pressure once the billet clutch grabs solid).
     2. **`Lockup Slip Warmup multiplier`**: **`200 → 100`** (`1.0×`, prevents doubled slip targets during `50–60°C` fluid warmup).
     3. **`Press. TQ. Lockup Corr.`**: Raise low/mid-torque base clamping floor (`-80` to `220 Nm`) safely above the billet clutch breakaway point (typically **`38–58%`** ramping smoothly into unchanged `310–1400 Nm` high-torque cells).
     4. **`Lockup I.`**: Calm integral gain (**`417 → ~120`**) and clamp **`MAX -`** (**`-10 → 0`**) so integral control never pulls pressure below the base floor.
   - Verify high-pressure highway unlocks (`TccP >= 100 → <= 5`) release cleanly (`< 120 ms`) via `parse_holley_log.ps1`.
   - Always check `Program Selector` (`ST. GEAR` / `.  END GEAR`) when preserving owner 1st-gear vs. 2nd-gear start preferences, and note that `TCU Vehicle Spee` over CAN streams in **km/h** (`× 0.621371 = mph`).
5. **Clutch Fill Times, Line Pressure & Solenoid Safety:**
   - Never make sweeping blind changes to individual clutch (`A / B / C / D / E`) fill times or base line pressures without log evidence of flare (under-filled / slow fill) vs. bind/tie-up (over-filled / fast fill) on the specific shifting gear pair.

### Step 4: Deterministic JSON-Driven `.bin` Patching (`edit_turbolamik.ps1`)
Apply planned edits cleanly via a JSON manifest — **never overwrite the baseline `.bin`**:

```json
{
  "description": "Raise WOT 1-2 and 2-3 shift targets by 150 RPM and smooth cruise lockup",
  "edits": [
    {
      "kind": "constant",
      "title": "Max RPM Upshift",
      "value": 6300
    },
    {
      "kind": "table_cell",
      "title": "Shift 1-2 Sport",
      "row": 7,
      "col": 0,
      "value": 6150
    },
    {
      "kind": "table_scale",
      "title": "Engine Torque MAP",
      "factor": 1.05,
      "rowMin": 6,
      "rowMax": 9
    }
  ]
}
```

Execute with automatic post-edit `diff_turbolamik.ps1` + `parse_turbolamik.ps1` verification:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$tlDir\edit_turbolamik.ps1" `
  -BaseBin "<path\to\Base.bin>" `
  -OutBin "<path\to\MyBuild_V02.bin>" `
  -XdfPath "<path\to\XDF_TCU_V10_77.xdf>" `
  -PlanJson "<scratch>\tcu_edit_plan.json"
```

- **Checksum Notice:** If the `.xdf` declares `<XDFCHECKSUM>` plugins or the TCU firmware validates a checksum inside TunerPro RT, `edit_turbolamik.ps1` flags it clearly and instructs the user to open and save once in TunerPro RT (or verify checksum in TunerPro Difference Tool) before flashing manually. **Never auto-flash the TCU.**
