<#
.SYNOPSIS
  Holley EFI V6 (Dominator / HP / Terminator X) + TurboLamik CAN Bus 2 Log Analyzer.
  Native Windows PowerShell 5.1 (zero Python dependencies).

.DESCRIPTION
  Parses Holley V6 CSV log exports (and detects raw .dl / .dlz binary files cleanly),
  auto-maps dual widebands (O2 #1 / #2), Closed Loop Comp, Learn, Spark, Knock, VVT,
  Fuel/Oil Pressure, DBW Idle, and all 16 TurboLamik V10.76+/V10.77 CAN Bus 2 channels
  (IDs 1824 & 1825). Outputs a 0-100 Log Health Scorecard, Flex-Fuel-safe Lambda
  RPM x MAP Fuel/VE Error Histogram, Dual-Bank Balance, WOT & 8HP Shift Audit,
  optional -AuditEvents forensic traces, and structured JSON for calc_holley_ve.ps1.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Path,

    [double]$MinClt = 160.0,
    [double]$MaxDTps = 3.0,
    [double]$MaxDMap = 8.0,
    [int]$MinHits = 5,
    [double]$StoichScale = 14.64,
    [double]$PostCatOffset = 0.0,
    [int]$WbLagMs = 150,
    [bool]$IncludeLearnInError = $true,
    [int]$RpmBinStep = 400,
    [int]$MapBinStep = 10,
    [switch]$AuditEvents,
    [string]$ComparePrev = "",
    [string]$JsonSummaryOut = "",
    [string]$ExportCsv = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $Path)) {
    throw "Log file not found: $Path"
}

$item = Get-Item -LiteralPath $Path
$ext = $item.Extension.ToLowerInvariant()

if ($ext -in @(".dl", ".dlz")) {
    $fs = [System.IO.File]::OpenRead($item.FullName)
    try {
        $hdr = New-Object byte[] ([Math]::Min(16, $fs.Length))
        [void]$fs.Read($hdr, 0, $hdr.Length)
    } finally {
        $fs.Dispose()
    }
    $hexHdr = ($hdr | ForEach-Object { $_.ToString("X2") }) -join " "
    Write-Host "=== HOLLEY BINARY LOG DETECTED ($ext) ==="
    Write-Host "File      : $($item.FullName)"
    Write-Host "Size      : $([Math]::Round($item.Length / 1KB, 1)) KB"
    Write-Host "Magic Hex : $hexHdr"
    Write-Host ""
    Write-Host "NOTE: Native binary .dl/.dlz framing varies across Holley V4/V5/V6 builds."
    Write-Host "Export this log as CSV from Holley EFI V6 Datalog Viewer (File -> Export to CSV)"
    Write-Host "and pass the .csv file to parse_holley_log.ps1 for full scorecard, VE, and 8HP CAN analysis."
    Write-Host "(Once a verified V6 .dl/.dlz + matching .csv pair is available, we can enable direct native decoding.)"
    exit 0
}

function Parse-DoubleSafe {
    param([string]$Val)
    if ([string]::IsNullOrWhiteSpace($Val)) { return [double]::NaN }
    $clean = $Val.Trim().Trim('"')
    $d = 0.0
    if ([double]::TryParse($clean, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d)) {
        return $d
    }
    return [double]::NaN
}

function Get-Median {
    param([double[]]$Arr)
    if (-not $Arr -or $Arr.Count -eq 0) { return [double]::NaN }
    $sorted = [double[]]$Arr.Clone()
    [Array]::Sort($sorted)
    $n = $sorted.Length
    if (($n % 2) -eq 1) { return $sorted[[int]($n / 2)] }
    return ($sorted[($n / 2) - 1] + $sorted[$n / 2]) / 2.0
}

function Get-Mean {
    param([double[]]$Arr)
    if (-not $Arr -or $Arr.Count -eq 0) { return [double]::NaN }
    $sum = 0.0
    foreach ($v in $Arr) { $sum += $v }
    return $sum / $Arr.Count
}

# Read CSV lines and detect header row (Holley CSV exports sometimes have metadata lines above headers)
$allLines = [System.IO.File]::ReadAllLines($item.FullName)
if ($allLines.Count -lt 3) {
    throw "CSV file has too few rows: $($allLines.Count)"
}

$headerIdx = -1
for ($i = 0; $i -lt [Math]::Min(15, $allLines.Count); $i++) {
    $line = $allLines[$i]
    if ($line -match '(?i)(^|,|;|\t)\s*"?(Time|Seconds|RPM|Engine\s*RPM)"?\s*(,|;|\t)' -and $line -match '(?i)(RPM|MAP|TPS)') {
        $headerIdx = $i
        break
    }
}
if ($headerIdx -lt 0) {
    $headerIdx = 0
}

$delimiter = ","
if ($allLines[$headerIdx].Split("`t").Count -gt $allLines[$headerIdx].Split(",").Count) {
    $delimiter = "`t"
} elseif ($allLines[$headerIdx].Split(";").Count -gt $allLines[$headerIdx].Split(",").Count) {
    $delimiter = ";"
}

$rawHeaders = $allLines[$headerIdx].Split($delimiter) | ForEach-Object { $_.Trim().Trim('"') }
$dataStart = $headerIdx + 1

# Skip optional units row if second row is non-numeric text
if ($dataStart -lt $allLines.Count) {
    $probeCols = $allLines[$dataStart].Split($delimiter)
    $numericCount = 0
    foreach ($c in $probeCols) {
        if (-not [double]::IsNaN((Parse-DoubleSafe $c))) { $numericCount++ }
    }
    if ($numericCount -lt [Math]::Max(2, [int]($probeCols.Count * 0.3))) {
        $dataStart++
    }
}

# Semantic channel auto-mapper (includes verified Holley EFI V6 & TurboLamik V10.77 exact names)
$patterns = [ordered]@{
    Time           = @('^rtc$', '^time(\s*\(.*\))?$', '^seconds$', '^timestamp$', 'time\s*\[?s\]?')
    RPM            = @('^rpm$', '^engine\s*rpm$', '^eng\s*rpm$')
    MAP            = @('^map(\s*\(.*\))?$', '^manifold.*press', '^map\s*kpa$', '^map\s*psi$')
    TPS            = @('^tps(\s*\(.*\))?$', '^tb\s*position$', '^throttle\s*pos', '^dbw\s*tps$')
    Pedal          = @('^pedal\s*position$', '^pedal(\s*\(.*\))?$', '^app(\s*%)?$', '^accel.*pedal')
    O2_1           = @('^afr\s*left$', '^afr\s*1$', '^afr$', '^o2\s*#?1$', '^wb\s*1$', '^wideband\s*1$', '^lambda\s*1$', '^lambda$', '^left\s*afr$', '^bank\s*1\s*(afr|lambda)')
    O2_2           = @('^afr\s*right$', '^afr\s*2$', '^o2\s*#?2$', '^wb\s*2$', '^wideband\s*2$', '^lambda\s*2$', '^right\s*afr$', '^bank\s*2\s*(afr|lambda)')
    TargetO2       = @('^target\s*(afr|lambda)$', '^cmd\s*(afr|lambda)$', '^commanded\s*(afr|lambda)$', '^targafr$')
    CLComp         = @('^cl\s*comp(\s*%)?$', '^closed\s*loop\s*comp', '^cl\s*comp\s*1$', '^o2\s*comp')
    CLComp2        = @('^cl\s*comp\s*2$', '^closed\s*loop\s*comp\s*2$')
    Learn          = @('^current\s*learn$', '^learn(\s*%)?$', '^learn\s*comp', '^learn\s*1$', '^fuel\s*learn')
    Learn2         = @('^learn\s*2$', '^learn\s*comp\s*2$')
    CLStatus       = @('^cl\s*status$')
    FuelFlow       = @('^fuel\s*flow$', '^inj.*flow')
    InjPW          = @('^inj\s*pw$', '^injector\s*pw', '^pulse\s*width', '^ipw')
    DutyCycle      = @('^duty\s*cycle$', '^inj.*duty', '^idc')
    Spark          = @('^ignition\s*timing$', '^ign\s*timing', '^spark(\s*adv.*)?$', '^timing(\s*deg.*)?$', '^ignition\s*angle')
    BaseTiming     = @('^base\s*timing$')
    KnockRetard    = @('^knock\s*retard$', '^knock\s*ret', '^kr(\s*deg)?$', '^knock\s*corr')
    KnockLevel     = @('^knock\s*level$')
    CLT            = @('^cts$', '^clt$', '^coolant$', '^ect$')
    IAT            = @('^mat$', '^iat$', '^intake\s*air\s*temp', '^air\s*temp')
    Battery        = @('^battery$', '^batt', '^volts$')
    FuelPress      = @('^fuel\s*pressure$', '^fuel\s*press', '^fp$', '^rail\s*press')
    OilPress       = @('^oil\s*pressure$', '^oil\s*press', '^op$')
    OilTemp        = @('^oil\s*temp$')
    IAC            = @('^iac\s*position$', '^iac(\s*pos.*)?$', '^dbw\s*idle', '^idle\s*pos')
    TargetIdle     = @('^target\s*idle\s*speed$')
    Ethanol        = @('^ethanol\s*content$', '^ethanol', '^flex\s*fuel', '^alcohol')
    VVTTarget      = @('^vvt.*targ', '^cam.*targ')
    VVTActual      = @('^vvt.*(act|pos|ang)', '^cam.*(act|pos|ang)')
    Fan1           = @('^fan\s*low$', '^fan\s*#?1$', '^rad.*fan', '^cooling\s*fan')
    Fan2           = @('^fan\s*high$', '^fan\s*#?2$')
    Pump2          = @('^#2\s*fuel\s*pump$', '^fuel\s*pump\s*2')
    DFCO           = @('^dfco', '^decel.*cut', '^fuel\s*cut')
    AE             = @('^ae(\s*%)?$', '^accel\s*enrich')
    TpsRoc         = @('^tps\s*roc$')
    MapRoc         = @('^map\s*roc$')
    Holley8hpTqRed = @('^8hp\s*tq\s*reduction$')
    HolleyDbwTqRed = @('^torque\s*red\s*dbw$')
    CrankHp        = @('^crank\s*hp$')
    # TurboLamik CAN Bus 2 (IDs 1824 & 1825 — includes exact Holley 16-char & TurboLamik labels)
    TcuGear        = @('^tcu\s*gear$', 'tcu.*gear', '^gear$', '^trans.*gear', '^current\s*gear')
    TcuOilTemp     = @('^tcu\s*g\.?\s*oil\s*temp$', 'tcu.*oil.*temp', 'trans.*temp', '^tft$', '^atf.*temp')
    TcuTqRed       = @('^tcu\s*tq\s*reduction$', 'tq\s*red', 'torque\s*red', 'tcu.*red')
    TcuProgram     = @('^tcu\s*program$', 'tcu.*prog', 'drive\s*prog', 'trans.*mode')
    TcuVSS         = @('^tcu\s*vehicle\s*spee', 'tcu.*vss', 'tcu.*speed', '^vss$', '^vehicle\s*speed', '^speed$')
    TcuBlip        = @('^tcu\s*blips?$', 'tcu.*blip', 'shift\s*blip', '^blip$')
    TcuClutchSlip  = @('^tcu\s*clut?ch\s*slip$', 'clut?ch\s*slip', 'tcu.*clut?ch.*slip')
    TcuConvSlip    = @('^tcu\s*convert(er)?\s*slip$', 'conv.*slip', 'tcc\s*slip', 'tcu.*conv.*slip')
    TcuEngTorque   = @('^tcu\s*engine\s*tq$', 'tcu.*torque', 'tcu.*eng.*tq', '^engine\s*torque$')
    TcuInputRpm    = @('^tcu\s*input\s*rpm$', 'input\s*rpm', 'turbine\s*rpm')
    TcuLockupPress = @('^tcu\s*lockup\s*pres', 'lockup\s*press', 'tcc\s*press', 'tcu.*lockup')
    TcuError       = @('^tcu\s*erro[re]\s*code', 'tcu.*err', 'trans.*err', 'tcu.*fault')
    TcuNeutral     = @('^tcu\s*neutral', 'tcu.*neut', '^neutral$')
    TcuPark        = @('^tcu\s*parking', 'tcu.*park', '^park$')
    TcuBrake       = @('^tcu\s*brake', 'tcu.*brake', '^brake(\s*sw.*)?$')
    TcuTBrake      = @('^tcu\s*t-?brake', 'trans\s*brake')
}

