# TurboLamik ZF 8HP (V10.76+ / V10.77) Technical Reference

## 1. ZF 8HP Clutch Element Matrix (Diagnostic Map)
Every ZF 8HP (`8HP45`, `8HP50`, `8HP70`, `8HP75`, `8HP90`, `8HP95`) uses **5 shifting elements** (2 brakes `A, B` + 3 clutches `C, D, E`), with **3 applied in every gear** and **exactly 1 releasing + 1 engaging** on sequential shifts:

| Gear | A (Brake) | B (Brake) | C (Clutch) | D (Clutch) | E (Clutch) | Sequential Upshift Transition |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| **R** | ● | ● | | ● | | — |
| **1** | ● | ● | ● | | | — |
| **2** | ● | ● | | | ● | `1→2`: Release **C**, Engage **E** |
| **3** | | ● | ● | | ● | `2→3`: Release **A**, Engage **C** |
| **4** | | ● | | ● | ● | `3→4`: Release **C**, Engage **D** |
| **5** | | ● | ● | ● | | `4→5`: Release **E**, Engage **C** |
| **6** | | | ● | ● | ● | `5→6`: Release **B**, Engage **E** |
| **7** | ● | | ● | ● | | `6→7`: Release **E**, Engage **A** |
| **8** | ● | | | ● | ● | `7→8`: Release **C**, Engage **E** |

**Diagnostic Power:**
- **RPM Flare on a specific upshift** (e.g., `2→3` flares): Incoming clutch (**C**) is under-filled or releasing element (**A**) drops too early.
- **Harsh Bind / Tie-Up (RPM dips / truck bucks) on a specific upshift:** Incoming clutch over-filled or releasing element holds too long.
- **Slip strictly in gears sharing one clutch** (e.g., slip in `2, 3, 4, 6, 8` = **Clutch E**; slip in `1, 3, 5, 6, 7` = **Clutch C**; slip in `4, 5, 6, 7, 8` = **Clutch D**) immediately isolates mechanical wear vs. line-pressure starvation!

## 2. TunerPro `.xdf` XML Schema Notes
Standard TunerPro `<XDFFORMAT>` files define every calibration element cleanly:
- `<XDFHEADER>` — File size (`deftitle`, `BASEOFFSET`, `DEFAULTS datasizeinbits / sigdigits / lsbfirst / float`).
- `<XDFCONSTANT>` — Single scalar (`title`, `<EMBEDDEDDATA mmedaddress="..." mmedelementsizebits="..." mmedtypeflags="..."/>`, `<MATH equation="..."/>`).
- `<XDFFLAG>` — Bitmask boolean flag (`mmedaddress`, `<mask>`).
- `<XDFTABLE>` — 1D/2D/3D table containing:
  - `<XDFAXIS id="x">` (columns), `<XDFAXIS id="y">` (rows), and `<XDFAXIS id="z">` (cell data, `mmedaddress`, `mmedrowcount`, `mmedcolcount`, `mmedmajorstridebits`, `mmedminorstridebits`, `mmedtypeflags`, `<MATH equation="..."/>`).
  - `mmedtypeflags` bitmask: `0x01` = Signed, `0x02` = LSB-first (Little Endian), `0x04` = Column-major, `0x10000` = Floating point (IEEE 754).
- `<XDFCHECKSUM>` — Checksum region definition if present.

## 3. External TurboLamik TCU Wiring & Sensor Checks
Because TurboLamik replaces the internal OEM TCU with an **external standalone controller** wired to the 8HP mechatronic connector:
- Always confirm **Trans Oil Temp** reads plausible ambient/operating temperatures (`60–200°F`; stuck `-40°F` or `300°F` indicates harness/sensor fault and triggers limp pressure!).
- Confirm **Input Shaft RPM (`ID 1825`)** tracks Engine RPM accurately in `1:1` locked gears (e.g., `6th` gear on 8HP70/90 is `1.000:1`) and **Output Shaft Speed / VSS** matches GPS speed after rear gear + tire diameter scaling.
- Monitor **TCU Error Codes (`ID 1825`)** on every log (`0` = clean).

## 4. ZF 8HP70 / 8HP90 Typical Gear Ratios (Reference)
| Gear | 8HP70 / 8HP75 | 8HP90 / 8HP95 |
| :--- | :---: | :---: |
| **1** | 4.714 | 4.714 |
| **2** | 3.143 | 3.143 |
| **3** | 2.106 | 2.106 |
| **4** | 1.667 | 1.667 |
| **5** | 1.285 | 1.285 |
| **6** | 1.000 | 1.000 |
| **7** | 0.839 | 0.839 |
| **8** | 0.667 | 0.667 |
| **R** | -3.317 | -3.317 |
