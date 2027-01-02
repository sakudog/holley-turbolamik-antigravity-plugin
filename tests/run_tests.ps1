<#
.SYNOPSIS
  Automated Regression Test Suite for holley-turbolamik-tuning plugin.
  Verifies manifest/docs, PowerShell AST syntax, Holley V6 + TurboLamik CAN CSV
  analysis, deterministic VE updates, and TurboLamik .xdf + .bin parse/edit/diff.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$pluginRoot = Split-Path -Parent $PSScriptRoot
$passed = 0
$failed = 0

function Assert-Test {
    param([string]$Name, [scriptblock]$Check)
    try {
        & $Check
        Write-Host "  [PASS] $Name" -ForegroundColor Green
        $script:passed++
    } catch {
        Write-Host "  [FAIL] $Name : $($_.Exception.Message)" -ForegroundColor Red
        $script:failed++
    }
}

Write-Host "=================================================================="
Write-Host " HOLLEY-TURBOLAMIK-TUNING REGRESSION SUITE"
Write-Host "=================================================================="

# 1. Manifest & required files
Assert-Test "plugin.json parses and uses only valid fields" {
    $mj = Get-Content -LiteralPath (Join-Path $pluginRoot "plugin.json") -Raw | ConvertFrom-Json
    if ($mj.name -ne "holley-turbolamik-tuning") { throw "Unexpected name: $($mj.name)" }
    if (-not (Test-Path (Join-Path $pluginRoot $mj.logo))) { throw "Logo missing: $($mj.logo)" }
    if ($mj.suggestedPrompts.Count -ne 3) { throw "Expected 3 suggestedPrompts" }
    $rulesText = Get-Content -LiteralPath (Join-Path $pluginRoot "rules\AGENTS.md") -Raw
    if ($rulesText.TrimStart().StartsWith("---")) { throw "rules/AGENTS.md must not have YAML frontmatter" }
}

# 1b. Privacy Hygiene Guardrail (no personal emails, customer names, or private local paths)
Assert-Test "Zero personal emails, customer names, or private paths in plugin files" {
    $files = Get-ChildItem -Path $pluginRoot -Recurse -File | Where-Object { $_.FullName -notmatch '\\\.git\\' -and $_.Name -ne 'run_tests.ps1' }
    $hits = Select-String -Path $files.FullName -Pattern '@gmail\.com|C:\\TUNING\\SIDEQUESTS|Steved350|Jeff Collop' -CaseSensitive:$false
    if ($hits) {
        throw "Privacy violation in $($hits[0].Filename):$($hits[0].LineNumber)"
    }
}

# 2. PowerShell AST check across every script
Assert-Test "All .ps1 scripts have zero syntax errors" {
    $scripts = Get-ChildItem -Path $pluginRoot -Filter "*.ps1" -Recurse
    if ($scripts.Count -lt 6) { throw "Expected at least 6 scripts, found $($scripts.Count)" }
    foreach ($s in $scripts) {
        $tokens = $null; $errs = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($s.FullName, [ref]$tokens, [ref]$errs)
        if ($errs -and $errs.Count -gt 0) {
            throw "$($s.Name): $($errs[0].Message)"
        }
    }
}