$colMap = @{}
foreach ($role in $patterns.Keys) {
    $found = -1
    foreach ($rx in $patterns[$role]) {
        for ($c = 0; $c -lt $rawHeaders.Count; $c++) {
            if ($rawHeaders[$c] -match "(?i)$rx") {
                $found = $c
                break
            }
        }
        if ($found -ge 0) { break }
    }
    if ($found -ge 0) { $colMap[$role] = $found }
}

if (-not $colMap.ContainsKey("RPM")) {
    throw "Could not locate an RPM column in CSV headers: $($rawHeaders -join ', ')"
}

# Parse rows fast using direct column indices (handles 56MB+ 516-col Holley V6 CSVs quickly)
$idxTime = if ($colMap.ContainsKey("Time")) { $colMap["Time"] } else { -1 }
$idxRPM = $colMap["RPM"]
$idxMAP = if ($colMap.ContainsKey("MAP")) { $colMap["MAP"] } else { -1 }
$idxTPS = if ($colMap.ContainsKey("TPS")) { $colMap["TPS"] } else { -1 }
$idxPedal = if ($colMap.ContainsKey("Pedal")) { $colMap["Pedal"] } else { -1 }
$idxO2_1 = if ($colMap.ContainsKey("O2_1")) { $colMap["O2_1"] } else { -1 }
$idxO2_2 = if ($colMap.ContainsKey("O2_2")) { $colMap["O2_2"] } else { -1 }
$idxTargetO2 = if ($colMap.ContainsKey("TargetO2")) { $colMap["TargetO2"] } else { -1 }
$idxCLComp = if ($colMap.ContainsKey("CLComp")) { $colMap["CLComp"] } else { -1 }
$idxCLComp2 = if ($colMap.ContainsKey("CLComp2")) { $colMap["CLComp2"] } else { -1 }
$idxLearn = if ($colMap.ContainsKey("Learn")) { $colMap["Learn"] } else { -1 }
$idxLearn2 = if ($colMap.ContainsKey("Learn2")) { $colMap["Learn2"] } else { -1 }
$idxFuelFlow = if ($colMap.ContainsKey("FuelFlow")) { $colMap["FuelFlow"] } else { -1 }
$idxInjPW = if ($colMap.ContainsKey("InjPW")) { $colMap["InjPW"] } else { -1 }
$idxDutyCycle = if ($colMap.ContainsKey("DutyCycle")) { $colMap["DutyCycle"] } else { -1 }
$idxSpark = if ($colMap.ContainsKey("Spark")) { $colMap["Spark"] } else { -1 }
$idxKnockRetard = if ($colMap.ContainsKey("KnockRetard")) { $colMap["KnockRetard"] } else { -1 }
$idxCLT = if ($colMap.ContainsKey("CLT")) { $colMap["CLT"] } else { -1 }
$idxIAT = if ($colMap.ContainsKey("IAT")) { $colMap["IAT"] } else { -1 }
$idxBattery = if ($colMap.ContainsKey("Battery")) { $colMap["Battery"] } else { -1 }
$idxFuelPress = if ($colMap.ContainsKey("FuelPress")) { $colMap["FuelPress"] } else { -1 }
$idxOilPress = if ($colMap.ContainsKey("OilPress")) { $colMap["OilPress"] } else { -1 }
$idxIAC = if ($colMap.ContainsKey("IAC")) { $colMap["IAC"] } else { -1 }
$idxEthanol = if ($colMap.ContainsKey("Ethanol")) { $colMap["Ethanol"] } else { -1 }
$idxFan1 = if ($colMap.ContainsKey("Fan1")) { $colMap["Fan1"] } else { -1 }
$idxFan2 = if ($colMap.ContainsKey("Fan2")) { $colMap["Fan2"] } else { -1 }
$idxDFCO = if ($colMap.ContainsKey("DFCO")) { $colMap["DFCO"] } else { -1 }
$idxAE = if ($colMap.ContainsKey("AE")) { $colMap["AE"] } else { -1 }
$idxTcuGear = if ($colMap.ContainsKey("TcuGear")) { $colMap["TcuGear"] } else { -1 }
$idxTcuOilTemp = if ($colMap.ContainsKey("TcuOilTemp")) { $colMap["TcuOilTemp"] } else { -1 }
$idxTcuTqRed = if ($colMap.ContainsKey("TcuTqRed")) { $colMap["TcuTqRed"] } else { -1 }
$idxTcuProgram = if ($colMap.ContainsKey("TcuProgram")) { $colMap["TcuProgram"] } else { -1 }
$idxTcuVSS = if ($colMap.ContainsKey("TcuVSS")) { $colMap["TcuVSS"] } else { -1 }
$idxTcuBlip = if ($colMap.ContainsKey("TcuBlip")) { $colMap["TcuBlip"] } else { -1 }
$idxTcuClutchSlip = if ($colMap.ContainsKey("TcuClutchSlip")) { $colMap["TcuClutchSlip"] } else { -1 }
$idxTcuConvSlip = if ($colMap.ContainsKey("TcuConvSlip")) { $colMap["TcuConvSlip"] } else { -1 }
$idxTcuEngTorque = if ($colMap.ContainsKey("TcuEngTorque")) { $colMap["TcuEngTorque"] } else { -1 }
$idxTcuInputRpm = if ($colMap.ContainsKey("TcuInputRpm")) { $colMap["TcuInputRpm"] } else { -1 }
$idxTcuLockupPress = if ($colMap.ContainsKey("TcuLockupPress")) { $colMap["TcuLockupPress"] } else { -1 }
$idxTcuError = if ($colMap.ContainsKey("TcuError")) { $colMap["TcuError"] } else { -1 }
$idxHolley8hpTqRed = if ($colMap.ContainsKey("Holley8hpTqRed")) { $colMap["Holley8hpTqRed"] } else { -1 }
$idxHolleyDbwTqRed = if ($colMap.ContainsKey("HolleyDbwTqRed")) { $colMap["HolleyDbwTqRed"] } else { -1 }

$inv = [System.Globalization.CultureInfo]::InvariantCulture
$flt = [System.Globalization.NumberStyles]::Float
$delimChar = $delimiter[0]

