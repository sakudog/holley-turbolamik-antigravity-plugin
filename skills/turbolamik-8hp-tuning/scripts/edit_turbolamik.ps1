<#
.SYNOPSIS
  Deterministic JSON-driven TurboLamik .bin calibration patcher using its matching
  TunerPro .xdf XML schema. Never overwrites the baseline .bin and automatically
  verifies every change via diff_turbolamik.ps1.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BaseBin,

    [Parameter(Mandatory = $true)]
    [string]$OutBin,

    [Parameter(Mandatory = $true)]
    [string]$XdfPath,

    [Parameter(Mandatory = $true)]
    [string]$PlanJson,

    [switch]$AllowOverwrite
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "TunerProXdf.ps1")

if (-not (Test-Path -LiteralPath $BaseBin)) { throw "BaseBin not found: $BaseBin" }
if (-not (Test-Path -LiteralPath $PlanJson)) { throw "PlanJson not found: $PlanJson" }

$baseFull = (Resolve-Path -LiteralPath $BaseBin).Path
$outFull = [System.IO.Path]::GetFullPath($OutBin)

if ($baseFull -ieq $outFull) {
    throw "SAFETY BLOCK: OutBin cannot equal BaseBin! Always write to a new versioned filename."
}
if ((Test-Path -LiteralPath $outFull) -and -not $AllowOverwrite) {
    throw "SAFETY BLOCK: OutBin already exists ($outFull). Pass -AllowOverwrite only if intentional."
}

$xdf = Load-TunerProXdf -XdfPath $XdfPath
$plan = Get-Content -LiteralPath $PlanJson -Raw | ConvertFrom-Json
$bytes = [System.IO.File]::ReadAllBytes($baseFull)

