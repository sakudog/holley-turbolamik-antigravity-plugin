<#
.SYNOPSIS
  Exact cell-level & raw-byte diff between two TurboLamik .bin calibrations using
  their firmware-matched TunerPro .xdf XML definition.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BaseBin,

    [Parameter(Mandatory = $true)]
    [string]$TargetBin,

    [Parameter(Mandatory = $true)]
    [string]$XdfPath,

    [double]$Tolerance = 1e-6,
    [string]$JsonOut = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "TunerProXdf.ps1")

if (-not (Test-Path -LiteralPath $BaseBin)) { throw "BaseBin not found: $BaseBin" }
if (-not (Test-Path -LiteralPath $TargetBin)) { throw "TargetBin not found: $TargetBin" }

$xdf = Load-TunerProXdf -XdfPath $XdfPath
$baseBytes = [System.IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $BaseBin).Path)
$targBytes = [System.IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $TargetBin).Path)

if ($baseBytes.Length -ne $targBytes.Length) {
    Write-Warning "Binary size mismatch: Base=$($baseBytes.Length) bytes vs Target=$($targBytes.Length) bytes!"
}

$minLen = [Math]::Min($baseBytes.Length, $targBytes.Length)
$changedByteOffsets = New-Object System.Collections.Generic.HashSet[long]
for ($i = 0; $i -lt $minLen; $i++) {
    if ($baseBytes[$i] -ne $targBytes[$i]) { [void]$changedByteOffsets.Add($i) }
}
$mappedByteOffsets = New-Object System.Collections.Generic.HashSet[long]

$constDiffs = New-Object System.Collections.Generic.List[object]
foreach ($c in $xdf.Constants) {
    $sizeBytes = [int]($c.SizeBits / 8)
    for ($b = 0; $b -lt $sizeBytes; $b++) { [void]$mappedByteOffsets.Add($c.Address + $b) }
    $v1 = Eval-XdfMath -Equation $c.Equation -RawValue (Read-BinElement -Bytes $baseBytes -Address $c.Address -SizeBits $c.SizeBits -TypeFlags $c.TypeFlags)
    $v2 = Eval-XdfMath -Equation $c.Equation -RawValue (Read-BinElement -Bytes $targBytes -Address $c.Address -SizeBits $c.SizeBits -TypeFlags $c.TypeFlags)
    if ([Math]::Abs($v2 - $v1) -gt $Tolerance) {
        $constDiffs.Add([pscustomobject]@{
            Title  = $c.Title
            Before = [Math]::Round($v1, $c.Decimals)
            After  = [Math]::Round($v2, $c.Decimals)
            Delta  = [Math]::Round($v2 - $v1, $c.Decimals)
            Units  = $c.Units
        })
    }
}

$flagDiffs = New-Object System.Collections.Generic.List[object]
foreach ($f in $xdf.Flags) {
    $sizeBytes = [int]($f.SizeBits / 8)
    for ($b = 0; $b -lt $sizeBytes; $b++) { [void]$mappedByteOffsets.Add($f.Address + $b) }
    $s1 = (([long](Read-BinElement -Bytes $baseBytes -Address $f.Address -SizeBits $f.SizeBits -TypeFlags 0)) -band $f.Mask) -ne 0
    $s2 = (([long](Read-BinElement -Bytes $targBytes -Address $f.Address -SizeBits $f.SizeBits -TypeFlags 0)) -band $f.Mask) -ne 0
    if ($s1 -ne $s2) {
        $flagDiffs.Add([pscustomobject]@{ Title = $f.Title; Before = $s1; After = $s2 })
    }
}

