---
name: holley-customer-experience
description: >-
  Customer education, enablement, email lifecycle cadence, and custom vehicle
  progress + shareable social WOT estimated dyno graphics for Holley EFI V6 &
  TurboLamik ZF 8HP builds. Use whenever composing customer tuning emails,
  onboarding a build, delivering revision updates, or rendering per-update
  progress graphics and social-ready estimated dyno sheets (1920x1080 desktop
  & 1080x1920 mobile FB/IG Story).
---

# Holley EFI V6 & TurboLamik 8HP — Customer Education, Enablement & Visuals Skill

Great remote tuning is **not** sending mystery files back and forth — it is **education, transparency, and owner enablement**, paired with custom visual milestones over the owner's own vehicle that show real data-backed progress and give them something awesome to share once WOT is dialed in.

## 1. Core Customer Communication Principles
1. **Educate, Don't Black-Box:** Every customer email must clearly explain:
   - **What the datalog proved** (exact numbers: AFR/Lambda, CL+Learn trim %, B1–B2 dual-O2 split, FuelP, Spark/KR, OilP, Battery, TCC slip RPM, clutch slip %, CAN torque match).
   - **Why it happened physically or in calibration** (e.g., big-injector triple-flood vs. `IAC Parked` hold-cap airflow starvation, low-tank slosh vs. fixed non-vac-ref FPR physics, billet TCC slip-controller integral hunt, or Holley active `Learn Table` vs. Base Fuel).
   - **What exact tables/scalars changed** in the new `.hefi` / `.bin` revision (one subsystem at a time whenever possible).
   - **How to verify & test safely:** Always instruct the customer to inspect changes in **Holley EFI V6 → File → Compare** and **TunerPro → Difference Tool** before flashing, and give a short, specific test-log recipe (e.g., 1-minute cold start, 5-minute warm restart, or steady-pedal highway cruise).
2. **Empower Direct Access:** Include direct links to their private Google Drive subfolders (`TUNES/HOLLEY/`, `TUNES/TURBOLAMIK/`, `ARTIFACTS/`) and their **`HOLLEY & TURBOLAMIK CHANGE SOURCE`** sheet.
3. **Human-in-the-Loop Outbound Discipline & Privacy:**
   - Stage every outbound customer email as a draft and show the full `To`, `Subject`, `Body`, attachments, and any pending Drive share target in chat for explicit approval before sending.
   - Keep all customer Drive folders **Restricted** (never `anyoneWithLink`).

---

## 2. Email Lifecycle & Mandatory Visual Triggers

### Email #1 — Onboarding & Baseline Intake
- Warm welcome + 6-block build profile intake (`VEHICLE_PROFILE.md`: Engine/Cam/VVT/Port vs. DI, Fuel System/Injectors/FPR/Dual O2, Exhaust/Cats/Knock, 8HP Variant/Converter/TCU version, Gear/Tires, Fans).
- Share their private Drive workspace (`LOGS/`, `TUNES/`, `ARTIFACTS/`, `CONFIGS/`) and request their baseline `.hefi`, `.bin`, `.xdf`, and clean baseline CSV log.

### Email #2 — MANDATORY GRAPHIC EXAMPLE & VEHICLE PHOTO TRIGGER
- **Trigger:** On the **second customer email** (first baseline log audit / V1 calibration delivery):
  1. Attach or link the built-in zero-PII example graphics (`assets/example_dyno_desktop.png` and/or `assets/example_dyno_story.png` in this plugin root) showing how logged telemetry, fixes, and WOT dyno sheets look over a customer's build.
  2. **Explicitly ask the customer to reply with a clean side-profile or 3/4 photo of their vehicle** so you can use it as the custom background image for every update graphic and their upcoming WOT estimated dyno sheet!
- **Copy-Ready Callout Block for Email #2:**
  > **Custom Build Progress & Dyno Graphics:** I like to include a custom visual update with each tune revision — and once we start dialing in WOT pulls, a clean shareable estimated dyno sheet (desktop + mobile Story format) showing peak HP & TQ straight from your real log data. Here's an example of how they turn out! Reply with a clean side-profile or 3/4 photo of your vehicle and I'll build your custom background starting with the next update.

### Every Subsequent Revision Email (V2, V3, V4... — Living Progress Graphic)
- Render and deliver an updated **`1920×1080` Progress Graphic** over the customer's vehicle photo on **every update**:
  - Header with vehicle/hardware title, revision tag, date stamp, and Antigravity/Gemini branding.
  - Real logged telemetry chart(s) proving the fix (e.g., before/after TCC slip, cold-start RPM/IAC recovery, FuelP stability, WOT VE error bars).
  - 3–4 concise status cards (`FIXED`, `PROVEN`, `MAPPED`, `NEXT UP`) so the owner sees momentum immediately.
- Save to local `ARTIFACTS/`, sync to Google Drive `ARTIFACTS/`, and link/attach in the email.

### WOT Dial-In Milestone — Shareable Estimated Dyno Sheets (Desktop + Mobile Story)
- **Trigger:** As soon as clean WOT pulls are verified (flat fuel pressure, safe target AFR/Lambda, `0°` knock, clean `0%` clutch-slip shifts):
  1. Compute physics-grounded **Estimated Flywheel (Crank) HP & TQ** and **Estimated Rear-Wheel (RWHP / RWTQ)** cross-checked across:
     - **Holley Fuel Flow (`lb/hr` / `0.48` NA BSFC)**
     - **Measured Airflow (`FuelFlow × AFR / 60` lb/min, ~10.0 HP per lb/min NA)** with **SAE J1349** atmospheric check
     - **TurboLamik CAN `Engine Torque (ID 1825)`** cross-check (`HP = TQ × RPM / 5252` exact at every RPM!)
  2. Render **BOTH** streamlined, dyno-first graphics using `scripts/render_customer_dyno.ps1 -Format both`:
     - **`1920×1080` Desktop Streamlined Dyno Sheet** (75%+ uncluttered HP/TQ/RPM chart, `5,252 RPM` crossover, max 3 peak badges, compact 2-line Engine/Drivetrain hardware strip).
     - **`1080×1920` Mobile Social Story Dyno Sheet (9:16)** built for Facebook & Instagram Stories with top & bottom **`~155 px`** UI safe zones so profile headers and reply bars never obscure any numbers.

```powershell
$renderer = "$env:USERPROFILE\.gemini\config\plugins\holley-turbolamik-tuning\skills\holley-customer-experience\scripts\render_customer_dyno.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File $renderer `
  -SpecJson "<scratch>\dyno_spec.json" `
  -Format both `
  -OutDir "<ProjectDir>\ARTIFACTS" `
  -OutBaseName "<Vehicle>_Estimated_Dyno_<MMDDYYYY>"
```

## 3. Mandatory Visual Quality Gate
Before uploading any graphic to Google Drive or attaching it to a customer email:
1. Open the rendered PNG with `read_file` (`MediaResolution: "high"`).
2. Confirm zero text overlap, zero clipped borders, clean contrast over the vehicle photo, and exact `5,252 RPM` HP/TQ crossover alignment.
3. Save to local `ARTIFACTS/` AND sync to Google Drive `ARTIFACTS/` so the customer always has full-resolution access.
