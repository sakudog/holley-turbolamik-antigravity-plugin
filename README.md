<p align="center">
  <img src="./assets/logo.png" alt="Holley EFI V6 & TurboLamik 8HP Tuning Suite" width="160" />
</p>

# Holley EFI V6 & TurboLamik ZF 8HP Tuning Suite (Antigravity Plugin)

A combined Windows AI street and dyno tuning co-pilot for **Holley EFI V6** (**Dominator**, **HP**, and **Terminator X / Max**) paired with an external **TurboLamik ZF 8HP TCU** (`V10.76+ / V10.77`) over **CAN Bus 2 (`50 Hz`, `IDs 1824 & 1825`)** — running natively on Windows PowerShell/C# with **zero Python dependencies**.

Built by combining the proven workflows of **[hptuners-antigravity-plugin](https://github.com/sakudog/hptuners-antigravity-plugin)** and **[MaxxECU-Ryker29](https://github.com/sakudog/MaxxECU-Ryker29)**.

## What It Does
- **Unified Vehicle Intake & Cross-Check (`VEHICLE_PROFILE.md`):** Captures the 6 physical build blocks (Engine/Cam/VVT/Port vs. DI, Fuel System/Injectors/FPR & Dual O2s, Exhaust/Cats/Knock, 8HP Variant & Billet Converter Stall, Rear Gear/Tires, PWM vs. Relay Cooling Fans) and enforces platform guardrails (including Gen V L8T/LT fast-burn spark timing vs. LS curves).
- **Holley EFI V6 + TurboLamik CAN Log Analyzer (`skills/holley-dominator-tuning/scripts/parse_holley_log.ps1`):**
  - Parses 500+ column Holley V6 `.csv` exports natively (with clean binary detection for `.dl`/`.dlz`).
  - Auto-maps Dominator dual widebands (`AFR Left` / `AFR Right`), `Target AFR`, `CL Comp`, `Current Learn`, `MAP`, `TPS`, `RPM`, `Ignition Timing`, `Knock Retard`, `Fuel/Oil Pressure`, `Battery`, `Ethanol Content`, `Fan low/high`, `8HP TQ Reduction`, **and all 16 TurboLamik CAN Bus 2 (`IDs 1824 & 1825`) 8HP channels**.
  - Outputs a **0–100 Log Health Scorecard**, Flex-Fuel-safe **Lambda Fuel/VE Error Histogram** (with wideband transport-lag alignment, optional `-PostCatOffset`, and post-DFCO/post-AE settling guards), **Dual-Bank Balance Audit**, **WOT Fuel Pressure Stability (Slosh/Pump) & 3-Method Estimated Dyno Output (`Fuel Flow`, `Airflow`, & `TCU CAN Torque`)**, **8HP Shift/Slip/TQ-Reduction Audit**, **Automatic TCC Lockup Surge & High-Pressure Unlock Latency Diagnostics** (steady-pedal unlocked vs. locked `|dRPM|` / `|dSlip|` per gear), **Cold-Start Triple-Flood + `IAC Parked` Hold-Cap Autopsy**, **`-AuditEvents`** stall/dip/fan forensic traces, and **`-ComparePrev`** convergence diffing.
- **Safe Holley EFI V6 Live UI Automation (`skills/holley-dominator-tuning/scripts/holley_v6_ui.ps1`):**
  - DPI-aware Windows Win32 automation for **Holley EFI V6 (`6.0 Build 400+`)** with hard baseline protection (`launch-copy`), relative-to-window ICF toolbar & button navigation, `{ESC}`-guarded `MFCGridCtrl` TSV pasting, visual verification screenshots, MFC `ID_FILE_SAVE (57603)` with `Unmapped I/O` modal protection, and `SHA256` + byte-diff verification.
- **Deterministic Holley Base Fuel / VE Calculator (`skills/holley-dominator-tuning/scripts/calc_holley_ve.ps1`):**
  - Applies hit-filtering, deadband, damping, and step-clamping to generate Holley paste-ready TSV grids (with optional direct Windows Clipboard copy).
- **Schema-Driven TurboLamik `.xdf` + `.bin` Engine (`skills/turbolamik-8hp-tuning/scripts/`):**
  - **`parse_turbolamik.ps1`:** Parses any firmware-matched TunerPro **`.xdf` XML** directly against a **`.bin`** file (`V10.77` and beyond — zero hard-coded offsets; tested live on 328-table / 102-flag TurboLamik V10.77 schemas!) to decode tables, flags, constants, and audit shift schedules, lockup activation/slip, line pressures, and torque models.
  - **`diff_turbolamik.ps1`:** Exact table/cell-level and raw-byte diff between two TurboLamik `.bin` files using the matching `.xdf` (flags any unmapped bytes or checksum deltas).
  - **`edit_turbolamik.ps1`:** Deterministic JSON-driven `.bin` patcher that enforces versioned `Save As` (never overwrites baseline `.bin`) and auto-verifies every edit via `diff_turbolamik.ps1`.
- **Customer Education, Enablement & Shareable Visuals (`skills/holley-customer-experience/`):** Transparent, non-black-box customer communication workflow with an **Email #2 example-graphic + vehicle-photo trigger**, living progress graphics on every revision, and physics-verified shareable WOT estimated dyno sheets (`scripts/render_customer_dyno.ps1` — `1920×1080` desktop & `1080×1920` FB/IG Story with UI safe zones).
- **Automated Regression Suite (`tests/run_tests.ps1`):** Validates manifest integrity, PowerShell AST syntax, privacy hygiene, Holley + CAN log math, VE updates, dyno graphic rendering, and TurboLamik `.xdf`+`.bin` parse → edit → diff round-trips.

---

## Install in Antigravity (Windows)

### Option A — Clone Directly From GitHub (Recommended)
```powershell
git clone https://github.com/sakudog/holley-turbolamik-antigravity-plugin.git "$env:USERPROFILE\.gemini\config\plugins\holley-turbolamik-tuning"
```
To pull future updates:
```powershell
git -C "$env:USERPROFILE\.gemini\config\plugins\holley-turbolamik-tuning" pull
```

### Option B — Download & Unzip
1. Click **Code → Download ZIP** and extract into:
   ```text
   C:\Users\<YourUsername>\.gemini\config\plugins\holley-turbolamik-tuning\
   ```
   *(Make sure `plugin.json` sits directly inside that `holley-turbolamik-tuning\` folder.)*
2. Open **Antigravity → Customizations / Plugins** and verify **`holley-turbolamik-tuning`** is enabled.
3. *(Optional)* Install the **Google Sheets** / **Google Drive** plugins from the Antigravity Marketplace if you want cloud revision tracking.

---

## Next Steps
- Read **[QUICKSTART.md](./QUICKSTART.md)** for CLI flags, CAN Bus 2 notes, and the step-by-step tuning workflow.
- Copy **[VEHICLE_PROFILE.md](./VEHICLE_PROFILE.md)** into your first tuning conversation for any new build.

> **Safety Disclaimer:** Always inspect every Holley edit in Holley EFI V6 **Compare** and every TurboLamik `.bin` edit in TunerPro **Difference Tool** (and `diff_turbolamik.ps1`) before flashing. Never flash another vehicle's `.hefi`/`.gcfg` or `.bin` onto your ECU or TCU.
