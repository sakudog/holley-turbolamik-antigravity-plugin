<#
.SYNOPSIS
  TurboLamik ZF 8HP Calibration (.bin + .xdf XML) & TCU Log (.csv) Analyzer.
  Zero Python dependencies; adapts automatically to any firmware version's .xdf (e.g., V10.77).
#>
[CmdletBinding()]
param(
    [string]$BinPath = "",
    [string]$XdfPath = "",
    [string]$LogPath = "",
    [string]$Filter = "",
    [switch]$DumpTables,
    [string]$JsonOut = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "TunerProXdf.ps1")

if (-not $BinPath -and -not $LogPath) {
    throw "Provide -BinPath (with -XdfPath) and/or -LogPath."
}

$resultObj = [ordered]@{}

if ($BinPath) {
    if (-not (Test-Path -LiteralPath $BinPath)) { throw "BIN file not found: $BinPath" }
    if (-not $XdfPath) { throw "Provide -XdfPath matching the TurboLamik firmware version of $BinPath." }

    $xdf = Load-TunerProXdf -XdfPath $XdfPath
    $binBytes = [System.IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $BinPath).Path)
    $sha = (Get-FileHash -LiteralPath $BinPath -Algorithm SHA256).Hash

    Write-Host "=================================================================="
    Write-Host " TURBOLAMIK ZF 8HP CALIBRATION AUDIT (.BIN + .XDF)"
    Write-Host "=================================================================="
    Write-Host "BIN File   : $(Split-Path -Leaf $BinPath) ($($binBytes.Length) bytes | SHA256: $($sha.Substring(0,12))...)"
    Write-Host "XDF Schema : $($xdf.Title) ($(Split-Path -Leaf $XdfPath))"
    Write-Host "Inventory  : $(@($xdf.Constants).Count) Constants | $(@($xdf.Flags).Count) Flags | $(@($xdf.Tables).Count) Tables | $(@($xdf.Checksums).Count) Checksums"
    if (@($xdf.Checksums).Count -gt 0) {
        Write-Host "Checksum   : XDF declares $(@($xdf.Checksums).Count) checksum plugin(s) -> verify/re-save in TunerPro RT after edits."
    }
    Write-Host ""

    $constOut = New-Object System.Collections.Generic.List[object]
    $flagOut = New-Object System.Collections.Generic.List[object]
    $tableOut = New-Object System.Collections.Generic.List[object]
    $auditNotes = New-Object System.Collections.Generic.List[string]

    Write-Host "=== CONSTANTS ==="
    foreach ($c in $xdf.Constants) {
        if ($Filter -and ($c.Title -notmatch $Filter -and $c.Category -notmatch $Filter)) { continue }
        $raw = Read-BinElement -Bytes $binBytes -Address $c.Address -SizeBits $c.SizeBits -TypeFlags $c.TypeFlags
        $val = [Math]::Round((Eval-XdfMath -Equation $c.Equation -RawValue $raw), $c.Decimals)
        $constOut.Add([pscustomobject]@{ Title = $c.Title; Category = $c.Category; Value = $val; Units = $c.Units; Address = "0x$($c.Address.ToString('X'))" })
        Write-Host ("  [{0,-18}] {1,-36} = {2,10} {3}" -f $c.Category, $c.Title, $val, $c.Units)
    }

    if (@($xdf.Flags).Count -gt 0) {
        Write-Host ""
        Write-Host "=== FLAGS ==="
        foreach ($f in @($xdf.Flags)) {
            if ($Filter -and $f.Title -notmatch $Filter) { continue }
            $raw = [long](Read-BinElement -Bytes $binBytes -Address $f.Address -SizeBits $f.SizeBits -TypeFlags 0)
            $isSet = (($raw -band $f.Mask) -ne 0)
            $flagOut.Add([pscustomobject]@{ Title = $f.Title; Set = $isSet; Address = "0x$($f.Address.ToString('X'))" })
            Write-Host ("  {0,-42} = {1}" -f $f.Title, $(if ($isSet) { "ON" } else { "OFF" }))
        }
    }

    Write-Host ""
    Write-Host "=== TABLES ==="
    foreach ($t in $xdf.Tables) {
        if ($Filter -and ($t.Title -notmatch $Filter -and $t.Category -notmatch $Filter)) { continue }
        $mat = Read-XdfTableValues -TableDef $t -BinBytes $binBytes
        $xLabels = Get-AxisLabelsResolved -AxisDef $t.XAxis -BinBytes $binBytes
        $yLabels = Get-AxisLabelsResolved -AxisDef $t.YAxis -BinBytes $binBytes

        $minV = [double]::PositiveInfinity; $maxV = [double]::NegativeInfinity
        for ($r = 0; $r -lt $t.RowCount; $r++) {
            for ($c = 0; $c -lt $t.ColCount; $c++) {
                $v = $mat[$r][$c]
                if ($v -lt $minV) { $minV = $v }
                if ($v -gt $maxV) { $maxV = $v }
            }
        }

        # Automatic 8HP Shift-Schedule Monotonicity & Torque Sanity Audits
        if ($t.Title -match '(?i)shift' -and $t.Title -match '(?i)(up|rpm|speed|1-2|2-3|3-4|4-5|5-6)') {
            $nonMono = 0
            for ($c = 0; $c -lt $t.ColCount; $c++) {
                for ($r = 1; $r -lt $t.RowCount; $r++) {
                    if ($mat[$r][$c] -lt $mat[$r - 1][$c]) { $nonMono++ }
                }
            }
            if ($nonMono -gt 0) {
                $auditNotes.Add("[WARN] '$($t.Title)' has $nonMono decreasing cell(s) down load/TPS rows (check shift monotonicity).")
            }
        }
        if ($t.Title -match '(?i)torque' -and $t.Units -match '(?i)nm' -and $maxV -lt 350) {
            $auditNotes.Add("[WARN] '$($t.Title)' peak torque is only $([Math]::Round($maxV,1)) Nm — verify against engine output to avoid WOT clutch slip.")
        }

        Write-Host ("  [{0,-18}] {1,-36} ({2}x{3}) Min={4} Max={5} {6}" -f $t.Category, $t.Title, $t.RowCount, $t.ColCount, [Math]::Round($minV, $t.Decimals), [Math]::Round($maxV, $t.Decimals), $t.Units)

        $rowsArr = @()
        for ($r = 0; $r -lt $t.RowCount; $r++) {
            $rv = @()
            for ($c = 0; $c -lt $t.ColCount; $c++) { $rv += [Math]::Round($mat[$r][$c], $t.Decimals) }
            $rowsArr += ,@($rv)
        }
        $tableOut.Add([pscustomobject]@{
            Title    = $t.Title
            Category = $t.Category
            Rows     = $t.RowCount
            Cols     = $t.ColCount
            Units    = $t.Units
            Min      = [Math]::Round($minV, $t.Decimals)
            Max      = [Math]::Round($maxV, $t.Decimals)
            XLabels  = $xLabels
            YLabels  = $yLabels
            Values   = $rowsArr
        })

        if ($DumpTables) {
            $hdrLine = "      " + (($xLabels | ForEach-Object { "{0,8}" -f $_ }) -join " ")
            Write-Host $hdrLine
            for ($r = 0; $r -lt $t.RowCount; $r++) {
                $valsFmt = for ($c = 0; $c -lt $t.ColCount; $c++) { "{0,8}" -f ([Math]::Round($mat[$r][$c], $t.Decimals)) }
                Write-Host ("  {0,4} {1}" -f $yLabels[$r], ($valsFmt -join " "))
            }
            Write-Host ""
        }
    }

    if ($auditNotes.Count -gt 0) {
        Write-Host ""
        Write-Host "=== 8HP CALIBRATION AUDIT FLAGS ==="
        foreach ($n in $auditNotes) { Write-Host "  $n" }
    }

    $resultObj["calibration"] = [pscustomobject]@{
        binFile    = (Split-Path -Leaf $BinPath)
        binBytes   = $binBytes.Length
        sha256     = $sha
        xdfTitle   = $xdf.Title
        checksums  = $xdf.Checksums.Count
        constants  = $constOut
        flags      = $flagOut
        tables     = $tableOut
        auditNotes = $auditNotes
    }
}