# 3. Synthetic Holley V6 + TurboLamik CAN Bus 2 End-to-End Test
$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("htl_test_" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null

try {
    $csvPath = Join-Path $tmpDir "holley_v6_synth.csv"
    $sumPath = Join-Path $tmpDir "summary.json"
    $beforeTsv = Join-Path $tmpDir "fuel_before.tsv"
    $afterTsv = Join-Path $tmpDir "fuel_after.tsv"

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("Time,RPM,MAP,TPS,Pedal Position,AFR 1,AFR 2,Target AFR,CL Comp,Learn,Fuel Flow,Inj PW,Ign Timing,Knock Retard,CTS,MAT,Battery,Fuel Press,Oil Press,IAC,Fan 1,TCU Gear,TCU Oil Temp,TCU TQ Reduction,TCU Clutch Slip,TCU Engine Torque,TCU Input RPM,TCU Lockup Pres,TCU Error Codes")
    # 30 steady cruise samples @ 2000 RPM, 50 kPa, Gear 6 locked (0-2 RPM slip) with +6% lean trim (+4% CL, +2% Learn)
    for ($i = 0; $i -lt 30; $i++) {
        $t = [Math]::Round($i * 0.02, 2)
        $inRpm = 1999 + ($i % 2)
        $tccP = if ($i -lt 28) { 120 } else { 0 }
        $lines.Add("$t,2000,50,18,24,14.64,14.70,14.64,4.0,2.0,18.0,4.2,32.0,0.0,192,95,14.2,58.0,48.0,22,0,6,168,0,0.2,180,$inRpm,$tccP,0")
    }
    # 20 WOT samples @ 4400-5600 RPM, 98 kPa with 1->2 shift & TQ reduction
    for ($i = 30; $i -lt 50; $i++) {
        $t = [Math]::Round($i * 0.02, 2)
        $gear = if ($i -lt 42) { 1 } else { 2 }
        $tqRed = if ($i -eq 41 -or $i -eq 42) { 35 } else { 0 }
        $spk = if ($tqRed -gt 0) { 8.0 } else { 22.0 }
        $slip = if ($tqRed -gt 0) { 1.8 } else { 0.3 }
        $lines.Add("$t,5200,98,99,99,12.40,12.45,12.40,0.0,0.0,220.0,14.5,$spk,0.0,195,98,14.1,58.0,62.0,45,0,$gear,172,$tqRed,$slip,560,5180,0,0")
    }
    [System.IO.File]::WriteAllText($csvPath, ($lines -join "`r`n"), (New-Object System.Text.UTF8Encoding $false))

    Assert-Test "parse_holley_log.ps1 decodes dual-O2 + TurboLamik CAN CSV, TCC surge & unlock latency" {
        $parser = Join-Path $pluginRoot "skills\holley-dominator-tuning\scripts\parse_holley_log.ps1"
        & $parser -Path $csvPath -WbLagMs 0 -JsonSummaryOut $sumPath | Out-Null
        $j = Get-Content -LiteralPath $sumPath -Raw | ConvertFrom-Json
        if (-not $j.tcuCanActive) { throw "Expected tcuCanActive=true" }
        if ($j.tcuShiftCount -lt 1) { throw "Expected >=1 shift detected, got $($j.tcuShiftCount)" }
        if ([Math]::Abs($j.clMeanErrPct - 6.2) -gt 0.6) { throw "Unexpected CL mean error: $($j.clMeanErrPct)" }
        if ($j.healthScore -lt 70 -or $j.healthScore -gt 100) { throw "Unexpected healthScore: $($j.healthScore)" }
        if ($null -eq $j.tccLockedMedSlip -or [Math]::Abs($j.tccLockedMedSlip) -gt 2.0) { throw "Expected locked median slip <=2 RPM, got $($j.tccLockedMedSlip)" }
        if ($null -eq $j.tccUnlockMaxMs -or $j.tccUnlockMaxMs -gt 100) { throw "Expected unlock latency <=100ms, got $($j.tccUnlockMaxMs)" }
        if ($null -eq $j.wotEstCrankHp -or $j.wotEstCrankHp -lt 400) { throw "Expected wotEstCrankHp >=400, got $($j.wotEstCrankHp)" }
        if ($null -eq $j.wotFuelPressDrop -or $j.wotFuelPressDrop -gt 0.5) { throw "Expected steady wotFuelPressDrop <=0.5 psi, got $($j.wotFuelPressDrop)" }
    }

    Assert-Test "calc_holley_ve.ps1 applies damped corrections accurately" {
        $tsvText = "MAP\RPM`t1600`t2000`t2400`r`n40`t40.0`t42.0`t44.0`r`n50`t50.0`t60.0`t62.0`r`n100`t88.0`t90.0`t92.0`r`n"
        [System.IO.File]::WriteAllText($beforeTsv, $tsvText, (New-Object System.Text.UTF8Encoding $false))
        $calc = Join-Path $pluginRoot "skills\holley-dominator-tuning\scripts\calc_holley_ve.ps1"
        & $calc -BeforeTsv $beforeTsv -SummaryJson $sumPath -Damping 0.5 -MinHits 5 -OutTsv $afterTsv | Out-Null
        $outLines = [System.IO.File]::ReadAllLines($afterTsv)
        $row50 = $outLines[2].Split("`t")
        $newVal = [double]$row50[2]
        if ($newVal -le 61.5 -or $newVal -ge 62.5) { throw "Expected damped 60.0 -> ~61.9, got $newVal" }
    }

    # 4. Synthetic TunerPro .xdf + .bin Parse -> Edit -> Diff Round-Trip
    $xdfPath = Join-Path $tmpDir "synth_10.77.xdf"
    $baseBin = Join-Path $tmpDir "base.bin"
    $outBin = Join-Path $tmpDir "rev2.bin"
    $planPath = Join-Path $tmpDir "plan.json"
    $diffJson = Join-Path $tmpDir "diff.json"

    $xdfXml = @"
<XDFFORMAT version="1.70">
  <XDFHEADER>
    <deftitle>TurboLamik Synth V10.77</deftitle>
    <DEFAULTS datasizeinbits="16" lsbfirst="1" signed="0" float="0" />
    <CATEGORY index="0x0" name="Shift" />
    <CATEGORY index="0x1" name="Torque" />
  </XDFHEADER>
  <XDFCONSTANT>
    <title>Max RPM Upshift</title>
    <CATEGORYMEM index="0" category="0x0" />
    <EMBEDDEDDATA mmedaddress="0x00" mmedelementsizebits="16" mmedtypeflags="0x02" />
    <units>RPM</units>
    <decimalpl>0</decimalpl>
    <MATH equation="X*10" />
  </XDFCONSTANT>
  <XDFFLAG>
    <title>Sport Mode Enabled</title>
    <EMBEDDEDDATA mmedaddress="0x02" mmedelementsizebits="8" />
    <mask>0x04</mask>
  </XDFFLAG>
  <XDFTABLE>
    <title>Shift 1-2 Sport</title>
    <CATEGORYMEM index="0" category="0x0" />
    <XDFAXIS id="x" uniqueid="0x0">
      <units>Gear</units><indexcount>2</indexcount>
      <LABEL index="0" value="D" /><LABEL index="1" value="S" />
    </XDFAXIS>
    <XDFAXIS id="y" uniqueid="0x0">
      <units>TPS%</units><indexcount>2</indexcount>
      <LABEL index="0" value="50" /><LABEL index="1" value="100" />
    </XDFAXIS>
    <XDFAXIS id="z">
      <EMBEDDEDDATA mmedaddress="0x10" mmedelementsizebits="16" mmedrowcount="2" mmedcolcount="2" mmedtypeflags="0x02" />
      <units>RPM</units><decimalpl>0</decimalpl>
      <MATH equation="X" />
    </XDFAXIS>
  </XDFTABLE>
</XDFFORMAT>
"@
    [System.IO.File]::WriteAllText($xdfPath, $xdfXml, (New-Object System.Text.UTF8Encoding $false))

    # Build 64-byte binary: Max RPM = 6000 (raw 600 = 0x0258 LE), Flag byte = 0x00, Shift table = [3200,3500; 5800,6000]
    $binData = New-Object byte[] 64
    [Array]::Copy([BitConverter]::GetBytes([uint16]600), 0, $binData, 0, 2)
    $binData[2] = 0
    [Array]::Copy([BitConverter]::GetBytes([uint16]3200), 0, $binData, 0x10, 2)
    [Array]::Copy([BitConverter]::GetBytes([uint16]3500), 0, $binData, 0x12, 2)
    [Array]::Copy([BitConverter]::GetBytes([uint16]5800), 0, $binData, 0x14, 2)
    [Array]::Copy([BitConverter]::GetBytes([uint16]6000), 0, $binData, 0x16, 2)
    [System.IO.File]::WriteAllBytes($baseBin, $binData)

    Assert-Test "parse_turbolamik.ps1 decodes .xdf + .bin accurately" {
        $pTl = Join-Path $pluginRoot "skills\turbolamik-8hp-tuning\scripts\parse_turbolamik.ps1"
        $pJson = Join-Path $tmpDir "tl_parse.json"
        & $pTl -BinPath $baseBin -XdfPath $xdfPath -JsonOut $pJson | Out-Null
        $j = Get-Content -LiteralPath $pJson -Raw | ConvertFrom-Json
        if ($j.calibration.constants[0].Value -ne 6000) { throw "Expected 6000 RPM, got $($j.calibration.constants[0].Value)" }
        if ($j.calibration.tables[0].Max -ne 6000) { throw "Expected table max 6000, got $($j.calibration.tables[0].Max)" }
    }

    Assert-Test "edit_turbolamik.ps1 + diff_turbolamik.ps1 round-trip with exact byte & cell diffs" {
        $planObj = @{
            description = "Raise Max RPM to 6300, enable Sport flag, bump WOT S shift to 6200"
            edits = @(
                @{ kind = "constant"; title = "Max RPM Upshift"; value = 6300 },
                @{ kind = "flag"; title = "Sport Mode Enabled"; value = $true },
                @{ kind = "table_cell"; title = "Shift 1-2 Sport"; row = 1; col = 1; value = 6200 }
            )
        }
        [System.IO.File]::WriteAllText($planPath, ($planObj | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding $false))

        $eTl = Join-Path $pluginRoot "skills\turbolamik-8hp-tuning\scripts\edit_turbolamik.ps1"
        $dTl = Join-Path $pluginRoot "skills\turbolamik-8hp-tuning\scripts\diff_turbolamik.ps1"
        & $eTl -BaseBin $baseBin -OutBin $outBin -XdfPath $xdfPath -PlanJson $planPath | Out-Null
        & $dTl -BaseBin $baseBin -TargetBin $outBin -XdfPath $xdfPath -JsonOut $diffJson | Out-Null

        $dj = Get-Content -LiteralPath $diffJson -Raw | ConvertFrom-Json
        if ($dj.changedConstants.Count -ne 1 -or $dj.changedConstants[0].After -ne 6300) { throw "Constant edit failed" }
        if ($dj.changedFlags.Count -ne 1 -or $dj.changedFlags[0].After -ne $true) { throw "Flag edit failed" }
        if ($dj.changedTables.Count -ne 1 -or $dj.changedTables[0].Changes[0].After -ne 6200) { throw "Table edit failed" }
        if ($dj.unmappedDiffs -ne 0) { throw "Unexpected unmapped byte diffs: $($dj.unmappedDiffs)" }
    }

    Assert-Test "render_customer_dyno.ps1 renders verified 1920x1080 desktop & 1080x1920 story PNGs" {
        $renderer = Join-Path $pluginRoot "skills\holley-customer-experience\scripts\render_customer_dyno.ps1"
        $specPath = Join-Path $tmpDir "dyno_spec.json"
        $specObj = @{
            badgeText = "SYNTH BUILD"
            title = "Synthetic V8 Estimated Dyno"
            subtitle = "Test WOT Telemetry"
            engineSpecLine1 = "6.6L V8 · Stage 4 Cam"
            engineSpecLine2 = "Low Ram · Port Injection"
            drivetrainSpecLine1 = "8HP70 Auto · 3200 Stall"
            drivetrainSpecLine2 = "3.25 Gear · 0% Slip"
            curvePoints = @(
                @{ rpm = 3000; tq = 430 },
                @{ rpm = 4500; tq = 475 },
                @{ rpm = 5252; tq = 485 },
                @{ rpm = 6100; tq = 480 }
            )
        }
        [System.IO.File]::WriteAllText($specPath, ($specObj | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding $false))
        & $renderer -SpecJson $specPath -Format both -OutDir $tmpDir -OutBaseName "SynthDyno" | Out-Null
        Add-Type -AssemblyName System.Drawing
        $dImg = [System.Drawing.Image]::FromFile((Join-Path $tmpDir "SynthDyno_Desktop_1920x1080.png"))
        $sImg = [System.Drawing.Image]::FromFile((Join-Path $tmpDir "SynthDyno_Story_1080x1920.png"))
        try {
            if ($dImg.Width -ne 1920 -or $dImg.Height -ne 1080) { throw "Unexpected desktop size: $($dImg.Width)x$($dImg.Height)" }
            if ($sImg.Width -ne 1080 -or $sImg.Height -ne 1920) { throw "Unexpected story size: $($sImg.Width)x$($sImg.Height)" }
        } finally {
            $dImg.Dispose(); $sImg.Dispose()
        }
    }
} finally {
    if (Test-Path -LiteralPath $tmpDir) { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ""
Write-Host "Results: $passed PASSED, $failed FAILED"
if ($failed -gt 0) { exit 1 }
