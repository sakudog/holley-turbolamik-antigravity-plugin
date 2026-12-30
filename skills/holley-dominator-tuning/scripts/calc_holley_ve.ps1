<#
.SYNOPSIS
  Deterministic Holley EFI Base Fuel / VE Table Updater (Damping + Deadband + Clamp).
  Reads a BEFORE TSV grid (Row 0 = RPM headers, Col 0 = MAP kPa headers) and a
  parse_holley_log.ps1 JSON summary, then outputs a paste-ready AFTER TSV.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BeforeTsv,

    [Parameter(Mandatory = $true)]
    [string]$SummaryJson,

    [double]$Damping = 0.65,
    [int]$MinHits = 8,
    [double]$DeadbandPct = 1.5,
    [double]$MaxStepPct = 12.0,
    [int]$Decimals = 1,
    [string]$OutTsv = "",
    [switch]$CopyToClipboard
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $BeforeTsv)) { throw "BeforeTsv not found: $BeforeTsv" }
if (-not (Test-Path -LiteralPath $SummaryJson)) { throw "SummaryJson not found: $SummaryJson" }

$summary = Get-Content -LiteralPath $SummaryJson -Raw | ConvertFrom-Json
$lines = [System.IO.File]::ReadAllLines($BeforeTsv) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
if ($lines.Count -lt 2) { throw "BeforeTsv must have at least 1 header row and 1 data row." }

$hdrCells = $lines[0].Split("`t")
$rpmAxis = @()
for ($c = 1; $c -lt $hdrCells.Count; $c++) {
    $rpmAxis += [double]::Parse($hdrCells[$c].Trim(), [System.Globalization.CultureInfo]::InvariantCulture)
}

$mapAxis = @()
$grid = New-Object System.Collections.Generic.List[double[]]
for ($r = 1; $r -lt $lines.Count; $r++) {
    $cells = $lines[$r].Split("`t")
    $mapAxis += [double]::Parse($cells[0].Trim(), [System.Globalization.CultureInfo]::InvariantCulture)
    $rowVals = New-Object double[] $rpmAxis.Count
    for ($c = 0; $c -lt $rpmAxis.Count; $c++) {
        $rowVals[$c] = [double]::Parse($cells[$c + 1].Trim(), [System.Globalization.CultureInfo]::InvariantCulture)
    }
    $grid.Add($rowVals)
}

function Find-NearestIndex {
    param([double[]]$Axis, [double]$Target)
    $bestIdx = 0
    $bestDist = [Math]::Abs($Axis[0] - $Target)
    for ($i = 1; $i -lt $Axis.Count; $i++) {
        $d = [Math]::Abs($Axis[$i] - $Target)
        if ($d -lt $bestDist) { $bestDist = $d; $bestIdx = $i }
    }
    return $bestIdx
}

# Accumulate weighted error onto exact Holley table coordinates
$sumWeighted = @{}
$sumHits = @{}
foreach ($b in @($summary.bins)) {
    if ($null -eq $b) { continue }
    $rIdx = Find-NearestIndex -Axis $mapAxis -Target ([double]$b.MAP_kPa)
    $cIdx = Find-NearestIndex -Axis $rpmAxis -Target ([double]$b.RPM)
    $k = "$rIdx|$cIdx"
    if (-not $sumWeighted.ContainsKey($k)) { $sumWeighted[$k] = 0.0; $sumHits[$k] = 0 }
    $sumWeighted[$k] += ([double]$b.MeanErr * [int]$b.Hits)
    $sumHits[$k] += [int]$b.Hits
}

$changedCells = 0
$outLines = New-Object System.Collections.Generic.List[string]
$outLines.Add($lines[0])
$dataOnlyLines = New-Object System.Collections.Generic.List[string]

Write-Host "=== HOLLEY BASE FUEL / VE TABLE UPDATE ==="
Write-Host "Grid Size  : $($mapAxis.Count) MAP rows x $($rpmAxis.Count) RPM cols (MAP orientation: $($mapAxis[0]) -> $($mapAxis[$mapAxis.Count-1]))"
Write-Host "Parameters : Damping=$Damping, MinHits=$MinHits, Deadband=+/-$DeadbandPct%, Clamp=+/-$MaxStepPct%"
Write-Host ""

for ($r = 0; $r -lt $mapAxis.Count; $r++) {
    $newCells = New-Object System.Collections.Generic.List[string]
    $rowOut = New-Object System.Collections.Generic.List[string]
    $rowOut.Add($mapAxis[$r].ToString([System.Globalization.CultureInfo]::InvariantCulture))

    for ($c = 0; $c -lt $rpmAxis.Count; $c++) {
        $oldVal = $grid[$r][$c]
        $newVal = $oldVal
        $k = "$r|$c"
        if ($sumHits.ContainsKey($k) -and $sumHits[$k] -ge $MinHits) {
            $rawErr = $sumWeighted[$k] / $sumHits[$k]
            if ([Math]::Abs($rawErr) -ge $DeadbandPct) {
                $appliedPct = $rawErr * $Damping
                if ($appliedPct -gt $MaxStepPct) { $appliedPct = $MaxStepPct }
                if ($appliedPct -lt -$MaxStepPct) { $appliedPct = -$MaxStepPct }
                $newVal = [Math]::Round($oldVal * (1.0 + $appliedPct / 100.0), $Decimals)
                $changedCells++
                Write-Host ("  MAP={0,5} RPM={1,5} | Hits={2,4} | RawErr={3,6:F2}% -> Applied={4,6:F2}% | {5} -> {6}" -f $mapAxis[$r], $rpmAxis[$c], $sumHits[$k], $rawErr, $appliedPct, $oldVal, $newVal)
            }
        }
        $fmt = $newVal.ToString("F$Decimals", [System.Globalization.CultureInfo]::InvariantCulture)
        $rowOut.Add($fmt)
        $newCells.Add($fmt)
    }
    $outLines.Add(($rowOut -join "`t"))
    $dataOnlyLines.Add(($newCells -join "`t"))
}

Write-Host ""
Write-Host "Updated $changedCells cells out of $($mapAxis.Count * $rpmAxis.Count)."

if ($OutTsv) {
    $dir = Split-Path -Parent $OutTsv
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($OutTsv, ($outLines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding $false))
    Write-Host "Saved AFTER TSV -> $OutTsv"
}

if ($CopyToClipboard) {
    ($dataOnlyLines -join "`r`n") | Set-Clipboard
    Write-Host "Copied $($mapAxis.Count)x$($rpmAxis.Count) data grid (values only, no axis headers) to Windows Clipboard! Verify top-left cell (MAP=$($mapAxis[0]), RPM=$($rpmAxis[0])) before pasting in Holley EFI V6."
}