$rows = New-Object System.Collections.Generic.List[object]
$sampleIdx = 0
for ($r = $dataStart; $r -lt $allLines.Count; $r++) {
    $line = $allLines[$r]
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    $parts = $line.Split($delimChar)
    if ($parts.Count -le $idxRPM) { continue }
    $rpm = 0.0
    if (-not [double]::TryParse($parts[$idxRPM], $flt, $inv, [ref]$rpm)) { continue }

    $t = [double]::NaN
    if ($idxTime -ge 0 -and $idxTime -lt $parts.Count) { [void][double]::TryParse($parts[$idxTime], $flt, $inv, [ref]$t) }
    if ([double]::IsNaN($t)) { $t = $sampleIdx * 0.02 }

    $v = 0.0
    $rows.Add([pscustomobject]@{
        Time           = $t
        RPM            = $rpm
        MAP            = if ($idxMAP -ge 0 -and $idxMAP -lt $parts.Count -and [double]::TryParse($parts[$idxMAP], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TPS            = if ($idxTPS -ge 0 -and $idxTPS -lt $parts.Count -and [double]::TryParse($parts[$idxTPS], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        Pedal          = if ($idxPedal -ge 0 -and $idxPedal -lt $parts.Count -and [double]::TryParse($parts[$idxPedal], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        O2_1           = if ($idxO2_1 -ge 0 -and $idxO2_1 -lt $parts.Count -and [double]::TryParse($parts[$idxO2_1], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        O2_2           = if ($idxO2_2 -ge 0 -and $idxO2_2 -lt $parts.Count -and [double]::TryParse($parts[$idxO2_2], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TargetO2       = if ($idxTargetO2 -ge 0 -and $idxTargetO2 -lt $parts.Count -and [double]::TryParse($parts[$idxTargetO2], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        CLComp         = if ($idxCLComp -ge 0 -and $idxCLComp -lt $parts.Count -and [double]::TryParse($parts[$idxCLComp], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        CLComp2        = if ($idxCLComp2 -ge 0 -and $idxCLComp2 -lt $parts.Count -and [double]::TryParse($parts[$idxCLComp2], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        Learn          = if ($idxLearn -ge 0 -and $idxLearn -lt $parts.Count -and [double]::TryParse($parts[$idxLearn], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        Learn2         = if ($idxLearn2 -ge 0 -and $idxLearn2 -lt $parts.Count -and [double]::TryParse($parts[$idxLearn2], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        FuelFlow       = if ($idxFuelFlow -ge 0 -and $idxFuelFlow -lt $parts.Count -and [double]::TryParse($parts[$idxFuelFlow], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        InjPW          = if ($idxInjPW -ge 0 -and $idxInjPW -lt $parts.Count -and [double]::TryParse($parts[$idxInjPW], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        DutyCycle      = if ($idxDutyCycle -ge 0 -and $idxDutyCycle -lt $parts.Count -and [double]::TryParse($parts[$idxDutyCycle], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        Spark          = if ($idxSpark -ge 0 -and $idxSpark -lt $parts.Count -and [double]::TryParse($parts[$idxSpark], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        KnockRetard    = if ($idxKnockRetard -ge 0 -and $idxKnockRetard -lt $parts.Count -and [double]::TryParse($parts[$idxKnockRetard], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        CLT            = if ($idxCLT -ge 0 -and $idxCLT -lt $parts.Count -and [double]::TryParse($parts[$idxCLT], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        IAT            = if ($idxIAT -ge 0 -and $idxIAT -lt $parts.Count -and [double]::TryParse($parts[$idxIAT], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        Battery        = if ($idxBattery -ge 0 -and $idxBattery -lt $parts.Count -and [double]::TryParse($parts[$idxBattery], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        FuelPress      = if ($idxFuelPress -ge 0 -and $idxFuelPress -lt $parts.Count -and [double]::TryParse($parts[$idxFuelPress], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        OilPress       = if ($idxOilPress -ge 0 -and $idxOilPress -lt $parts.Count -and [double]::TryParse($parts[$idxOilPress], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        IAC            = if ($idxIAC -ge 0 -and $idxIAC -lt $parts.Count -and [double]::TryParse($parts[$idxIAC], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        Ethanol        = if ($idxEthanol -ge 0 -and $idxEthanol -lt $parts.Count -and [double]::TryParse($parts[$idxEthanol], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        Fan1           = if ($idxFan1 -ge 0 -and $idxFan1 -lt $parts.Count -and [double]::TryParse($parts[$idxFan1], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        Fan2           = if ($idxFan2 -ge 0 -and $idxFan2 -lt $parts.Count -and [double]::TryParse($parts[$idxFan2], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        DFCO           = if ($idxDFCO -ge 0 -and $idxDFCO -lt $parts.Count -and [double]::TryParse($parts[$idxDFCO], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        AE             = if ($idxAE -ge 0 -and $idxAE -lt $parts.Count -and [double]::TryParse($parts[$idxAE], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TcuGear        = if ($idxTcuGear -ge 0 -and $idxTcuGear -lt $parts.Count -and [double]::TryParse($parts[$idxTcuGear], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TcuOilTemp     = if ($idxTcuOilTemp -ge 0 -and $idxTcuOilTemp -lt $parts.Count -and [double]::TryParse($parts[$idxTcuOilTemp], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TcuTqRed       = if ($idxTcuTqRed -ge 0 -and $idxTcuTqRed -lt $parts.Count -and [double]::TryParse($parts[$idxTcuTqRed], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TcuProgram     = if ($idxTcuProgram -ge 0 -and $idxTcuProgram -lt $parts.Count -and [double]::TryParse($parts[$idxTcuProgram], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TcuVSS         = if ($idxTcuVSS -ge 0 -and $idxTcuVSS -lt $parts.Count -and [double]::TryParse($parts[$idxTcuVSS], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TcuBlip        = if ($idxTcuBlip -ge 0 -and $idxTcuBlip -lt $parts.Count -and [double]::TryParse($parts[$idxTcuBlip], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TcuClutchSlip  = if ($idxTcuClutchSlip -ge 0 -and $idxTcuClutchSlip -lt $parts.Count -and [double]::TryParse($parts[$idxTcuClutchSlip], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TcuConvSlip    = if ($idxTcuConvSlip -ge 0 -and $idxTcuConvSlip -lt $parts.Count -and [double]::TryParse($parts[$idxTcuConvSlip], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TcuEngTorque   = if ($idxTcuEngTorque -ge 0 -and $idxTcuEngTorque -lt $parts.Count -and [double]::TryParse($parts[$idxTcuEngTorque], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TcuInputRpm    = if ($idxTcuInputRpm -ge 0 -and $idxTcuInputRpm -lt $parts.Count -and [double]::TryParse($parts[$idxTcuInputRpm], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TcuLockupPress = if ($idxTcuLockupPress -ge 0 -and $idxTcuLockupPress -lt $parts.Count -and [double]::TryParse($parts[$idxTcuLockupPress], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        TcuError       = if ($idxTcuError -ge 0 -and $idxTcuError -lt $parts.Count -and [double]::TryParse($parts[$idxTcuError], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        Holley8hpTqRed = if ($idxHolley8hpTqRed -ge 0 -and $idxHolley8hpTqRed -lt $parts.Count -and [double]::TryParse($parts[$idxHolley8hpTqRed], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
        HolleyDbwTqRed = if ($idxHolleyDbwTqRed -ge 0 -and $idxHolleyDbwTqRed -lt $parts.Count -and [double]::TryParse($parts[$idxHolleyDbwTqRed], $flt, $inv, [ref]$v)) { $v } else { [double]::NaN }
    })
    $sampleIdx++
}

if ($rows.Count -lt 5) {
    throw "Parsed fewer than 5 valid numeric rows from $Path"
}

# Detect sample rate & units
$dtSamples = New-Object System.Collections.Generic.List[double]
for ($i = 1; $i -lt [Math]::Min(500, $rows.Count); $i++) {
    $dt = $rows[$i].Time - $rows[$i - 1].Time
    if ($dt -gt 0.0001 -and $dt -lt 2.0) { $dtSamples.Add($dt) }
}
$dtMed = if ($dtSamples.Count -gt 0) { Get-Median $dtSamples.ToArray() } else { 0.02 }
$sampleHz = [Math]::Round(1.0 / $dtMed, 1)
$durationS = [Math]::Round($rows[$rows.Count - 1].Time - $rows[0].Time, 2)
$lagSamples = if ($WbLagMs -gt 0) { [int][Math]::Round(($WbLagMs / 1000.0) / $dtMed) } else { 0 }

# Detect AFR vs Lambda and °C vs °F and psi vs kPa
$o2Vals = @($rows | Where-Object { -not [double]::IsNaN($_.O2_1) -and $_.O2_1 -gt 0.3 } | ForEach-Object { $_.O2_1 })
$o2Med = Get-Median $o2Vals
$isO2Afr = (-not [double]::IsNaN($o2Med) -and $o2Med -gt 5.0)

$targVals = @($rows | Where-Object { -not [double]::IsNaN($_.TargetO2) -and $_.TargetO2 -gt 0.3 } | ForEach-Object { $_.TargetO2 })
$targMed = Get-Median $targVals
$isTargAfr = (-not [double]::IsNaN($targMed) -and $targMed -gt 5.0)

$cltVals = @($rows | Where-Object { -not [double]::IsNaN($_.CLT) } | ForEach-Object { $_.CLT })
$cltMax = if ($cltVals.Count -gt 0) { ($cltVals | Measure-Object -Maximum).Maximum } else { [double]::NaN }
$cltIsC = (-not [double]::IsNaN($cltMax) -and $cltMax -le 125.0)
$effectiveMinClt = if ($cltIsC -and $MinClt -gt 120.0) { ($MinClt - 32.0) * 5.0 / 9.0 } else { $MinClt }

$mapVals = @($rows | Where-Object { -not [double]::IsNaN($_.MAP) } | ForEach-Object { $_.MAP })
$mapMax = if ($mapVals.Count -gt 0) { ($mapVals | Measure-Object -Maximum).Maximum } else { [double]::NaN }
$mapIsPsi = (-not [double]::IsNaN($mapMax) -and $mapMax -le 45.0)

# Pre-compute normalized arrays & steady-state fueling error
$bins = @{} # key "MAP|RPM" -> List of errors
$allClErrors = New-Object System.Collections.Generic.List[double]
$bankSplits = New-Object System.Collections.Generic.List[double]
$wotLamErrs = New-Object System.Collections.Generic.List[double]
$wotLamMeas = New-Object System.Collections.Generic.List[double]
$wotLamTarg = New-Object System.Collections.Generic.List[double]
$wotSparks = New-Object System.Collections.Generic.List[double]
$wotFuelPress = New-Object System.Collections.Generic.List[double]
$wotKnocks = New-Object System.Collections.Generic.List[double]
$wotIdcs = New-Object System.Collections.Generic.List[double]
$wotTcuTq = New-Object System.Collections.Generic.List[double]
$wotEstTqNm = New-Object System.Collections.Generic.List[double]
$wotClutchSlip = New-Object System.Collections.Generic.List[double]
$wotFuelFlows = New-Object System.Collections.Generic.List[double]
$wotAirLbMin = New-Object System.Collections.Generic.List[double]

$lastDfcoTime = -999.0
$lastAeTime = -999.0
$normalizedExport = New-Object System.Collections.Generic.List[object]

for ($i = 0; $i -lt $rows.Count; $i++) {
    $row = $rows[$i]
    $mapKpa = if ([double]::IsNaN($row.MAP)) { [double]::NaN } elseif ($mapIsPsi) { $row.MAP * 6.89476 } else { $row.MAP }
    $cltF = if ([double]::IsNaN($row.CLT)) { [double]::NaN } elseif ($cltIsC) { $row.CLT * 9.0 / 5.0 + 32.0 } else { $row.CLT }

    # Wideband lag alignment
    $wbIdx = [Math]::Min($rows.Count - 1, $i + $lagSamples)
    $wbRow = $rows[$wbIdx]

    $lam1 = if ([double]::IsNaN($wbRow.O2_1)) { [double]::NaN } elseif ($isO2Afr) { $wbRow.O2_1 / $StoichScale } else { $wbRow.O2_1 }
    $lam2 = if ([double]::IsNaN($wbRow.O2_2)) { [double]::NaN } elseif ($isO2Afr) { $wbRow.O2_2 / $StoichScale } else { $wbRow.O2_2 }
    $lamTarg = if ([double]::IsNaN($row.TargetO2)) { [double]::NaN } elseif ($isTargAfr) { $row.TargetO2 / $StoichScale } else { $row.TargetO2 }

    $lamAvg = if (-not [double]::IsNaN($lam1) -and -not [double]::IsNaN($lam2)) {
        ($lam1 + $lam2) / 2.0
    } elseif (-not [double]::IsNaN($lam1)) {
        $lam1
    } else {
        $lam2
    }

    $clComp = if ([double]::IsNaN($row.CLComp)) { 0.0 } elseif (-not [double]::IsNaN($row.CLComp2)) { ($row.CLComp + $row.CLComp2) / 2.0 } else { $row.CLComp }
    $learn = if (-not $IncludeLearnInError -or [double]::IsNaN($row.Learn)) { 0.0 } elseif (-not [double]::IsNaN($row.Learn2)) { ($row.Learn + $row.Learn2) / 2.0 } else { $row.Learn }

    # DFCO & AE settling guards
    if ((-not [double]::IsNaN($row.DFCO) -and $row.DFCO -gt 0.5) -or (-not [double]::IsNaN($row.InjPW) -and $row.InjPW -le 0.05 -and $row.RPM -gt 1000)) {
        $lastDfcoTime = $row.Time
    }
    if (-not [double]::IsNaN($row.AE) -and [Math]::Abs($row.AE) -gt 1.0) {
        $lastAeTime = $row.Time
    }

    $dTps = if ($i -gt 0 -and -not [double]::IsNaN($row.TPS) -and -not [double]::IsNaN($rows[$i - 1].TPS)) { [Math]::Abs($row.TPS - $rows[$i - 1].TPS) } else { 0.0 }
    $prevMapKpa = if ($i -gt 0 -and -not [double]::IsNaN($rows[$i - 1].MAP)) { if ($mapIsPsi) { $rows[$i - 1].MAP * 6.89476 } else { $rows[$i - 1].MAP } } else { $mapKpa }
    $dMap = if (-not [double]::IsNaN($mapKpa) -and -not [double]::IsNaN($prevMapKpa)) { [Math]::Abs($mapKpa - $prevMapKpa) } else { 0.0 }

    $isWot = ((-not [double]::IsNaN($row.TPS) -and $row.TPS -ge 80.0) -or (-not [double]::IsNaN($mapKpa) -and $mapKpa -ge 92.0 -and $row.RPM -ge 2500))
    $lamEffective = if ($isWot -and $PostCatOffset -gt 0.0 -and -not [double]::IsNaN($lamAvg)) { $lamAvg - $PostCatOffset } else { $lamAvg }

    $totErrPct = [double]::NaN
    if (-not [double]::IsNaN($lamEffective) -and -not [double]::IsNaN($lamTarg) -and $lamEffective -ge 0.65 -and $lamEffective -le 1.35 -and $lamTarg -ge 0.65 -and $lamTarg -le 1.25) {
        $totErrPct = ((1.0 + ($clComp + $learn) / 100.0) * ($lamEffective / $lamTarg) - 1.0) * 100.0
    }

    $idc = if (-not [double]::IsNaN($row.DutyCycle)) {
        $row.DutyCycle
    } elseif (-not [double]::IsNaN($row.InjPW)) {
        ($row.InjPW * $row.RPM) / 1200.0
    } else {
        [double]::NaN
    }

    # Estimate crank torque (Nm) from total fuel flow (lb/hr) if available: HP ≈ FuelFlow / BSFC (0.48 NA), Nm = HP * 7127 / RPM
    $estTqNm = [double]::NaN
    if (-not [double]::IsNaN($row.FuelFlow) -and $row.FuelFlow -gt 10.0 -and $row.RPM -gt 1500) {
        $estHp = $row.FuelFlow / 0.48
        $estTqNm = ($estHp * 7127.0) / $row.RPM
    }

    $isWarm = ([double]::IsNaN($row.CLT) -or $row.CLT -ge $effectiveMinClt)
    $isSettled = (($row.Time - $lastDfcoTime) -ge 0.8 -and ($row.Time - $lastAeTime) -ge 0.5)
    $noShiftCut = ([double]::IsNaN($row.TcuTqRed) -or $row.TcuTqRed -le 2.0)

    if ($isWarm -and $isSettled -and $noShiftCut -and $row.RPM -ge 500 -and $dTps -le $MaxDTps -and $dMap -le $MaxDMap -and -not [double]::IsNaN($totErrPct) -and -not [double]::IsNaN($mapKpa)) {
        $rpmBin = [int]([Math]::Round($row.RPM / $RpmBinStep) * $RpmBinStep)
        $mapBin = [int]([Math]::Round($mapKpa / $MapBinStep) * $MapBinStep)
        $key = "$mapBin|$rpmBin"
        if (-not $bins.ContainsKey($key)) {
            $bins[$key] = New-Object System.Collections.Generic.List[double]
        }
        $bins[$key].Add($totErrPct)
        if (-not $isWot) { $allClErrors.Add($totErrPct) }

        if (-not [double]::IsNaN($lam1) -and -not [double]::IsNaN($lam2) -and $lam1 -gt 0.65 -and $lam2 -gt 0.65) {
            $bankSplits.Add((($lam1 - $lam2) / (($lam1 + $lam2) / 2.0)) * 100.0)
        }
    }

    if ($isWot -and $row.RPM -ge 2500 -and $noShiftCut) {
        if (-not [double]::IsNaN($totErrPct)) { $wotLamErrs.Add($totErrPct) }
        if (-not [double]::IsNaN($lamEffective)) { $wotLamMeas.Add($lamEffective) }
        if (-not [double]::IsNaN($lamTarg)) { $wotLamTarg.Add($lamTarg) }
        if (-not [double]::IsNaN($row.Spark)) { $wotSparks.Add($row.Spark) }
        if (-not [double]::IsNaN($row.FuelPress)) { $wotFuelPress.Add($row.FuelPress) }
        if (-not [double]::IsNaN($row.KnockRetard)) { $wotKnocks.Add([Math]::Abs($row.KnockRetard)) }
        if (-not [double]::IsNaN($idc)) { $wotIdcs.Add($idc) }
        if (-not [double]::IsNaN($row.TcuEngTorque) -and $row.TcuEngTorque -gt 50) { $wotTcuTq.Add($row.TcuEngTorque) }
        if (-not [double]::IsNaN($estTqNm)) { $wotEstTqNm.Add($estTqNm) }
        if (-not [double]::IsNaN($row.TcuClutchSlip)) { $wotClutchSlip.Add([Math]::Abs($row.TcuClutchSlip)) }
        if (-not [double]::IsNaN($row.FuelFlow) -and $row.FuelFlow -gt 10) {
            $wotFuelFlows.Add($row.FuelFlow)
            if (-not [double]::IsNaN($lamEffective) -and $lamEffective -gt 0.5) {
                $wotAirLbMin.Add(($row.FuelFlow * ($lamEffective * $StoichScale)) / 60.0)
            }
        }
    }

    if ($ExportCsv) {
        $normalizedExport.Add([pscustomobject]@{
            Time           = [Math]::Round($row.Time, 3)
            RPM            = [Math]::Round($row.RPM, 1)
            MAP_kPa        = if ([double]::IsNaN($mapKpa)) { "" } else { [Math]::Round($mapKpa, 1) }
            TPS            = if ([double]::IsNaN($row.TPS)) { "" } else { [Math]::Round($row.TPS, 1) }
            Lambda1        = if ([double]::IsNaN($lam1)) { "" } else { [Math]::Round($lam1, 4) }
            Lambda2        = if ([double]::IsNaN($lam2)) { "" } else { [Math]::Round($lam2, 4) }
            LambdaTarget   = if ([double]::IsNaN($lamTarg)) { "" } else { [Math]::Round($lamTarg, 4) }
            CLCompPct      = [Math]::Round($clComp, 2)
            LearnPct       = [Math]::Round($learn, 2)
            TotalErrPct    = if ([double]::IsNaN($totErrPct)) { "" } else { [Math]::Round($totErrPct, 2) }
            Spark          = if ([double]::IsNaN($row.Spark)) { "" } else { [Math]::Round($row.Spark, 2) }
            KnockRetard    = if ([double]::IsNaN($row.KnockRetard)) { "" } else { [Math]::Round($row.KnockRetard, 2) }
            IDC_Pct        = if ([double]::IsNaN($idc)) { "" } else { [Math]::Round($idc, 1) }
            CLT_F          = if ([double]::IsNaN($cltF)) { "" } else { [Math]::Round($cltF, 1) }
            TcuGear        = if ([double]::IsNaN($row.TcuGear)) { "" } else { [int]$row.TcuGear }
            TcuTqRed       = if ([double]::IsNaN($row.TcuTqRed)) { "" } else { [Math]::Round($row.TcuTqRed, 1) }
            TcuClutchSlip  = if ([double]::IsNaN($row.TcuClutchSlip)) { "" } else { [Math]::Round($row.TcuClutchSlip, 2) }
            TcuEngTorque   = if ([double]::IsNaN($row.TcuEngTorque)) { "" } else { [Math]::Round($row.TcuEngTorque, 1) }
        })
    }
}

# Detect TurboLamik 8HP CAN shifts & TCC Lockup Surge / Unlock Response
$shiftEvents = New-Object System.Collections.Generic.List[object]
$tcuCanActive = $colMap.ContainsKey("TcuGear") -or $colMap.ContainsKey("TcuTqRed") -or $colMap.ContainsKey("TcuOilTemp")
$tccUnDRpm = New-Object System.Collections.Generic.List[double]
$tccLkDRpm = New-Object System.Collections.Generic.List[double]
$tccLkDSlip = New-Object System.Collections.Generic.List[double]
$tccLkSlip = New-Object System.Collections.Generic.List[double]
$tccLkPress = New-Object System.Collections.Generic.List[double]
$tccByGear = @{}
$tccUnlockMs = New-Object System.Collections.Generic.List[double]

if ($colMap.ContainsKey("TcuGear")) {
    for ($i = 1; $i -lt $rows.Count; $i++) {
        $rPrev = $rows[$i - 1]
        $rCurr = $rows[$i]
        $gPrev = $rPrev.TcuGear
        $gCurr = $rCurr.TcuGear
        if (-not [double]::IsNaN($gPrev) -and -not [double]::IsNaN($gCurr) -and $gPrev -ge 1 -and $gCurr -ge 1 -and [int]$gCurr -ne [int]$gPrev) {
            # Gather 0.3s window around shift
            $winStart = [Math]::Max(0, $i - [int](0.15 / $dtMed))
            $winEnd = [Math]::Min($rows.Count - 1, $i + [int](0.25 / $dtMed))
            $pkTqRed = 0.0; $minSpk = 999.0; $pkSlip = 0.0; $pkRpm = 0.0
            for ($k = $winStart; $k -le $winEnd; $k++) {
                if (-not [double]::IsNaN($rows[$k].TcuTqRed) -and $rows[$k].TcuTqRed -gt $pkTqRed) { $pkTqRed = $rows[$k].TcuTqRed }
                if (-not [double]::IsNaN($rows[$k].Spark) -and $rows[$k].Spark -lt $minSpk) { $minSpk = $rows[$k].Spark }
                if (-not [double]::IsNaN($rows[$k].TcuClutchSlip) -and [Math]::Abs($rows[$k].TcuClutchSlip) -gt $pkSlip) { $pkSlip = [Math]::Abs($rows[$k].TcuClutchSlip) }
                if ($rows[$k].RPM -gt $pkRpm) { $pkRpm = $rows[$k].RPM }
            }
            $shiftEvents.Add([pscustomobject]@{
                Time         = [Math]::Round($rCurr.Time, 2)
                Transition   = "$([int]$gPrev)->$([int]$gCurr)"
                PeakRPM      = [Math]::Round($pkRpm, 0)
                TPS          = if ([double]::IsNaN($rCurr.TPS)) { $null } else { [Math]::Round($rCurr.TPS, 1) }
                PeakTqRedPct = [Math]::Round($pkTqRed, 1)
                MinSparkDeg  = if ($minSpk -lt 900) { [Math]::Round($minSpk, 1) } else { $null }
                PeakSlipPct  = [Math]::Round($pkSlip, 2)
            })
        }

        # Steady-pedal TCC Lockup Surge Audit (Gears 4-8)
        if (-not [double]::IsNaN($gPrev) -and -not [double]::IsNaN($gCurr) -and [int]$gPrev -eq [int]$gCurr -and $gCurr -ge 4 -and $gCurr -le 8 -and
            -not [double]::IsNaN($rCurr.TcuInputRpm) -and -not [double]::IsNaN($rPrev.TcuInputRpm) -and -not [double]::IsNaN($rCurr.TcuLockupPress)) {
            $dtStep = $rCurr.Time - $rPrev.Time
            $pedCurr = if (-not [double]::IsNaN($rCurr.Pedal)) { $rCurr.Pedal } else { $rCurr.TPS }
            $pedPrev = if (-not [double]::IsNaN($rPrev.Pedal)) { $rPrev.Pedal } else { $rPrev.TPS }
            if ($dtStep -gt 0.0 -and $dtStep -le 0.15 -and -not [double]::IsNaN($pedCurr) -and -not [double]::IsNaN($pedPrev) -and
                $pedCurr -ge 10.0 -and $pedCurr -le 50.0 -and [Math]::Abs($pedCurr - $pedPrev) -le 1.0) {
                $dRpm = [Math]::Abs($rCurr.RPM - $rPrev.RPM)
                $s0 = $rPrev.RPM - $rPrev.TcuInputRpm
                $s1 = $rCurr.RPM - $rCurr.TcuInputRpm
                $dSlip = [Math]::Abs($s1 - $s0)
                if ($rCurr.TcuLockupPress -le 5.0) {
                    $tccUnDRpm.Add($dRpm)
                } elseif ($rCurr.TcuLockupPress -gt 15.0) {
                    $tccLkDRpm.Add($dRpm)
                    $tccLkDSlip.Add($dSlip)
                    $tccLkSlip.Add($s1)
                    $tccLkPress.Add($rCurr.TcuLockupPress)
                    $gi = [int]$gCurr
                    if (-not $tccByGear.ContainsKey($gi)) {
                        $tccByGear[$gi] = New-Object System.Collections.Generic.List[object]
                    }
                    $tccByGear[$gi].Add([pscustomobject]@{ Slip = $s1; DSlip = $dSlip; DRpm = $dRpm; TccP = $rCurr.TcuLockupPress })
                }
            }
        }

        # High-pressure TCC unlock latency (>=100 -> <=5)
        if (-not [double]::IsNaN($rPrev.TcuLockupPress) -and -not [double]::IsNaN($rCurr.TcuLockupPress) -and $rPrev.TcuLockupPress -ge 100.0 -and $rCurr.TcuLockupPress -lt 100.0) {
            for ($j = $i; $j -lt [Math]::Min($rows.Count, $i + 30); $j++) {
                if (-not [double]::IsNaN($rows[$j].TcuLockupPress) -and $rows[$j].TcuLockupPress -le 5.0) {
                    $tccUnlockMs.Add(($rows[$j].Time - $rPrev.Time) * 1000.0)
                    break
                }
            }
        }
    }
}

$tccUnMeanDRpm = Get-Mean $tccUnDRpm.ToArray()
$tccLkMeanDRpm = Get-Mean $tccLkDRpm.ToArray()
$tccLkMeanDSlip = Get-Mean $tccLkDSlip.ToArray()
$tccLkMedSlip = Get-Median $tccLkSlip.ToArray()
$tccUnlockMaxMs = if ($tccUnlockMs.Count -gt 0) { ($tccUnlockMs | Measure-Object -Maximum).Maximum } else { [double]::NaN }

# Cold-Start Cranking & Post-Start Autopsy (if log captures cranking < 120F)
$coldStartInfo = $null
$startCltF = if (-not [double]::IsNaN($rows[0].CLT)) { if ($cltIsC) { $rows[0].CLT * 9.0 / 5.0 + 32.0 } else { $rows[0].CLT } } else { [double]::NaN }
if (-not [double]::IsNaN($startCltF) -and $startCltF -lt 120.0) {
    $crankRows = @($rows | Where-Object { $_.RPM -ge 60 -and $_.RPM -le 450 })
    $runRows = @($rows | Where-Object { $_.RPM -ge 600 })
    if ($crankRows.Count -ge 3 -and $runRows.Count -ge 20) {
        $firstRunT = $runRows[0].Time
        $post30 = @($rows | Where-Object { $_.Time -ge $firstRunT -and $_.Time -le ($firstRunT + 30.0) -and $_.RPM -gt 200 })
        $post30To90 = @($rows | Where-Object { $_.Time -ge ($firstRunT + 35.0) -and $_.Time -le ($firstRunT + 90.0) -and $_.RPM -gt 400 -and -not [double]::IsNaN($_.CLComp) })
        $crankPws = @($crankRows | Where-Object { -not [double]::IsNaN($_.InjPW) } | ForEach-Object { $_.InjPW })
        $postCl = @($post30 | Where-Object { -not [double]::IsNaN($_.CLComp) } | ForEach-Object { $_.CLComp })
        $lateCl = @($post30To90 | ForEach-Object { $_.CLComp })
        $earlyIac = @($rows | Where-Object { $_.Time -ge $firstRunT -and $_.Time -le ($firstRunT + 2.0) -and -not [double]::IsNaN($_.IAC) } | ForEach-Object { $_.IAC })
        $postHoldIac = @($rows | Where-Object { $_.Time -ge ($firstRunT + 2.2) -and $_.Time -le ($firstRunT + 8.5) -and -not [double]::IsNaN($_.IAC) } | ForEach-Object { $_.IAC })
        $startIacMed = if ($earlyIac.Count -gt 0) { [Math]::Round((Get-Median $earlyIac), 1) } else { $null }
        $postHoldMaxIac = if ($postHoldIac.Count -gt 0) { [Math]::Round(($postHoldIac | Measure-Object -Maximum).Maximum, 1) } else { $null }
        $postMinRpmVal = if ($post30.Count -gt 0) { [Math]::Round(($post30 | Measure-Object -Property RPM -Minimum).Minimum, 0) } else { $null }
        $iacHoldStarved = ($null -ne $postMinRpmVal -and $postMinRpmVal -lt 650 -and $null -ne $startIacMed -and $null -ne $postHoldMaxIac -and ($postHoldMaxIac - $startIacMed) -ge 10.0)
        $coldStartInfo = [pscustomobject]@{
            StartCltF         = [Math]::Round($startCltF, 1)
            PeakCrankPwMs     = if ($crankPws.Count -gt 0) { [Math]::Round(($crankPws | Measure-Object -Maximum).Maximum, 2) } else { $null }
            PostStartMinRpm   = $postMinRpmVal
            PostStartMinCl    = if ($postCl.Count -gt 0) { [Math]::Round(($postCl | Measure-Object -Minimum).Minimum, 1) } else { $null }
            PostDecayMeanCl   = if ($lateCl.Count -gt 0) { [Math]::Round((Get-Mean $lateCl), 1) } else { $null }
            StartIacPct       = $startIacMed
            PostHoldMaxIacPct = $postHoldMaxIac
            IacHoldCapFlag    = $iacHoldStarved
        }
    }
}

# Summary statistics & 0-100 Log Health Scorecard
$clMeanErr = Get-Mean $allClErrors.ToArray()
$clAbsMean = if ($allClErrors.Count -gt 0) { Get-Mean (@($allClErrors | ForEach-Object { [Math]::Abs($_) })) } else { [double]::NaN }
$b1b2MeanSplit = Get-Mean $bankSplits.ToArray()
$wotMeanErr = Get-Mean $wotLamErrs.ToArray()
$wotMeanLam = Get-Mean $wotLamMeas.ToArray()
$wotMeanTarg = Get-Mean $wotLamTarg.ToArray()
$wotMaxSpark = if ($wotSparks.Count -gt 0) { ($wotSparks | Measure-Object -Maximum).Maximum } else { [double]::NaN }
$wotMaxKr = if ($wotKnocks.Count -gt 0) { ($wotKnocks | Measure-Object -Maximum).Maximum } else { 0.0 }
$wotMinFp = if ($wotFuelPress.Count -gt 0) { ($wotFuelPress | Measure-Object -Minimum).Minimum } else { [double]::NaN }
$wotMaxFp = if ($wotFuelPress.Count -gt 0) { ($wotFuelPress | Measure-Object -Maximum).Maximum } else { [double]::NaN }
$wotFpDrop = if (-not [double]::IsNaN($wotMinFp) -and -not [double]::IsNaN($wotMaxFp)) { [Math]::Round(($wotMaxFp - $wotMinFp), 1) } else { [double]::NaN }
$wotPeakFuelFlow = if ($wotFuelFlows.Count -gt 0) { [Math]::Round(($wotFuelFlows | Measure-Object -Maximum).Maximum, 1) } else { [double]::NaN }
$wotPeakAirLbMin = if ($wotAirLbMin.Count -gt 0) { [Math]::Round(($wotAirLbMin | Measure-Object -Maximum).Maximum, 2) } else { [double]::NaN }
$wotEstCrankHp = if (-not [double]::IsNaN($wotPeakFuelFlow)) { [Math]::Round(($wotPeakFuelFlow / 0.48), 0) } else { [double]::NaN }
$wotEstRwhp = if (-not [double]::IsNaN($wotEstCrankHp)) { [Math]::Round(($wotEstCrankHp * 0.855), 0) } else { [double]::NaN }
$wotMaxIdc = if ($wotIdcs.Count -gt 0) { ($wotIdcs | Measure-Object -Maximum).Maximum } else { [double]::NaN }
$peakRpm = ($rows | Measure-Object -Property RPM -Maximum).Maximum
$minBatt = ($rows | Where-Object { -not [double]::IsNaN($_.Battery) -and $_.RPM -gt 400 } | Measure-Object -Property Battery -Minimum).Minimum
$minOilP = ($rows | Where-Object { -not [double]::IsNaN($_.OilPress) -and $_.RPM -gt 400 } | Measure-Object -Property OilPress -Minimum).Minimum
$maxTransTemp = ($rows | Where-Object { -not [double]::IsNaN($_.TcuOilTemp) } | Measure-Object -Property TcuOilTemp -Maximum).Maximum
$tcuMaxErrCode = ($rows | Where-Object { -not [double]::IsNaN($_.TcuError) } | Measure-Object -Property TcuError -Maximum).Maximum
$wotMaxSlip = if ($wotClutchSlip.Count -gt 0) { ($wotClutchSlip | Measure-Object -Maximum).Maximum } else { 0.0 }

$score = 100
$pillars = New-Object System.Collections.Generic.List[object]

# 1. Fueling Convergence
$p1 = "PASS"
if (-not [double]::IsNaN($clAbsMean)) {
    if ($clAbsMean -gt 6.0) { $p1 = "ALERT"; $score -= 18 }
    elseif ($clAbsMean -gt 3.0) { $p1 = "WARN"; $score -= 8 }
}
$pillars.Add([pscustomobject]@{ Pillar = "Closed-Loop/Learn Fueling"; Status = $p1; Detail = if ([double]::IsNaN($clMeanErr)) { "No steady CL data" } else { "Mean $([Math]::Round($clMeanErr,2))% (|err| $([Math]::Round($clAbsMean,2))%, n=$($allClErrors.Count))" } })

# 2. Dual-Bank Balance
$p2 = "PASS"
if (-not [double]::IsNaN($b1b2MeanSplit)) {
    if ([Math]::Abs($b1b2MeanSplit) -gt 5.0) { $p2 = "ALERT"; $score -= 12 }
    elseif ([Math]::Abs($b1b2MeanSplit) -gt 3.0) { $p2 = "WARN"; $score -= 5 }
}
$pillars.Add([pscustomobject]@{ Pillar = "Dual-Bank O2 Balance"; Status = $p2; Detail = if ([double]::IsNaN($b1b2MeanSplit)) { "Single O2 / N/A" } else { "B1-B2 split $([Math]::Round($b1b2MeanSplit,2))%" } })

# 3. WOT Fueling Safety
$p3 = "PASS"
if (-not [double]::IsNaN($wotMeanErr)) {
    if ($wotMeanErr -gt 4.0) { $p3 = "ALERT"; $score -= 20 }
    elseif ([Math]::Abs($wotMeanErr) -gt 2.5) { $p3 = "WARN"; $score -= 8 }
}
$pillars.Add([pscustomobject]@{ Pillar = "WOT Fueling Safety"; Status = $p3; Detail = if ([double]::IsNaN($wotMeanLam)) { "No WOT pulls in log" } else { "Meas $([Math]::Round($wotMeanLam,3)) vs Targ $([Math]::Round($wotMeanTarg,3)) lam ($([Math]::Round($wotMeanErr,2))%)" } })

# 4. Spark & Knock
$p4 = "PASS"
if ($wotMaxKr -ge 3.0) { $p4 = "ALERT"; $score -= 20 }
elseif ($wotMaxKr -ge 1.0) { $p4 = "WARN"; $score -= 8 }
$pillars.Add([pscustomobject]@{ Pillar = "WOT Spark & Knock"; Status = $p4; Detail = "Peak KR $([Math]::Round($wotMaxKr,2)) deg, Max WOT Spark $(if ([double]::IsNaN($wotMaxSpark)) {'N/A'} else { "$([Math]::Round($wotMaxSpark,1)) deg" })" })

# 5. Injector Duty Cycle
$p5 = "PASS"
if (-not [double]::IsNaN($wotMaxIdc)) {
    if ($wotMaxIdc -ge 90.0) { $p5 = "ALERT"; $score -= 15 }
    elseif ($wotMaxIdc -ge 80.0) { $p5 = "WARN"; $score -= 6 }
}
$pillars.Add([pscustomobject]@{ Pillar = "Injector Headroom"; Status = $p5; Detail = if ([double]::IsNaN($wotMaxIdc)) { "No IPW/IDC channel" } else { "Peak WOT IDC $([Math]::Round($wotMaxIdc,1))%" } })

# 6. Fuel & Oil Pressure
$p6 = "PASS"
if ($null -ne $minOilP -and $minOilP -lt 20.0) { $p6 = "ALERT"; $score -= 15 }
elseif ($null -ne $minOilP -and $minOilP -lt 25.0) { $p6 = "WARN"; $score -= 5 }
if (-not [double]::IsNaN($wotFpDrop) -and $wotFpDrop -ge 6.0) { $p6 = "ALERT"; $score -= 12 }
elseif (-not [double]::IsNaN($wotFpDrop) -and $wotFpDrop -ge 4.0 -and $p6 -eq "PASS") { $p6 = "WARN"; $score -= 5 }
$fpDetail = if ([double]::IsNaN($wotMinFp)) { "N/A" } else { "$([Math]::Round($wotMinFp,1))-$([Math]::Round($wotMaxFp,1)) psi (drop $wotFpDrop psi)" }
$pillars.Add([pscustomobject]@{ Pillar = "Fuel & Oil Pressure"; Status = $p6; Detail = "Min OilP $(if ($null -eq $minOilP) {'N/A'} else {"$([Math]::Round($minOilP,1)) psi"}), WOT FuelP $fpDetail" })

# 7. Charging Voltage
$p7 = "PASS"
if ($null -ne $minBatt -and $minBatt -lt 12.4) { $p7 = "ALERT"; $score -= 10 }
elseif ($null -ne $minBatt -and $minBatt -lt 13.0) { $p7 = "WARN"; $score -= 4 }
$pillars.Add([pscustomobject]@{ Pillar = "Charging & Electrical"; Status = $p7; Detail = if ($null -eq $minBatt) { "No Battery channel" } else { "Min Running $([Math]::Round($minBatt,2)) V" } })

# 8. TurboLamik 8HP CAN Health
$p8 = "PASS"
if (-not $tcuCanActive) {
    $p8 = "INFO"
} else {
    if ($null -ne $tcuMaxErrCode -and $tcuMaxErrCode -gt 0) { $p8 = "ALERT"; $score -= 15 }
    elseif ($wotMaxSlip -gt 6.0) { $p8 = "ALERT"; $score -= 12 }
    elseif ($wotMaxSlip -gt 3.5 -or ($null -ne $maxTransTemp -and $maxTransTemp -gt 215)) { $p8 = "WARN"; $score -= 5 }
}
$pillars.Add([pscustomobject]@{ Pillar = "TurboLamik 8HP CAN"; Status = $p8; Detail = if (-not $tcuCanActive) { "No CAN ID 1824/1825 channels mapped" } else { "Shifts=$($shiftEvents.Count), WOT Max Slip=$([Math]::Round($wotMaxSlip,2))%, Max TFT=$(if ($null -eq $maxTransTemp){'N/A'}else{[Math]::Round($maxTransTemp,1)}), Err=$(if ($null -eq $tcuMaxErrCode){0}else{[int]$tcuMaxErrCode})" } })

$score = [Math]::Max(0, $score)

# Build histogram output
$binList = New-Object System.Collections.Generic.List[object]
foreach ($k in ($bins.Keys | Sort-Object { [int]($_.Split('|')[0]) }, { [int]($_.Split('|')[1]) })) {
    $vals = $bins[$k]
    if ($vals.Count -lt $MinHits) { continue }
    $partsK = $k.Split('|')
    $binList.Add([pscustomobject]@{
        MAP_kPa  = [int]$partsK[0]
        RPM      = [int]$partsK[1]
        Hits     = $vals.Count
        MeanErr  = [Math]::Round((Get-Mean $vals.ToArray()), 2)
        MedErr   = [Math]::Round((Get-Median $vals.ToArray()), 2)
    })
}

# Print report
Write-Host "=================================================================="
Write-Host " HOLLEY EFI V6 + TURBOLAMIK 8HP LOG ANALYSIS REPORT"
Write-Host "=================================================================="
Write-Host "File         : $($item.Name)"
Write-Host "Rows / Rate  : $($rows.Count) samples | $sampleHz Hz | Duration: $durationS s | Peak RPM: $([Math]::Round($peakRpm,0))"
Write-Host "Scaling      : O2=$(if($isO2Afr){"AFR/$StoichScale"}else{"Lambda"}), MAP=$(if($mapIsPsi){'psi->kPa'}else{'kPa'}), CLT=$(if($cltIsC){'C->F'}else{'F'}), WbLag=${WbLagMs}ms ($lagSamples samp), PostCat=$PostCatOffset"
Write-Host "Mapped Roles : $(($colMap.Keys | Sort-Object) -join ', ')"
Write-Host ""
Write-Host "=== LOG HEALTH SCORECARD: $score / 100 ==="
foreach ($p in $pillars) {
    Write-Host ("  [{0,-5}] {1,-26} : {2}" -f $p.Status, $p.Pillar, $p.Detail)
}

Write-Host ""
Write-Host "=== STEADY-STATE FUEL / VE ERROR BINS (Hits >= $MinHits) ==="
if ($binList.Count -eq 0) {
    Write-Host "  (No steady-state cells met MinHits=$MinHits)"
} else {
    Write-Host ("  {0,7} {1,7} {2,6} {3,10} {4,10}" -f "MAP_kPa", "RPM", "Hits", "MeanErr%", "MedErr%")
    foreach ($b in $binList) {
        Write-Host ("  {0,7} {1,7} {2,6} {3,10:F2} {4,10:F2}" -f $b.MAP_kPa, $b.RPM, $b.Hits, $b.MeanErr, $b.MedErr)
    }
}

if ($tcuCanActive) {
    Write-Host ""
    Write-Host "=== TURBOLAMIK 8HP CAN BUS 2 (IDs 1824 & 1825) SHIFT & TORQUE AUDIT ==="
    if ($wotTcuTq.Count -gt 0 -and $wotEstTqNm.Count -gt 0) {
        $tcuAvgTq = Get-Mean $wotTcuTq.ToArray()
        $estAvgTq = Get-Mean $wotEstTqNm.ToArray()
        $tqRatio = ($tcuAvgTq / $estAvgTq) * 100.0
        Write-Host ("  WOT Torque Cross-Check: TurboLamik Est={0:F0} Nm vs Holley Fuel-Flow Est={1:F0} Nm ({2:F1}%)" -f $tcuAvgTq, $estAvgTq, $tqRatio)
        if ($tqRatio -lt 80.0) {
            Write-Host "  [WARN] TurboLamik torque model is >20% below fuel-flow crank torque at WOT -> risk of clutch under-clamping!"
        }
    }
    if ($shiftEvents.Count -eq 0) {
        Write-Host "  No gear transitions detected."
    } else {
        Write-Host ("  {0,7} {1,8} {2,8} {3,6} {4,10} {5,9} {6,9}" -f "Time_s", "Shift", "PeakRPM", "TPS%", "PkTqRed%", "MinSpk", "PkSlip%")
        foreach ($s in ($shiftEvents | Select-Object -First 25)) {
            Write-Host ("  {0,7:F2} {1,8} {2,8} {3,6} {4,10:F1} {5,9} {6,9:F2}" -f $s.Time, $s.Transition, $s.PeakRPM, $s.TPS, $s.PeakTqRedPct, $s.MinSparkDeg, $s.PeakSlipPct)
        }
    }

    if ($tccLkDRpm.Count -gt 0 -or $tccUnDRpm.Count -gt 0) {
        Write-Host ""
        Write-Host "=== TURBOLAMIK 8HP TCC LOCKUP SURGE & UNLOCK RESPONSE AUDIT (Steady Gears 4-8) ==="
        if ($tccUnDRpm.Count -gt 0) {
            Write-Host ("  UNLOCKED (TccP <= 5%, n={0}): Mean |dRPM| = {1:F2} RPM" -f $tccUnDRpm.Count, $tccUnMeanDRpm)
        }
        if ($tccLkDRpm.Count -gt 0) {
            $tccLkMeanSlip = Get-Mean $tccLkSlip.ToArray()
            $tccLkAvgP = Get-Mean $tccLkPress.ToArray()
            Write-Host ("  LOCKED   (TccP > 15%, n={0}): Mean |dRPM| = {1:F2} RPM | Mean |dSlip| = {2:F2} RPM | AvgSlip = {3:F1} (Med {4:F2}) RPM | AvgTccP = {5:F1}%" -f `
                $tccLkDRpm.Count, $tccLkMeanDRpm, $tccLkMeanDSlip, $tccLkMeanSlip, $tccLkMedSlip, $tccLkAvgP)
            if ($tccLkMeanDSlip -gt 15.0 -or (-not [double]::IsNaN($tccUnMeanDRpm) -and $tccUnMeanDRpm -gt 2.0 -and $tccLkMeanDRpm -gt ($tccUnMeanDRpm * 1.5))) {
                Write-Host "  [WARN] Locked TCC surge/hunt detected! On billet converters, zero Lockup Slip RPM, set Warmup Mult=100, raise low/mid Press. TQ. Lockup Corr., and calm Lockup I. (MAX -=0)."
            }
            foreach ($g in ($tccByGear.Keys | Sort-Object)) {
                $arr = $tccByGear[$g]
                $gSlip = Get-Mean (@($arr | ForEach-Object { $_.Slip }))
                $gDSlip = Get-Mean (@($arr | ForEach-Object { $_.DSlip }))
                $gDRpm = Get-Mean (@($arr | ForEach-Object { $_.DRpm }))
                $gTccP = Get-Mean (@($arr | ForEach-Object { $_.TccP }))
                Write-Host ("    Gear {0} locked (n={1,4}): AvgSlip={2,5:F1} RPM | |dSlip|={3,5:F1} RPM | |dRPM|={4,5:F1} RPM | AvgTccP={5,5:F1}%" -f $g, $arr.Count, $gSlip, $gDSlip, $gDRpm, $gTccP)
            }
        }
        if ($tccUnlockMs.Count -gt 0) {
            Write-Host ("  High-Pressure Unlocks (TccP >= 100 -> <= 5): {0} events | Max release latency = {1:F0} ms" -f $tccUnlockMs.Count, $tccUnlockMaxMs)
        }
    }
}

if (-not [double]::IsNaN($wotPeakFuelFlow) -or -not [double]::IsNaN($wotMinFp)) {
    Write-Host ""
    Write-Host "=== WOT FUEL PRESSURE STABILITY & ESTIMATED DYNO OUTPUT ==="
    if (-not [double]::IsNaN($wotMinFp)) {
        Write-Host ("  WOT Fuel Pressure    : {0:F1} - {1:F1} psi (Drop: {2:F1} psi)" -f $wotMinFp, $wotMaxFp, $wotFpDrop)
        if ($wotFpDrop -ge 4.0) {
            Write-Host "  [WARN] WOT FuelP drop >= 4.0 psi! Verify fuel tank level (pickup slosh on low tank) before modifying pumps/FPR."
        }
    }
    if (-not [double]::IsNaN($wotPeakFuelFlow)) {
        Write-Host ("  Peak WOT Fuel / Air  : {0:F1} lb/hr | {1} lb/min" -f $wotPeakFuelFlow, $(if([double]::IsNaN($wotPeakAirLbMin)){"N/A"}else{"$wotPeakAirLbMin"}))
        Write-Host ("  Est. Dyno Output     : ~{0:F0} Crank HP (0.48 BSFC) | ~{1:F0} RWHP (~14.5% 8HP loss)" -f $wotEstCrankHp, $wotEstRwhp)
    }
}

if ($null -ne $coldStartInfo) {
    Write-Host ""
    Write-Host "=== COLD START & AFTERSTART AUTOPSY (Start CLT = $($coldStartInfo.StartCltF) F) ==="
    Write-Host ("  Peak Cranking Inj PW : {0} ms" -f $(if ($null -eq $coldStartInfo.PeakCrankPwMs){"N/A"}else{$coldStartInfo.PeakCrankPwMs}))
    Write-Host ("  First-30s Min RPM    : {0} RPM | Min CL Comp: {1}%" -f $(if ($null -eq $coldStartInfo.PostStartMinRpm){"N/A"}else{$coldStartInfo.PostStartMinRpm}), $(if ($null -eq $coldStartInfo.PostStartMinCl){"N/A"}else{$coldStartInfo.PostStartMinCl}))
    Write-Host ("  Post-Decay CL (35-90s): {0}% (checks Coolant Temp Enrichment independently of Afterstart!)" -f $(if ($null -eq $coldStartInfo.PostDecayMeanCl){"N/A"}else{$coldStartInfo.PostDecayMeanCl}))
    if ($null -ne $coldStartInfo.StartIacPct -and $null -ne $coldStartInfo.PostHoldMaxIacPct) {
        Write-Host ("  Startup IAC Hold     : {0}% (0-2s) -> {1}% peak after hold release" -f $coldStartInfo.StartIacPct, $coldStartInfo.PostHoldMaxIacPct)
        if ($coldStartInfo.IacHoldCapFlag) {
            Write-Host "  [WARN] Cold-start RPM dip correlates with IAC Parked hold-cap release! Raise IAC Parked at cold CLT and shorten Startup IAC Hold Time (e.g., 3.0s -> 0.8s)."
        }
    }
}

if ($AuditEvents) {
    Write-Host ""
    Write-Host "=== -AuditEvents FORENSIC AUTOPSY (Stalls, Low-RPM Dips < 600 RPM, Fan-ON) ==="
    $dips = New-Object System.Collections.Generic.List[int]
    $lastDipTime = -10.0
    for ($i = 1; $i -lt $rows.Count; $i++) {
        if ($rows[$i].RPM -lt 600 -and $rows[$i - 1].RPM -ge 600 -and ($rows[$i].Time - $lastDipTime) -gt 3.0) {
            $dips.Add($i)
            $lastDipTime = $rows[$i].Time
        }
    }
    if ($dips.Count -eq 0) {
        Write-Host "  No RPM dips below 600 RPM detected."
    } else {
        foreach ($idx in ($dips | Select-Object -First 5)) {
            $t0 = $rows[$idx].Time
            Write-Host ("  --- Low-RPM Dip / Stall @ t={0:F2}s (RPM={1:F0}) ---" -f $t0, $rows[$idx].RPM)
            $step = [Math]::Max(1, [int](0.25 / $dtMed))
            $startI = [Math]::Max(0, $idx - [int](2.0 / $dtMed))
            $endI = [Math]::Min($rows.Count - 1, $idx + [int](1.0 / $dtMed))
            for ($k = $startI; $k -le $endI; $k += $step) {
                $rk = $rows[$k]
                Write-Host ("    t={0,6:F2}s | RPM={1,5:F0} | MAP={2,5} | TPS={3,4} | IAC={4,4} | Spk={5,5} | Batt={6,5} | Fan={7,3} | Gear={8,2}" -f `
                    $rk.Time, $rk.RPM, `
                    $(if ([double]::IsNaN($rk.MAP)){"--"}else{"$([Math]::Round($rk.MAP,1))"}), `
                    $(if ([double]::IsNaN($rk.TPS)){"--"}else{"$([Math]::Round($rk.TPS,1))"}), `
                    $(if ([double]::IsNaN($rk.IAC)){"--"}else{"$([Math]::Round($rk.IAC,1))"}), `
                    $(if ([double]::IsNaN($rk.Spark)){"--"}else{"$([Math]::Round($rk.Spark,1))"}), `
                    $(if ([double]::IsNaN($rk.Battery)){"--"}else{"$([Math]::Round($rk.Battery,2))"}), `
                    $(if ([double]::IsNaN($rk.Fan1)){"--"}else{"$([int]$rk.Fan1)"}), `
                    $(if ([double]::IsNaN($rk.TcuGear)){"--"}else{"$([int]$rk.TcuGear)"}))
            }
        }
    }
}

# Build summary object
$summaryObj = [pscustomobject]@{
    file            = $item.Name
    samples         = $rows.Count
    sampleHz        = $sampleHz
    durationS       = $durationS
    healthScore     = $score
    clMeanErrPct    = if ([double]::IsNaN($clMeanErr)) { $null } else { [Math]::Round($clMeanErr, 2) }
    clAbsMeanErrPct = if ([double]::IsNaN($clAbsMean)) { $null } else { [Math]::Round($clAbsMean, 2) }
    b1b2SplitPct    = if ([double]::IsNaN($b1b2MeanSplit)) { $null } else { [Math]::Round($b1b2MeanSplit, 2) }
    wotMeanErrPct   = if ([double]::IsNaN($wotMeanErr)) { $null } else { [Math]::Round($wotMeanErr, 2) }
    wotMeanLambda   = if ([double]::IsNaN($wotMeanLam)) { $null } else { [Math]::Round($wotMeanLam, 4) }
    wotMaxKrDeg     = [Math]::Round($wotMaxKr, 2)
    wotMaxSparkDeg  = if ([double]::IsNaN($wotMaxSpark)) { $null } else { [Math]::Round($wotMaxSpark, 1) }
    wotMaxIdcPct    = if ([double]::IsNaN($wotMaxIdc)) { $null } else { [Math]::Round($wotMaxIdc, 1) }
    wotMinFuelPress = if ([double]::IsNaN($wotMinFp)) { $null } else { [Math]::Round($wotMinFp, 1) }
    wotMaxFuelPress = if ([double]::IsNaN($wotMaxFp)) { $null } else { [Math]::Round($wotMaxFp, 1) }
    wotFuelPressDrop = if ([double]::IsNaN($wotFpDrop)) { $null } else { $wotFpDrop }
    wotPeakFuelFlow = if ([double]::IsNaN($wotPeakFuelFlow)) { $null } else { $wotPeakFuelFlow }
    wotPeakAirLbMin = if ([double]::IsNaN($wotPeakAirLbMin)) { $null } else { $wotPeakAirLbMin }
    wotEstCrankHp   = if ([double]::IsNaN($wotEstCrankHp)) { $null } else { $wotEstCrankHp }
    wotEstRwhp      = if ([double]::IsNaN($wotEstRwhp)) { $null } else { $wotEstRwhp }
    tcuCanActive    = $tcuCanActive
    tcuShiftCount   = $shiftEvents.Count
    tcuWotMaxSlip   = [Math]::Round($wotMaxSlip, 2)
    tccLockedAbsDRpm  = if ([double]::IsNaN($tccLkMeanDRpm)) { $null } else { [Math]::Round($tccLkMeanDRpm, 2) }
    tccLockedAbsDSlip = if ([double]::IsNaN($tccLkMeanDSlip)) { $null } else { [Math]::Round($tccLkMeanDSlip, 2) }
    tccLockedMedSlip  = if ([double]::IsNaN($tccLkMedSlip)) { $null } else { [Math]::Round($tccLkMedSlip, 2) }
    tccUnlockMaxMs    = if ([double]::IsNaN($tccUnlockMaxMs)) { $null } else { [Math]::Round($tccUnlockMaxMs, 0) }
    coldStart         = $coldStartInfo
    pillars         = $pillars
    bins            = $binList
    shifts          = $shiftEvents
}

if ($ComparePrev -and (Test-Path -LiteralPath $ComparePrev)) {
    $prev = Get-Content -LiteralPath $ComparePrev -Raw | ConvertFrom-Json
    Write-Host ""
    Write-Host "=== REVISION CONVERGENCE DIFF vs. $($prev.file) ==="
    Write-Host ("  Health Score   : {0} -> {1}" -f $prev.healthScore, $summaryObj.healthScore)
    Write-Host ("  CL |Mean Err|% : {0} -> {1}" -f $prev.clAbsMeanErrPct, $summaryObj.clAbsMeanErrPct)
    Write-Host ("  B1-B2 Split %  : {0} -> {1}" -f $prev.b1b2SplitPct, $summaryObj.b1b2SplitPct)
    Write-Host ("  WOT Err %      : {0} -> {1}" -f $prev.wotMeanErrPct, $summaryObj.wotMeanErrPct)
    Write-Host ("  WOT Peak KR    : {0} -> {1}" -f $prev.wotMaxKrDeg, $summaryObj.wotMaxKrDeg)
    Write-Host ("  8HP Max Slip % : {0} -> {1}" -f $prev.tcuWotMaxSlip, $summaryObj.tcuWotMaxSlip)
}

if ($JsonSummaryOut) {
    $jsonText = $summaryObj | ConvertTo-Json -Depth 6
    $dir = Split-Path -Parent $JsonSummaryOut
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($JsonSummaryOut, $jsonText, (New-Object System.Text.UTF8Encoding $false))
    Write-Host "`nSaved JSON summary -> $JsonSummaryOut"
}

if ($ExportCsv) {
    $dir = Split-Path -Parent $ExportCsv
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $normalizedExport | Export-Csv -Path $ExportCsv -NoTypeInformation -Encoding UTF8
    Write-Host "Exported normalized CSV -> $ExportCsv"
}
