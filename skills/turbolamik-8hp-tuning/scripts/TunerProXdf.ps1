<#
.SYNOPSIS
  Shared TunerPro .xdf XML + .bin binary helper for TurboLamik ZF 8HP scripts.
  Supports XDFHEADER, XDFCONSTANT, XDFFLAG, XDFTABLE (1D/2D/3D), XDFCHECKSUM detection,
  8/16/32-bit signed/unsigned, Little/Big-Endian, IEEE-754 float, and linear MATH equations.
#>

function Parse-HexOrDecInt {
    param([string]$Text, [long]$Default = 0)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $Default }
    $s = $Text.Trim()
    if ($s.StartsWith("0x", [System.StringComparison]::OrdinalIgnoreCase)) {
        return [Convert]::ToInt64($s.Substring(2), 16)
    }
    $val = 0L
    if ([long]::TryParse($s, [ref]$val)) { return $val }
    return $Default
}

function Eval-XdfMath {
    param(
        [string]$Equation,
        [double]$RawValue
    )
    if ([string]::IsNullOrWhiteSpace($Equation) -or $Equation.Trim() -ieq "X") {
        return $RawValue
    }
    $expr = $Equation.Trim()
    # Replace standalone X with numeric value using DataTable.Compute (safe math-only evaluator)
    $numStr = $RawValue.ToString("R", [System.Globalization.CultureInfo]::InvariantCulture)
    $replaced = [regex]::Replace($expr, '(?<![A-Za-z0-9_])X(?![A-Za-z0-9_])', "($numStr)", [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $dt = New-Object System.Data.DataTable
    $res = $dt.Compute($replaced, "")
    return [Convert]::ToDouble($res, [System.Globalization.CultureInfo]::InvariantCulture)
}

function Invert-XdfMath {
    param(
        [string]$Equation,
        [double]$EngValue
    )
    if ([string]::IsNullOrWhiteSpace($Equation) -or $Equation.Trim() -ieq "X") {
        return $EngValue
    }
    # Linear inversion via 2-point evaluation (exact for all affine scaling a*X + b, X/k + b, etc.)
    $y0 = Eval-XdfMath -Equation $Equation -RawValue 0.0
    $y1 = Eval-XdfMath -Equation $Equation -RawValue 1.0
    $y2 = Eval-XdfMath -Equation $Equation -RawValue 100.0
    $slope1 = $y1 - $y0
    $slope2 = ($y2 - $y0) / 100.0
    if ([Math]::Abs($slope1) -lt 1e-12) {
        throw "Equation '$Equation' has zero slope and cannot be inverted."
    }
    if ([Math]::Abs($slope1 - $slope2) -gt 1e-6 * [Math]::Max(1.0, [Math]::Abs($slope1))) {
        throw "Non-linear XDF equation '$Equation' is not supported for automatic inversion."
    }
    return ($EngValue - $y0) / $slope1
}

function Read-BinElement {
    param(
        [byte[]]$Bytes,
        [long]$Address,
        [int]$SizeBits,
        [int]$TypeFlags
    )
    $sizeBytes = [int]($SizeBits / 8)
    if ($Address -lt 0 -or ($Address + $sizeBytes) -gt $Bytes.Length) {
        return [double]::NaN
    }
    $isSigned = (($TypeFlags -band 0x01) -ne 0)
    $isLsbFirst = (($TypeFlags -band 0x02) -ne 0)
    $isFloat = (($TypeFlags -band 0x10000) -ne 0)

    $slice = New-Object byte[] $sizeBytes
    [Array]::Copy($Bytes, $Address, $slice, 0, $sizeBytes)
    # .NET BitConverter is little-endian on Windows x86/x64; reverse if XDF is Big-Endian (not LSB-first)
    if (-not $isLsbFirst -and $sizeBytes -gt 1) {
        [Array]::Reverse($slice)
    }

    if ($isFloat -and $sizeBytes -eq 4) { return [double][BitConverter]::ToSingle($slice, 0) }
    if ($isFloat -and $sizeBytes -eq 8) { return [BitConverter]::ToDouble($slice, 0) }

    switch ($sizeBytes) {
        1 { if ($isSigned) { return [double]([sbyte]($slice[0] -band 0xFF)) } else { return [double]$slice[0] } }
        2 { if ($isSigned) { return [double][BitConverter]::ToInt16($slice, 0) } else { return [double][BitConverter]::ToUInt16($slice, 0) } }
        4 { if ($isSigned) { return [double][BitConverter]::ToInt32($slice, 0) } else { return [double][BitConverter]::ToUInt32($slice, 0) } }
        default { throw "Unsupported element size: $SizeBits bits" }
    }
}

function Write-BinElement {
    param(
        [byte[]]$Bytes,
        [long]$Address,
        [int]$SizeBits,
        [int]$TypeFlags,
        [double]$RawValue
    )
    $sizeBytes = [int]($SizeBits / 8)
    if ($Address -lt 0 -or ($Address + $sizeBytes) -gt $Bytes.Length) {
        throw "Write address 0x$($Address.ToString('X')) out of bounds for binary length $($Bytes.Length)."
    }
    $isSigned = (($TypeFlags -band 0x01) -ne 0)
    $isLsbFirst = (($TypeFlags -band 0x02) -ne 0)
    $isFloat = (($TypeFlags -band 0x10000) -ne 0)

    $encoded = $null
    if ($isFloat -and $sizeBytes -eq 4) {
        $encoded = [BitConverter]::GetBytes([single]$RawValue)
    } elseif ($isFloat -and $sizeBytes -eq 8) {
        $encoded = [BitConverter]::GetBytes([double]$RawValue)
    } else {
        $rounded = [long][Math]::Round($RawValue)
        switch ($sizeBytes) {
            1 {
                if ($isSigned) {
                    $v = [Math]::Max(-128, [Math]::Min(127, $rounded))
                    $encoded = [byte[]]@([byte]($v -band 0xFF))
                } else {
                    $v = [Math]::Max(0, [Math]::Min(255, $rounded))
                    $encoded = [byte[]]@([byte]$v)
                }
            }
            2 {
                if ($isSigned) {
                    $v = [int16][Math]::Max(-32768, [Math]::Min(32767, $rounded))
                    $encoded = [BitConverter]::GetBytes($v)
                } else {
                    $v = [uint16][Math]::Max(0, [Math]::Min(65535, $rounded))
                    $encoded = [BitConverter]::GetBytes($v)
                }
            }
            4 {
                if ($isSigned) {
                    $v = [int32][Math]::Max([int32]::MinValue, [Math]::Min([int32]::MaxValue, $rounded))
                    $encoded = [BitConverter]::GetBytes($v)
                } else {
                    $v = [uint32][Math]::Max(0, [Math]::Min([uint32]::MaxValue, $rounded))
                    $encoded = [BitConverter]::GetBytes($v)
                }
            }
            default { throw "Unsupported element size: $SizeBits bits" }
        }
    }

    if (-not $isLsbFirst -and $sizeBytes -gt 1) {
        [Array]::Reverse($encoded)
    }
    [Array]::Copy($encoded, 0, $Bytes, $Address, $sizeBytes)
}

function Get-XmlChild {
    param($Node, [string]$Name)
    if ($null -eq $Node) { return $null }
    return $Node.SelectSingleNode($Name)
}

function Get-XmlChildren {
    param($Node, [string]$Name)
    if ($null -eq $Node) { return @() }
    $list = $Node.SelectNodes($Name)
    if ($null -eq $list) { return @() }
    return @($list)
}

function Get-XmlAttr {
    param($Node, [string]$AttrName, [string]$Default = "")
    if ($null -eq $Node) { return $Default }
    $val = $Node.GetAttribute($AttrName)
    if ([string]::IsNullOrEmpty($val)) { return $Default }
    return $val
}

function Get-XmlText {
    param($Node, [string]$ChildName, [string]$Default = "")
    $ch = Get-XmlChild $Node $ChildName
    if ($null -eq $ch) { return $Default }
    return $ch.InnerText
}

function Load-TunerProXdf {
    param([string]$XdfPath)
    if (-not (Test-Path -LiteralPath $XdfPath)) { throw "XDF file not found: $XdfPath" }
    [xml]$xml = [System.IO.File]::ReadAllText($XdfPath)
    $root = $xml.SelectSingleNode("XDFFORMAT")
    if (-not $root) { throw "Invalid TunerPro XDF XML (missing <XDFFORMAT> root): $XdfPath" }

    $hdr = Get-XmlChild $root "XDFHEADER"
    $defTitle = Get-XmlText $hdr "deftitle" ([System.IO.Path]::GetFileNameWithoutExtension($XdfPath))
    $baseOffset = 0L
    $boNode = Get-XmlChild $hdr "BASEOFFSET"
    if ($boNode) {
        $bo = Parse-HexOrDecInt (Get-XmlAttr $boNode "offset" "0") 0
        if ((Get-XmlAttr $boNode "subtract" "0") -eq "1") { $baseOffset = -$bo } else { $baseOffset = $bo }
    }
    $defNode = Get-XmlChild $hdr "DEFAULTS"
    $defBits = [int](Parse-HexOrDecInt (Get-XmlAttr $defNode "datasizeinbits" "8") 8)
    $defFlags = 0
    if ((Get-XmlAttr $defNode "signed" "0") -eq "1") { $defFlags = $defFlags -bor 0x01 }
    if ((Get-XmlAttr $defNode "lsbfirst" "0") -eq "1") { $defFlags = $defFlags -bor 0x02 }
    if ((Get-XmlAttr $defNode "float" "0") -eq "1") { $defFlags = $defFlags -bor 0x10000 }

    $categories = @{}
    foreach ($cat in (Get-XmlChildren $hdr "CATEGORY")) {
        $idx = Get-XmlAttr $cat "index"
        $cname = Get-XmlAttr $cat "name"
        if ($idx) {
            $intKey = [int](Parse-HexOrDecInt $idx -1)
            $categories[$idx] = $cname
            if ($intKey -ge 0) { $categories["#$intKey"] = $cname }
        }
    }

    $resolveCat = {
        param([string]$CatKey)
        if ([string]::IsNullOrWhiteSpace($CatKey)) { return "" }
        if ($categories.ContainsKey($CatKey)) { return $categories[$CatKey] }
        $num = [int](Parse-HexOrDecInt $CatKey -1)
        if ($num -gt 0 -and $categories.ContainsKey("#$($num - 1)")) { return $categories["#$($num - 1)"] }
        if ($num -ge 0 -and $categories.ContainsKey("#$num")) { return $categories["#$num"] }
        return ""
    }

    $checksums = New-Object System.Collections.Generic.List[object]
    foreach ($cs in (Get-XmlChildren $root "XDFCHECKSUM")) {
        $checksums.Add([pscustomobject]@{
            Title = Get-XmlText $cs "title" "Checksum"
        })
    }

    $constants = New-Object System.Collections.Generic.List[object]
    foreach ($c in (Get-XmlChildren $root "XDFCONSTANT")) {
        $ed = Get-XmlChild $c "EMBEDDEDDATA"
        $addrStr = Get-XmlAttr $ed "mmedaddress"
        if (-not $addrStr) { continue }
        $addr = (Parse-HexOrDecInt $addrStr 0) + $baseOffset
        $bitsStr = Get-XmlAttr $ed "mmedelementsizebits"
        $bits = if ($bitsStr) { [int]$bitsStr } else { $defBits }
        $flagsStr = Get-XmlAttr $ed "mmedtypeflags"
        $flags = if ($flagsStr) { [int](Parse-HexOrDecInt $flagsStr $defFlags) } else { $defFlags }
        $mathNode = Get-XmlChild $c "MATH"
        $eq = Get-XmlAttr $mathNode "equation" "X"
        $catMem = Get-XmlChild $c "CATEGORYMEM"
        $catKey = Get-XmlAttr $catMem "category"
        $catName = & $resolveCat $catKey
        $decStr = Get-XmlText $c "decimalpl" "2"
        $constants.Add([pscustomobject]@{
            Title      = Get-XmlText $c "title" "Unnamed Constant"
            Category   = $catName
            Address    = $addr
            SizeBits   = $bits
            TypeFlags  = $flags
            Equation   = $eq
            Units      = Get-XmlText $c "units" ""
            Decimals   = [int](Parse-HexOrDecInt $decStr 2)
        })
    }

    $flagsList = New-Object System.Collections.Generic.List[object]
    foreach ($f in (Get-XmlChildren $root "XDFFLAG")) {
        $ed = Get-XmlChild $f "EMBEDDEDDATA"
        $addrStr = Get-XmlAttr $ed "mmedaddress"
        if (-not $addrStr) { continue }
        $addr = (Parse-HexOrDecInt $addrStr 0) + $baseOffset
        $bitsStr = Get-XmlAttr $ed "mmedelementsizebits"
        $bits = if ($bitsStr) { [int]$bitsStr } else { 8 }
        $mask = Parse-HexOrDecInt (Get-XmlText $f "mask" "1") 1
        $flagsList.Add([pscustomobject]@{
            Title    = Get-XmlText $f "title" "Unnamed Flag"
            Address  = $addr
            SizeBits = $bits
            Mask     = $mask
        })
    }

    $tables = New-Object System.Collections.Generic.List[object]
    foreach ($t in (Get-XmlChildren $root "XDFTABLE")) {
        $axes = Get-XmlChildren $t "XDFAXIS"
        $axX = $axes | Where-Object { (Get-XmlAttr $_ "id") -eq "x" } | Select-Object -First 1
        $axY = $axes | Where-Object { (Get-XmlAttr $_ "id") -eq "y" } | Select-Object -First 1
        $axZ = $axes | Where-Object { (Get-XmlAttr $_ "id") -eq "z" } | Select-Object -First 1
        $edZ = Get-XmlChild $axZ "EMBEDDEDDATA"
        $addrZStr = Get-XmlAttr $edZ "mmedaddress"
        if (-not $addrZStr) { continue }

        $addrZ = (Parse-HexOrDecInt $addrZStr 0) + $baseOffset
        $bitsZStr = Get-XmlAttr $edZ "mmedelementsizebits"
        $bitsZ = if ($bitsZStr) { [int]$bitsZStr } else { $defBits }
        $flagsZStr = Get-XmlAttr $edZ "mmedtypeflags"
        $flagsZ = if ($flagsZStr) { [int](Parse-HexOrDecInt $flagsZStr $defFlags) } else { $defFlags }
        $rcStr = Get-XmlAttr $edZ "mmedrowcount"
        $rowsCount = if ($rcStr) { [int]$rcStr } else { [int](Parse-HexOrDecInt (Get-XmlText $axY "indexcount" "1") 1) }
        $ccStr = Get-XmlAttr $edZ "mmedcolcount"
        $colsCount = if ($ccStr) { [int]$ccStr } else { [int](Parse-HexOrDecInt (Get-XmlText $axX "indexcount" "1") 1) }
        $majorStrideBits = [int](Parse-HexOrDecInt (Get-XmlAttr $edZ "mmedmajorstridebits" "0") 0)
        $minorStrideBits = [int](Parse-HexOrDecInt (Get-XmlAttr $edZ "mmedminorstridebits" "0") 0)
        $mathZ = Get-XmlChild $axZ "MATH"
        $eqZ = Get-XmlAttr $mathZ "equation" "X"

        $parseAxisDef = {
            param($axNode, [int]$count)
            $labels = New-Object System.Collections.Generic.List[string]
            $lblNodes = @(Get-XmlChildren $axNode "LABEL")
            if ($lblNodes.Count -gt 0) {
                foreach ($lbl in ($lblNodes | Sort-Object { [int](Get-XmlAttr $_ "index" "0") })) {
                    $labels.Add((Get-XmlAttr $lbl "value" ""))
                }
            }
            $emb = $null
            $e = Get-XmlChild $axNode "EMBEDDEDDATA"
            $eAddrStr = Get-XmlAttr $e "mmedaddress"
            if ($eAddrStr) {
                $eBitsStr = Get-XmlAttr $e "mmedelementsizebits"
                $eFlagsStr = Get-XmlAttr $e "mmedtypeflags"
                $eMath = Get-XmlChild $axNode "MATH"
                $emb = [pscustomobject]@{
                    Address   = (Parse-HexOrDecInt $eAddrStr 0) + $baseOffset
                    SizeBits  = if ($eBitsStr) { [int]$eBitsStr } else { $defBits }
                    TypeFlags = if ($eFlagsStr) { [int](Parse-HexOrDecInt $eFlagsStr $defFlags) } else { $defFlags }
                    Equation  = Get-XmlAttr $eMath "equation" "X"
                }
            }
            return [pscustomobject]@{
                Units    = Get-XmlText $axNode "units" ""
                Count    = $count
                Labels   = @($labels.ToArray())
                Embedded = $emb
            }
        }

        $catMem = Get-XmlChild $t "CATEGORYMEM"
        $catKey = Get-XmlAttr $catMem "category"
        $catName = & $resolveCat $catKey
        $decZStr = Get-XmlText $axZ "decimalpl" "2"

        $tables.Add([pscustomobject]@{
            Title           = Get-XmlText $t "title" "Unnamed Table"
            Category        = $catName
            Address         = $addrZ
            SizeBits        = $bitsZ
            TypeFlags       = $flagsZ
            RowCount        = $rowsCount
            ColCount        = $colsCount
            MajorStrideBits = $majorStrideBits
            MinorStrideBits = $minorStrideBits
            Equation        = $eqZ
            Units           = Get-XmlText $axZ "units" ""
            Decimals        = [int](Parse-HexOrDecInt $decZStr 2)
            XAxis           = & $parseAxisDef $axX $colsCount
            YAxis           = & $parseAxisDef $axY $rowsCount
        })
    }

    return [pscustomobject]@{
        Title       = $defTitle
        XdfPath     = $XdfPath
        BaseOffset  = $baseOffset
        Checksums   = $checksums.ToArray()
        Constants   = $constants.ToArray()
        Flags       = $flagsList.ToArray()
        Tables      = $tables.ToArray()
    }
}

function Get-AxisLabelsResolved {
    param($AxisDef, [byte[]]$BinBytes)
    if ($AxisDef.Embedded) {
        $e = $AxisDef.Embedded
        $stepBytes = [int]($e.SizeBits / 8)
        $out = @()
        for ($i = 0; $i -lt $AxisDef.Count; $i++) {
            $raw = Read-BinElement -Bytes $BinBytes -Address ($e.Address + $i * $stepBytes) -SizeBits $e.SizeBits -TypeFlags $e.TypeFlags
            $eng = Eval-XdfMath -Equation $e.Equation -RawValue $raw
            $out += [Math]::Round($eng, 2).ToString([System.Globalization.CultureInfo]::InvariantCulture)
        }
        return ,$out
    }
    $lbls = @($AxisDef.Labels)
    if ($lbls.Count -ge $AxisDef.Count) {
        return ,@($lbls[0..($AxisDef.Count - 1)])
    }
    $fallback = @()
    for ($i = 0; $i -lt $AxisDef.Count; $i++) { $fallback += "$i" }
    return ,$fallback
}

function Get-TableCellAddress {
    param($TableDef, [int]$Row, [int]$Col)
    $elemBytes = [int]($TableDef.SizeBits / 8)
    $isColMajor = (($TableDef.TypeFlags -band 0x04) -ne 0)
    $majorStep = if ($TableDef.MajorStrideBits -gt 0) { [int]($TableDef.MajorStrideBits / 8) } else { $elemBytes }
    $minorStep = if ($TableDef.MinorStrideBits -gt 0) { [int]($TableDef.MinorStrideBits / 8) } else { 0 }

    if ($isColMajor) {
        $colStride = if ($minorStep -gt 0) { $minorStep } else { $TableDef.RowCount * $majorStep }
        return $TableDef.Address + ($Col * $colStride) + ($Row * $majorStep)
    } else {
        $rowStride = if ($minorStep -gt 0) { $minorStep } else { $TableDef.ColCount * $majorStep }
        return $TableDef.Address + ($Row * $rowStride) + ($Col * $majorStep)
    }
}

function Read-XdfTableValues {
    param($TableDef, [byte[]]$BinBytes)
    $mat = New-Object 'object[]' $TableDef.RowCount
    for ($r = 0; $r -lt $TableDef.RowCount; $r++) {
        $rowArr = New-Object 'double[]' $TableDef.ColCount
        for ($c = 0; $c -lt $TableDef.ColCount; $c++) {
            $addr = Get-TableCellAddress -TableDef $TableDef -Row $r -Col $c
            $raw = Read-BinElement -Bytes $BinBytes -Address $addr -SizeBits $TableDef.SizeBits -TypeFlags $TableDef.TypeFlags
            $rowArr[$c] = Eval-XdfMath -Equation $TableDef.Equation -RawValue $raw
        }
        $mat[$r] = $rowArr
    }
    return ,$mat
}
