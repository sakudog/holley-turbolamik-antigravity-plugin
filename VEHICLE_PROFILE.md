# Vehicle Profile Template — Holley EFI V6 & TurboLamik ZF 8HP

Copy and fill out this 6-block profile at the start of every new build so all fueling, ignition, DBW idle, cooling fan, and 8HP TCU recommendations match the exact physical hardware.

---

## 1. Engine & Induction
- **Vehicle / Weight:** (e.g., `1997 Chevy/GMC OBS C1500/K1500`, `~4,600 lb`)
- **Engine Architecture:** (e.g., `GM Gen V L8T 6.6L Iron Block, Port-Injection Converted`)
- **Displacement / Compression Ratio:** (e.g., `6.6L / 401 cid`, `10.8:1 CR`)
- **Camshaft & Valvetrain:** (Stock L8T vs. aftermarket cam specs)
- **VVT Status:** (`Locked / Deleted` vs. `Active via Holley VVT ICF`)
- **Induction:** (`NA` vs. `Turbo / Supercharged`, target boost & wastegate/pulley)
- **Throttle Body:** (`DBW` model/mm — e.g., Gen V 87mm/95mm — vs. cable + IACV)
- **Target Redline / Rev Limit:** (e.g., `6,200–6,500 RPM`)

## 2. ECU, Fuel System & Widebands
- **Holley ECU & Software Build:** (e.g., `Holley Dominator`, `Holley EFI V6 Build ___`)
- **Fuel / Octane / Flex Fuel:** (`91/93 Pump Gas` vs. `E85 / Flex Fuel Sensor wired?`)
- **Injectors:** (Brand/part #, rated `lb/hr @ psi`, verified Holley deadtime/offset data?)
- **Fuel Pressure & FPR:** (Base psi, `1:1 manifold-referenced` vs. `fixed returnless`, fuel pressure sensor wired to Dominator?)
- **Wideband O2 Setup:** (`Dual O2 #1 & #2` vs. `Single`, `Bosch LSU 4.9 / 4.2` vs. `NTK`, pre-cat vs. post-cat bung location)

## 3. Exhaust & Knock Hardware
- **Headers & Exhaust:** (e.g., `Long-tube headers + dual exhaust`)
- **Catalytic Converters:** (`Catless` vs. `High-Flow Cats` — **critical** for shift-cut retard vs. ign-drop safety!)
- **Knock Sensors:** (`Gen V dual flat-response wired to Dominator?` Enabled / calibrated?)

## 4. Transmission (ZF 8HP + TurboLamik TCU)
- **Transmission Model:** (`8HP45` / `8HP70` / `8HP75` / `8HP90` / `8HP95` — donor platform Dodge vs. BMW)
- **TurboLamik Hardware & Firmware:** (External standalone TCU, e.g., **`V10.77`**)
- **Matching TunerPro Files:** (`.bin`, `V10.77 .xdf`, `.adx`)
- **CAN Integration:** (Wired to **Holley CAN Bus 2** at `50 Hz`, `IDs 1824 & 1825` imported via TurboLamik I/O & Advanced Ign Retard ICFs?)
- **Torque Converter:** (`Stock` vs. `Aftermarket stall RPM`)
- **Shifter / Paddles / Modes:** (BMW/Audi/Dodge shifter, paddle shifters, Street/Sport/Race/Manual programs, transbrake?)

## 5. Drivetrain & Speed Signal
- **Rear Gear Ratio:** (e.g., `3.42` / `3.73` / `4.10`)
- **Rear Tire Diameter:** (e.g., `29.5"` / `30.5"`)
- **Vehicle Speed Source (VSS):** (TurboLamik CAN output shaft speed vs. rear axle/ABS sensor)

## 6. Cooling Fans, Electrical & Current Priorities
- **Cooling Fan Control:** (`PWM Soft-Start` vs. `On/Off High-Inrush Relays`, single vs. dual fans, A/C clutch input wired?)
- **Alternator & Battery:** (Output amps, voltage stability at hot idle with fans + A/C on)
- **Top Tuning Goals / Current Symptoms:** (e.g., hot/cold idle catch, fan-on dip, cruise fueling, WOT fueling/spark, 8HP shift firmness/timing, TCC lockup shudder, torque-reduction smoothness)