$tableDiffs = New-Object System.Collections.Generic.List[object]
foreach ($t in $xdf.Tables) {
    $m1 = Read-XdfTableValues -TableDef $t -BinBytes $baseBytes
    $m2 = Read-XdfTableValues -TableDef $t -BinBytes $targBytes
    $xLabels = Get-AxisLabelsResolved -AxisDef $t.XAxis -BinBytes $baseBytes
    $yLabels = Get-AxisLabelsResolved -AxisDef $t.YAxis -BinBytes $baseBytes
    $elemBytes = [int]($t.SizeBits / 8)

    $cellChanges = New-Object System.Collections.Generic.List[object]
    for ($r = 0; $r -lt $t.RowCount; $r++) {
        for ($c = 0; $c -lt $t.ColCount; $c++) {
            $addr = Get-TableCellAddress -TableDef $t -Row $r -Col $c
            for ($b = 0; $b -lt $elemBytes; $b++) { [void]$mappedByteOffsets.Add($addr + $b) }
            $v1 = $m1[$r][$c]
            $v2 = $m2[$r][$c]
            if ([Math]::Abs($v2 - $v1) -gt $Tolerance) {
                $cellChanges.Add([pscustomobject]@{
                    Row    = $r
                    Col    = $c
                    YLabel = $yLabels[$r]
                    XLabel = $xLabels[$c]
                    Before = [Math]::Round($v1, $t.Decimals)
                    After  = [Math]::Round($v2, $t.Decimals)
                    Delta  = [Math]::Round($v2 - $v1, $t.Decimals)
                })
            }
        }
    }
    if ($cellChanges.Count -gt 0) {
        $tableDiffs.Add([pscustomobject]@{
            Title        = $t.Title
            Units        = $t.Units
            ChangedCells = $cellChanges.Count
            Changes      = $cellChanges
        })
    }
}

$unmappedOffsets = @($changedByteOffsets | Where-Object { -not $mappedByteOffsets.Contains($_) } | Sort-Object)

Write-Host "=================================================================="
Write-Host " TURBOLAMIK .BIN DIFF REPORT ($($xdf.Title))"
Write-Host "=================================================================="
Write-Host "Base   : $(Split-Path -Leaf $BaseBin)"
Write-Host "Target : $(Split-Path -Leaf $TargetBin)"
Write-Host "Raw Byte Diffs : $($changedByteOffsets.Count) total | $($unmappedOffsets.Count) unmapped outside XDF"
Write-Host ""

if ($constDiffs.Count -gt 0) {
    Write-Host "=== CHANGED CONSTANTS ($($constDiffs.Count)) ==="
    foreach ($d in $constDiffs) {
        Write-Host ("  {0,-36} : {1} -> {2} (delta {3}) {4}" -f $d.Title, $d.Before, $d.After, $d.Delta, $d.Units)
    }
    Write-Host ""
}

if ($flagDiffs.Count -gt 0) {
    Write-Host "=== CHANGED FLAGS ($($flagDiffs.Count)) ==="
    foreach ($d in $flagDiffs) {
        Write-Host ("  {0,-36} : {1} -> {2}" -f $d.Title, $d.Before, $d.After)
    }
    Write-Host ""
}

if ($tableDiffs.Count -gt 0) {
    Write-Host "=== CHANGED TABLES ($($tableDiffs.Count)) ==="
    foreach ($td in $tableDiffs) {
        Write-Host "  Table: $($td.Title) ($($td.ChangedCells) changed cells, $($td.Units))"
        foreach ($ch in ($td.Changes | Select-Object -First 30)) {
            Write-Host ("    [R={0} ({1}), C={2} ({3})] : {4} -> {5} (delta {6})" -f $ch.Row, $ch.YLabel, $ch.Col, $ch.XLabel, $ch.Before, $ch.After, $ch.Delta)
        }
        if ($td.ChangedCells -gt 30) {
            Write-Host "    ... ($($td.ChangedCells - 30) more changed cells)"
        }
    }
    Write-Host ""
}

if ($constDiffs.Count -eq 0 -and $flagDiffs.Count -eq 0 -and $tableDiffs.Count -eq 0 -and $unmappedOffsets.Count -eq 0) {
    Write-Host "IDENTICAL: Zero differences found."
} elseif ($unmappedOffsets.Count -gt 0) {
    $hexList = ($unmappedOffsets | Select-Object -First 16 | ForEach-Object { "0x$($_.ToString('X'))" }) -join ", "
    Write-Host "[NOTE] $($unmappedOffsets.Count) changed byte(s) outside mapped XDF tables (e.g., checksum/header): $hexList"
}

if ($JsonOut) {
    $outObj = [pscustomobject]@{
        baseBin         = (Split-Path -Leaf $BaseBin)
        targetBin       = (Split-Path -Leaf $TargetBin)
        xdfTitle        = $xdf.Title
        rawByteDiffs    = $changedByteOffsets.Count
        unmappedDiffs   = $unmappedOffsets.Count
        changedConstants = $constDiffs
        changedFlags    = $flagDiffs
        changedTables   = $tableDiffs
    }
    $dir = Split-Path -Parent $JsonOut
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($JsonOut, ($outObj | ConvertTo-Json -Depth 7), (New-Object System.Text.UTF8Encoding $false))
}