$appliedCount = 0
foreach ($ed in @($plan.edits)) {
    if (-not $ed) { continue }
    $kind = ([string]$ed.kind).ToLowerInvariant()
    $title = [string]$ed.title

    switch ($kind) {
        "constant" {
            $c = $xdf.Constants | Where-Object { $_.Title -ieq $title } | Select-Object -First 1
            if (-not $c) { throw "Constant not found in XDF: '$title'" }
            $raw = Invert-XdfMath -Equation $c.Equation -EngValue ([double]$ed.value)
            Write-BinElement -Bytes $bytes -Address $c.Address -SizeBits $c.SizeBits -TypeFlags $c.TypeFlags -RawValue $raw
            $appliedCount++
        }
        "flag" {
            $f = $xdf.Flags | Where-Object { $_.Title -ieq $title } | Select-Object -First 1
            if (-not $f) { throw "Flag not found in XDF: '$title'" }
            $cur = [long](Read-BinElement -Bytes $bytes -Address $f.Address -SizeBits $f.SizeBits -TypeFlags 0)
            $newRaw = if ([bool]$ed.value) { $cur -bor $f.Mask } else { $cur -band (-bnot $f.Mask) }
            Write-BinElement -Bytes $bytes -Address $f.Address -SizeBits $f.SizeBits -TypeFlags 0 -RawValue ([double]$newRaw)
            $appliedCount++
        }
        "table_cell" {
            $t = $xdf.Tables | Where-Object { $_.Title -ieq $title } | Select-Object -First 1
            if (-not $t) { throw "Table not found in XDF: '$title'" }
            $r = [int]$ed.row; $col = [int]$ed.col
            if ($r -lt 0 -or $r -ge $t.RowCount -or $col -lt 0 -or $col -ge $t.ColCount) {
                throw "Cell ($r,$col) out of bounds for table '$title' ($($t.RowCount)x$($t.ColCount))."
            }
            $addr = Get-TableCellAddress -TableDef $t -Row $r -Col $col
            $raw = Invert-XdfMath -Equation $t.Equation -EngValue ([double]$ed.value)
            Write-BinElement -Bytes $bytes -Address $addr -SizeBits $t.SizeBits -TypeFlags $t.TypeFlags -RawValue $raw
            $appliedCount++
        }
        "table_scale" {
            $t = $xdf.Tables | Where-Object { $_.Title -ieq $title } | Select-Object -First 1
            if (-not $t) { throw "Table not found in XDF: '$title'" }
            $rMin = if ($null -ne $ed.PSObject.Properties["rowMin"]) { [int]$ed.rowMin } else { 0 }
            $rMax = if ($null -ne $ed.PSObject.Properties["rowMax"]) { [int]$ed.rowMax } else { $t.RowCount - 1 }
            $cMin = if ($null -ne $ed.PSObject.Properties["colMin"]) { [int]$ed.colMin } else { 0 }
            $cMax = if ($null -ne $ed.PSObject.Properties["colMax"]) { [int]$ed.colMax } else { $t.ColCount - 1 }
            $factor = [double]$ed.factor
            for ($r = $rMin; $r -le $rMax; $r++) {
                for ($col = $cMin; $col -le $cMax; $col++) {
                    $addr = Get-TableCellAddress -TableDef $t -Row $r -Col $col
                    $curEng = Eval-XdfMath -Equation $t.Equation -RawValue (Read-BinElement -Bytes $bytes -Address $addr -SizeBits $t.SizeBits -TypeFlags $t.TypeFlags)
                    $newRaw = Invert-XdfMath -Equation $t.Equation -EngValue ($curEng * $factor)
                    Write-BinElement -Bytes $bytes -Address $addr -SizeBits $t.SizeBits -TypeFlags $t.TypeFlags -RawValue $newRaw
                }
            }
            $appliedCount++
        }
        "table_offset" {
            $t = $xdf.Tables | Where-Object { $_.Title -ieq $title } | Select-Object -First 1
            if (-not $t) { throw "Table not found in XDF: '$title'" }
            $rMin = if ($null -ne $ed.PSObject.Properties["rowMin"]) { [int]$ed.rowMin } else { 0 }
            $rMax = if ($null -ne $ed.PSObject.Properties["rowMax"]) { [int]$ed.rowMax } else { $t.RowCount - 1 }
            $cMin = if ($null -ne $ed.PSObject.Properties["colMin"]) { [int]$ed.colMin } else { 0 }
            $cMax = if ($null -ne $ed.PSObject.Properties["colMax"]) { [int]$ed.colMax } else { $t.ColCount - 1 }
            $delta = [double]$ed.delta
            for ($r = $rMin; $r -le $rMax; $r++) {
                for ($col = $cMin; $col -le $cMax; $col++) {
                    $addr = Get-TableCellAddress -TableDef $t -Row $r -Col $col
                    $curEng = Eval-XdfMath -Equation $t.Equation -RawValue (Read-BinElement -Bytes $bytes -Address $addr -SizeBits $t.SizeBits -TypeFlags $t.TypeFlags)
                    $newRaw = Invert-XdfMath -Equation $t.Equation -EngValue ($curEng + $delta)
                    Write-BinElement -Bytes $bytes -Address $addr -SizeBits $t.SizeBits -TypeFlags $t.TypeFlags -RawValue $newRaw
                }
            }
            $appliedCount++
        }
        default {
            throw "Unsupported edit kind '$kind'. Supported: constant, flag, table_cell, table_scale, table_offset."
        }
    }
}

$outDir = Split-Path -Parent $outFull
if ($outDir -and -not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
[System.IO.File]::WriteAllBytes($outFull, $bytes)

Write-Host "Applied $appliedCount edit operation(s) -> $outFull"
if ($xdf.Checksums.Count -gt 0) {
    Write-Host "[IMPORTANT] XDF declares $($xdf.Checksums.Count) checksum plugin(s). Open and re-save this .bin once in TunerPro RT and review Difference Tool before flashing!"
}
Write-Host ""

# Mandatory post-edit verification via diff_turbolamik.ps1
$diffScript = Join-Path $PSScriptRoot "diff_turbolamik.ps1"
& $diffScript -BaseBin $baseFull -TargetBin $outFull -XdfPath $XdfPath
