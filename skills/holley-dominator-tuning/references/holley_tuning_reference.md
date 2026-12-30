# Holley EFI V6 & TurboLamik CAN Bus 2 Technical Reference

## 1. Holley EFI V6 Architecture (Dominator / HP / Terminator X)
- **Tune File:** `.gcfg` (Global Configuration containing modular **ICFs** — System, Fuel, Spark, Idle, DBW, VVT, I/O, Advanced, CAN, Sensors).
- **Datalog Files:** `.dl` (uncompressed binary), `.dlz` (compressed binary), `.csv` (exported via Holley EFI V6 Datalog Viewer → Export to CSV).
- **Dual Wideband (Dominator):** Native Bosch LSU 4.2/4.9 or NTK controllers for `O2 #1` (Bank 1) and `O2 #2` (Bank 2), with independent or averaged Closed Loop Comp and Learn.

## 2. Holley Fueling & Closed-Loop Math
- **Base Fuel Table:** Either **VE (%)** or **Fuel Flow (`lb/hr`)** indexed by `RPM × MAP (kPa or psi)`.
- **Closed Loop Comp %** (`CL Comp`): Immediate short-term O2 feedback trim.
- **Learn %:** Long-term adaptation learned from CL Comp during steady-state warm operation.
- **Exact Combined Error (True Lambda):**
  $$\text{Error \%} = \left[\left(1 + \frac{\text{CLComp \%} + \text{Learn \%}}{100}\right) \times \left(\frac{\lambda_{\text{meas}}}{\lambda_{\text{target}}}\right) - 1\right] \times 100$$
  - Always convert AFR to Lambda using the **display scale stoich** (usually `14.64` or `14.70` when Holley displays gas-scale AFR) rather than shifting ethanol stoich.
  - **Transfer Learn Trap:** If the user transfers Learn into Base Fuel inside Holley V6, Learn resets to `0%`. Never apply a log's old `Learn %` *after* Learn was already transferred.

## 3. Gen V L8T (6.6L Iron Block, Port-Injection Converted) Reference
- **Specs:** `4.065"` bore × `3.860"` stroke (`401 cid` / `6.6L`), forged crank & rods, `10.8:1` CR, Gen V high-tumble cylinder heads (no AFM/DOD).
- **Fast-Burn Combustion Chamber Timing Caution:**
  - Gen V LT/L8T heads have significantly faster flame propagation than cathedral-port or LS3 heads.
  - Typical safe NA WOT MBT range: **`~20–24°` on 91/93 pump gas**, **`~23–26°` on E85** (cam-dependent). Any base map carrying `27–30°` WOT timing from an LS3 tune is a high knock/detonation hazard.
- **VVT Phaser:** Factory single-bolt cam phaser. Verify whether locked/deleted (aftermarket cam) or active via Holley Dominator V6's **VVT ICF**.
- **Port-Injection Conversion Checks:**
  - Confirm high-pressure DI pump lobe/valley boss is safely capped and oil pressure holds cleanly (`≥ 30 psi` hot idle, `≥ 50–65 psi` WOT).
  - Verify injector deadtime (`Injector Off Time vs. Battery Voltage`) matches the installed port injectors at the actual rail pressure (`58 psi / 400 kPa` typical GM base).

## 4. TurboLamik V10.76+ / V10.77 Native CAN Stream on Holley CAN Bus 2
- **Bus & Rate:** **CAN Bus 2**, **50 Hz**, **16 fixed parameters** across **CAN IDs `1824` (`0x720`) and `1825` (`0x721`)**.
- **CAN ID `1824` (8 channels):**
  1. `TCU Oil Temp` (Trans Oil Temp)
  2. `TCU Gear` (Current Gear: P/R/N/1–8)
  3. `TCU TQ Reduction` (Torque Reduction Request `%` → drives Holley Advanced Ign Retard!)
  4. `TCU Program` (Driving Program: Street / Sport / Race / Manual)
  5. `TCU VSS` / Vehicle Speed
  6. `TCU Blip` (Downshift rev-match blip flag)
  7. `TCU Clutch Slip` (`%`)
  8. `TCU Converter Slip` (`%`)
- **CAN ID `1825` (8 channels):**
  1. `TCU Engine Torque` (TurboLamik's internal MAP/TPS-computed torque estimate, Nm)
  2. `TCU Input RPM` (Turbine / Input shaft RPM)
  3. `TCU Lockup Pressure` (TCC lockup pressure `%`)
  4. `TCU Error Codes` (Fault code bitmask/value)
  5. `TCU Neutral` flag
  6. `TCU Park` flag
  7. `TCU Brake` flag
  8. `TCU Transbrake` flag

## 5. Holley ↔ TurboLamik Torque Reduction & DBW Idle Best Practices
- **Torque Reduction Ignition Table:** Import TurboLamik's Advanced Ignition Correction table (`X = TQ Reduction TCU %`, `Y = MAP`).
  - **Mid-Throttle Breakup Guard:** On large-bore NA DBW throttle bodies (87–103mm), `50–60%` pedal already reaches `92–98 kPa` MAP. Keep mid-load retard smooth and **do not stack heavy spark retard + raw ignition-drop cuts simultaneously** during light/mid-throttle shifts.
  - **Catalytic Converter Rule:** If high-flow cats are installed, use **ignition retard only** (never ignition-only misfire cuts that dump raw fuel into hot catalysts).
- **DBW Idle & Relay Fans:** On OBS trucks with high-draw On/Off relay fans, verify battery voltage dip on fan engagement, pair `IAC/DBW Fan Kick` with adequate idle spark reserve (`12–16°` base idle spark so idle spark control has headroom both ways), and check cold 8HP converter drag (`Trans Oil Temp < 120°F`) when shifting `P → D/R`.