if ($LogPath) {
    if (-not (Test-Path -LiteralPath $LogPath)) { throw "TCU log file not found: $LogPath" }
    $ext = ([System.IO.Path]::GetExtension($LogPath)).ToLowerInvariant()
    if ($ext -eq ".xdl") {
        Write-Host "NOTE: Native TunerPro .xdl log detected. Export to CSV in TunerPro RT (Acquisition -> Export Log to CSV) for automated slip/pressure/shift analysis."
    } else {
        $csvRows = Import-Csv -LiteralPath $LogPath
        $headers = @($csvRows[0].PSObject.Properties.Name)
        Write-Host ""
        Write-Host "=== TURBOLAMIK TCU CSV LOG SUMMARY ==="
        Write-Host "File    : $(Split-Path -Leaf $LogPath) ($($csvRows.Count) rows)"
        Write-Host "Columns : $($headers -join ', ')"
        $resultObj["log"] = [pscustomobject]@{
            file    = (Split-Path -Leaf $LogPath)
            rows    = $csvRows.Count
            columns = $headers
        }
    }
}

if ($JsonOut) {
    $dir = Split-Path -Parent $JsonOut
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $json = $resultObj | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($JsonOut, $json, (New-Object System.Text.UTF8Encoding $false))
    Write-Host "`nSaved JSON -> $JsonOut"
}
