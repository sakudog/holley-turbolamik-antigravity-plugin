# Quickstart — Holley EFI V6 & TurboLamik 8HP Tuning Suite

## 1. Workspace Layout (Local & Optional Google Drive)
Organize every vehicle under a clean project folder (outside OneDrive to prevent file locking):
```text
<VehicleProject>\
├── LOGS\               # Holley .dl / .dlz / .csv logs & TunerPro .xdl / .csv TCU logs
├── TUNES\
│   ├── HOLLEY\         # Baseline + versioned .hefi / .gcfg tunes
│   └── TURBOLAMIK\     # Baseline + versioned .bin tunes, matching .xdf & .adx files
├── CONFIGS\            # Holley CAN Bus 2 / I/O / Advanced ICF templates & dash/log layouts
├── ARTIFACTS\          # Analysis reports (.md), paste-ready TSVs, telemetry charts (.png)
├── README.md           # Build onboarding guide & tune lineage
└── HOLLEY & TURBOLAMIK CHANGE SOURCE  (Optional Google Sheet at project root)
```

## 2. Analyze a Holley V6 + TurboLamik CAN Log
```powershell
$holleyParse = "$env:USERPROFILE\.gemini\config\plugins\holley-turbolamik-tuning\skills\holley-dominator-tuning\scripts\parse_holley_log.ps1"

# Full scorecard, dual-bank VE/Fuel error map, WOT pull + 8HP CAN shift audit, and stall/fan autopsy
powershell -NoProfile -ExecutionPolicy Bypass -File $holleyParse `
  -Path "C:\Tuning\MyBuild\LOGS\Drive1.csv" `
  -AuditEvents `
  -JsonSummaryOut "C:\Tuning\MyBuild\ARTIFACTS\Drive1_summary.json"
```

### Calculate Damped Paste-Ready Holley Fuel/VE Updates
```powershell
$veCalc = "$env:USERPROFILE\.gemini\config\plugins\holley-turbolamik-tuning\skills\holley-dominator-tuning\scripts\calc_holley_ve.ps1"

powershell -NoProfile -ExecutionPolicy Bypass -File $veCalc `
  -BeforeTsv "C:\Tuning\MyBuild\ARTIFACTS\base_fuel_before.tsv" `
  -SummaryJson "C:\Tuning\MyBuild\ARTIFACTS\Drive1_summary.json" `
  -Damping 0.65 `
  -OutTsv "C:\Tuning\MyBuild\ARTIFACTS\base_fuel_after.tsv" `
  -CopyToClipboard
```

## 3. Audit, Diff, and Patch a TurboLamik V10.77 `.bin` Calibration
```powershell
$tlDir = "$env:USERPROFILE\.gemini\config\plugins\holley-turbolamik-tuning\skills\turbolamik-8hp-tuning\scripts"

# 1) Inspect & audit a .bin using its firmware-matched .xdf
powershell -NoProfile -ExecutionPolicy Bypass -File "$tlDir\parse_turbolamik.ps1" `
  -BinPath "C:\Tuning\MyBuild\TUNES\TURBOLAMIK\Base.bin" `
  -XdfPath "C:\Tuning\MyBuild\TUNES\TURBOLAMIK\XDF_TCU_V10_77.xdf"

# 2) Diff two .bin revisions at exact table/cell granularity
powershell -NoProfile -ExecutionPolicy Bypass -File "$tlDir\diff_turbolamik.ps1" `
  -BaseBin "Base.bin" -TargetBin "MyBuild_V02.bin" -XdfPath "XDF_TCU_V10_77.xdf"

# 3) Apply JSON-driven table/scalar edits safely to a new versioned .bin (auto-runs diff!)
powershell -NoProfile -ExecutionPolicy Bypass -File "$tlDir\edit_turbolamik.ps1" `
  -BaseBin "Base.bin" -OutBin "MyBuild_V02.bin" -XdfPath "XDF_TCU_V10_77.xdf" -PlanJson "edit_plan.json"
```

## 4. Run the Automated Regression Suite
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\holley-turbolamik-tuning\tests\run_tests.ps1"
```
