# Holley EFI V6 & TurboLamik ZF 8HP Tuning Rules

## 1. Hard Calibration & Flash Safety Guardrails
- **NEVER Auto-Flash an ECU or TCU:** Never automate writing/flashing a Holley Dominator/HP/Terminator X ECU or a TurboLamik TCU, never automate live output tests, and never clear faults automatically. Always instruct the user to review native Holley **Compare** and TunerPro **Difference Tool** (or `diff_turbolamik.ps1`) before flashing manually.
- **NEVER Overwrite Baseline Files:** Never overwrite an original `.gcfg`, `.bin`, `.dl`, `.dlz`, or `.xdl` file. Always save revised calibrations to clean versioned filenames (`<VEHICLE>_MM_DD_V##.gcfg` / `<VEHICLE>_MM_DD_V##.bin`), keeping change descriptions in the changelog/Google Sheet.
- **One Subsystem Per Revision & Fast Rollback:** Do not stack multiple unproven idle, fan, VVT, fuel, and 8HP shift hypotheses into a single revision. Verify each change with a clean log and roll back cleanly if drivability regresses.
- **Mandatory Post-Edit Verification:**
  - Every modified TurboLamik `.bin` MUST pass both `diff_turbolamik.ps1 -BaseBin <parent> -TargetBin <new> -XdfPath <schema.xdf>` (confirming only intended tables/scalars changed and checksums are valid) AND `parse_turbolamik.ps1`.
  - Every Holley table edit (clipboard TSV, Change Source Sheet, or future UIA pass) MUST confirm exact axis orientation (`RPM × MAP`), units (`lb/hr` vs `VE %`, `Lambda` vs `AFR`, `°` vs `kPa`), and cell-level BEFORE/AFTER diff.

## 2. Holley EFI V6 & Engine Platform Hygiene
- **True Lambda Math & Never Double-Count Learn:** Always compute fueling error in true **Lambda (λ)** so Flex Fuel blends never skew math. Always combine active `Closed Loop Comp %` + `Learn %` + `Actual λ / Target λ` — never apply `Learn %` twice if Learn has already been transferred to the Base Fuel table.
- **Dual-Wideband Balance (Dominator):** On dual-O2 Dominator builds (especially long-tube headers + dual exhaust), always audit **Bank 1 vs. Bank 2** wideband and trim splits (`> 4%` split indicates header/collector leak, misfire, or bank/injector imbalance).
- **Gen V Fast-Burn Combustion Chambers (L8T / LT1 / LT4 / L86):** Gen V high-tumble chambers burn significantly faster than Gen III/IV LS heads and require **less WOT ignition timing** (`~20–24°` pump gas vs. `~26–29°` LS3). Flag any LS-style WOT timing curve on an L8T/LT engine immediately, and always verify whether **VVT** is locked/deleted or actively controlled by Holley's VVT ICF.
- **Cat-Safe vs. Catless Shift Cuts & Overrun:** Verify catalytic converter status from `VEHICLE_PROFILE.md` before recommending ignition-drop cuts or aggressive overrun pops. On catted builds, favor **ignition retard** over raw ignition-only misfire cuts.
- **PWM vs. Relay Cooling Fans & DBW Idle:** Cross-check fan control type (PWM soft-start vs. high-inrush On/Off relays) and cold automatic converter drag before editing DBW IAC Park/Hold/Fan-Bump or Idle Spark tables.

## 3. TurboLamik V10.76+ / V10.77 & Holley CAN Bus 2 Hygiene
- **Mandatory XDF Version Match:** Never parse or patch a TurboLamik `.bin` with a mismatched `.xdf` version — memory addresses shift between firmware releases (`10.75` vs `10.76` vs `10.77`). Always verify the `.xdf` version matches the TCU firmware version before reading or editing.
- **CAN Bus 2 (`50 Hz`, `IDs 1824 & 1825`) Cross-Check:** Verify all 16 TurboLamik-to-Holley CAN parameters (`Gear`, `Oil Temp`, `TQ Reduction %`, `Program`, `VSS`, `Blip`, `Clutch Slip %`, `Converter Slip %`, `Engine Torque`, `Input RPM`, `Lockup Pressure %`, `Error Codes`, `Neutral/Park/Brake/T-Brake`) are active in Holley V6 logs so engine and transmission are analyzed time-aligned in one file.
- **Standalone Torque Model & Mid-Throttle Breakup Guard:** Because TurboLamik calculates its own torque model from MAP/TPS/RPM rather than receiving an OEM ECU torque broadcast, always cross-check TurboLamik's reported `Engine Torque (ID 1825)` against Holley fuel-flow torque (preventing WOT clutch under-clamping). Audit Holley's Advanced Ignition Retard table (`TQ Reduction TCU × MAP`) so large-bore NA DBW engines don't stack harsh spark retard + fuel/ign cuts on mid-throttle shifts.
- **Mandatory Incoming-Tune Diff Check:** Whenever an owner returns with a new log/tune from a previously tuned vehicle, diff both the incoming Holley tables/notes and the incoming TurboLamik `.bin` against the last delivered revision before making new recommendations.

## 4. Unified Workspace, Cloud Sync & Outbound Communication Safety
- Use the unified vehicle workspace layout locally (`<ProjectDir>\`) and in optional Google Drive backups: `LOGS/`, `TUNES/HOLLEY/`, `TUNES/TURBOLAMIK/`, `ARTIFACTS/`, `CONFIGS/`, root `README.md`, and optional root **`HOLLEY & TURBOLAMIK CHANGE SOURCE`** Google Sheet.
- **Keep Cloud & Local Synced:** Whenever a project uses Google Drive/Sheets, upload every new tune revision, config, and artifact back to Drive and update the vehicle's revision log.
- **Human-in-the-Loop Outbound Review:** Whenever preparing an outbound customer email or Drive share, stage the draft and present the full email (`To`, `Subject`, `Body`) plus any pending share target for explicit user review before sending or sharing.
