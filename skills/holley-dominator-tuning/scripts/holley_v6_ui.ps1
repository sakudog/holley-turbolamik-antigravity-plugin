<#
.SYNOPSIS
  DPI-aware Windows Win32 UI Automation helper for Holley EFI V6 (Build 400+).
  Enforces copy-before-open baseline protection, visual verification crops,
  MFC ID_FILE_SAVE with Unmapped I/O modal guarding, and SHA256 byte-diff checks.

.EXAMPLE
  # 1. Copy baseline safely and open the versioned copy in Holley EFI V6
  .\holley_v6_ui.ps1 -Action launch-copy -BaseHefi "Base.hefi" -OutHefi "MyBuild_V01_Holley.hefi"

  # 2. Navigate to Fuel -> Target A/F Ratio and paste a 5x16 WOT block
  .\holley_v6_ui.ps1 -Action click-icf -Icf Fuel
  .\holley_v6_ui.ps1 -Action click-button -ButtonText "Target A/F Ratio"
  .\holley_v6_ui.ps1 -Action paste-grid -TsvPath "wot_afr.tsv" -GridMode grid17 -ScreenshotOut "after_afr.png"

  # 3. Safe MFC Save with Unmapped I/O modal check + SHA256 verification
  .\holley_v6_ui.ps1 -Action save -BaseHefi "Base.hefi" -OutHefi "MyBuild_V01_Holley.hefi"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("launch-copy", "inspect", "click-icf", "click-button", "paste-grid", "screenshot", "save", "check-dialogs")]
    [string]$Action,

    [string]$HolleyExe = "C:\Program Files (x86)\Holley\EFI V6\Holley.exe",
    [string]$BaseHefi = "",
    [string]$OutHefi = "",
    [switch]$ForceCopy,

    [ValidateSet("Fuel", "Sensors", "System", "Idle", "Spark", "IO", "DBW", "Advanced")]
    [string]$Icf = "Fuel",

    [string]$ButtonText = "",
    [string]$TsvPath = "",

    [ValidateSet("grid17", "row16")]
    [string]$GridMode = "grid17",
    [int]$StartRow = 0,
    [int]$StartCol = 0,

    [string]$ScreenshotOut = "",
    [int]$CropWidth = 1600,
    [int]$CropHeight = 1000
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class HolleyV6Win32 {
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, uint dwData, UIntPtr dwExtraInfo);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
  public delegate bool EnumWinProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWinProc lpEnumFunc, IntPtr lParam);
  public delegate bool EnumChildProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr hWndParent, EnumChildProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
  [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }

  public static void Click(int x, int y, int settleMs = 240) {
    SetCursorPos(x, y);
    System.Threading.Thread.Sleep(55);
    mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
    System.Threading.Thread.Sleep(30);
    mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
    System.Threading.Thread.Sleep(settleMs);
  }
  public static void DragSelect(int x1, int y1, int x2, int y2) {
    SetCursorPos(x1, y1);
    System.Threading.Thread.Sleep(55);
    mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
    System.Threading.Thread.Sleep(60);
    SetCursorPos(x2, y2);
    System.Threading.Thread.Sleep(60);
    mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
    System.Threading.Thread.Sleep(200);
  }
  public static bool ClickButtonByText(IntPtr parent, string exactText) {
    IntPtr found = IntPtr.Zero; RECT fr = new RECT();
    EnumChildWindows(parent, (c, l) => {
      if (!IsWindowVisible(c)) return true;
      var cls = new StringBuilder(64); GetClassName(c, cls, 64);
      if (cls.ToString() != "Button") return true;
      var txt = new StringBuilder(128); GetWindowText(c, txt, 128);
      if (txt.ToString() == exactText) { found = c; GetWindowRect(c, out fr); return false; }
      return true;
    }, IntPtr.Zero);
    if (found == IntPtr.Zero) return false;
    Click((fr.Left + fr.Right) / 2, (fr.Top + fr.Bottom) / 2);
    return true;
  }
  public static RECT GetGridRect(IntPtr parent, int targetId) {
    RECT fr = new RECT();
    EnumChildWindows(parent, (c, l) => {
      if (!IsWindowVisible(c)) return true;
      if (GetDlgCtrlID(c) == targetId) {
        var cls = new StringBuilder(64); GetClassName(c, cls, 64);
        if (cls.ToString() == "MFCGridCtrl") { GetWindowRect(c, out fr); return false; }
      }
      return true;
    }, IntPtr.Zero);
    return fr;
  }
  public static List<string> ListDialogs(uint pid) {
    var res = new List<string>();
    EnumWindows((w, l) => {
      uint p; GetWindowThreadProcessId(w, out p);
      if (p == pid && IsWindowVisible(w)) {
        var cls = new StringBuilder(64); GetClassName(w, cls, 64);
        var txt = new StringBuilder(256); GetWindowText(w, txt, 256);
        if (cls.ToString() == "#32770") {
          string body = "";
          EnumChildWindows(w, (c, l2) => {
            if (GetDlgCtrlID(c) == 65535) {
              var sb = new StringBuilder(256); GetWindowText(c, sb, 256);
              if (sb.Length > 0) body = sb.ToString();
            }
            return true;
          }, IntPtr.Zero);
          res.Add(string.Format("hWnd={0} Title='{1}' Body='{2}'", w, txt, body));
        }
      }
      return true;
    }, IntPtr.Zero);
    return res;
  }
  public static List<string> ListVisibleButtons(IntPtr parent) {
    var res = new List<string>();
    EnumChildWindows(parent, (c, l) => {
      if (!IsWindowVisible(c)) return true;
      var cls = new StringBuilder(64); GetClassName(c, cls, 64);
      if (cls.ToString() == "Button") {
        var txt = new StringBuilder(128); GetWindowText(c, txt, 128);
        if (txt.Length > 0) {
          RECT r; GetWindowRect(c, out r);
          res.Add(string.Format("id={0} '{1}' rect=({2},{3},{4},{5})", GetDlgCtrlID(c), txt, r.Left, r.Top, r.Right, r.Bottom));
        }
      }
      return true;
    }, IntPtr.Zero);
    return res;
  }
}
"@

[HolleyV6Win32]::SetProcessDPIAware() | Out-Null

function Get-HolleyProc {
    $p = Get-Process -Name "Holley" -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
    if (-not $p) { throw "Holley EFI V6 (Holley.exe) is not running. Launch it first with -Action launch-copy." }
    return $p
}

function Save-HolleyCrop {
    param([IntPtr]$Hwnd, [string]$OutPath, [int]$W, [int]$H)
    $rc = New-Object HolleyV6Win32+RECT
    [HolleyV6Win32]::GetWindowRect($Hwnd, [ref]$rc) | Out-Null
    $cw = [Math]::Max(1, [Math]::Min($W, $rc.Right - $rc.Left))
    $ch = [Math]::Max(1, [Math]::Min($H, $rc.Bottom - $rc.Top))
    $bmp = New-Object System.Drawing.Bitmap $cw, $ch
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($rc.Left, $rc.Top, 0, 0, $bmp.Size)
    $dir = Split-Path -Parent $OutPath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $bmp.Save($OutPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Write-Host "Saved verification screenshot -> $OutPath (${cw}x${ch})"
}

switch ($Action) {
    "launch-copy" {
        if (-not $BaseHefi -or -not $OutHefi) { throw "-BaseHefi and -OutHefi are required for launch-copy." }
        if (-not (Test-Path -LiteralPath $BaseHefi)) { throw "Baseline file not found: $BaseHefi" }
        if (-not (Test-Path -LiteralPath $HolleyExe)) { throw "Holley EFI V6 executable not found: $HolleyExe" }
        $baseFull = [System.IO.Path]::GetFullPath($BaseHefi)
        $outFull  = [System.IO.Path]::GetFullPath($OutHefi)
        if ($baseFull -ieq $outFull) { throw "SAFETY GUARD: -OutHefi cannot equal -BaseHefi! Never overwrite a baseline tune." }
        if ((Test-Path -LiteralPath $outFull) -and -not $ForceCopy) {
            throw "SAFETY GUARD: Output file already exists: $outFull (pass -ForceCopy only if intentionally recreating)."
        }
        Copy-Item -LiteralPath $baseFull -Destination $outFull -Force
        Write-Host "Copied baseline safely -> $outFull"
        Start-Process -FilePath $HolleyExe -ArgumentList "`"$outFull`""
        Write-Host "Launched Holley EFI V6 with versioned file: $([System.IO.Path]::GetFileName($outFull))"
    }

    "inspect" {
        $p = Get-HolleyProc
        $rc = New-Object HolleyV6Win32+RECT
        [HolleyV6Win32]::GetWindowRect($p.MainWindowHandle, [ref]$rc) | Out-Null
        Write-Host "Window : $($p.MainWindowTitle) (PID=$($p.Id))"
        Write-Host "Rect   : ($($rc.Left),$($rc.Top)) -> ($($rc.Right),$($rc.Bottom))"
        $dlgs = [HolleyV6Win32]::ListDialogs([uint32]$p.Id)
        if ($dlgs.Count -gt 0) {
            Write-Host "Active Dialogs:"
            foreach ($d in $dlgs) { Write-Host "  $d" }
        }
        Write-Host "Visible Buttons:"
        [HolleyV6Win32]::ListVisibleButtons($p.MainWindowHandle) | Select-Object -First 40 | ForEach-Object { Write-Host "  $_" }
    }

    "check-dialogs" {
        $p = Get-HolleyProc
        $dlgs = [HolleyV6Win32]::ListDialogs([uint32]$p.Id)
        if ($dlgs.Count -eq 0) { Write-Host "No modal dialogs open." }
        else { foreach ($d in $dlgs) { Write-Host $d } }
    }

    "click-icf" {
        $p = Get-HolleyProc
        [HolleyV6Win32]::SetForegroundWindow($p.MainWindowHandle) | Out-Null
        Start-Sleep -Milliseconds 150
        $rc = New-Object HolleyV6Win32+RECT
        [HolleyV6Win32]::GetWindowRect($p.MainWindowHandle, [ref]$rc) | Out-Null
        # Relative X offsets for Holley V6 top ICF toolbar icons (verified on Build 400)
        $offsets = @{
            Fuel     = 46
            Sensors  = 136
            System   = 226
            Idle     = 316
            Spark    = 406
            IO       = 496
            DBW      = 586
            Advanced = 688
        }
        $x = $rc.Left + $offsets[$Icf]
        $y = $rc.Top + 120
        [HolleyV6Win32]::Click($x, $y, 300)
        Write-Host "Clicked ICF '$Icf' at ($x, $y)"
        if ($ScreenshotOut) { Save-HolleyCrop -Hwnd $p.MainWindowHandle -OutPath $ScreenshotOut -W $CropWidth -H $CropHeight }
    }

    "click-button" {
        if (-not $ButtonText) { throw "-ButtonText is required." }
        $p = Get-HolleyProc
        [HolleyV6Win32]::SetForegroundWindow($p.MainWindowHandle) | Out-Null
        Start-Sleep -Milliseconds 120
        $ok = [HolleyV6Win32]::ClickButtonByText($p.MainWindowHandle, $ButtonText)
        if (-not $ok) { throw "Visible Holley button not found: '$ButtonText'" }
        Write-Host "Clicked button '$ButtonText'"
        if ($ScreenshotOut) { Save-HolleyCrop -Hwnd $p.MainWindowHandle -OutPath $ScreenshotOut -W $CropWidth -H $CropHeight }
    }

    "paste-grid" {
        if (-not $TsvPath -or -not (Test-Path -LiteralPath $TsvPath)) { throw "Valid -TsvPath is required." }
        $p = Get-HolleyProc
        [HolleyV6Win32]::SetForegroundWindow($p.MainWindowHandle) | Out-Null
        Start-Sleep -Milliseconds 150
        # Always send ESC first so an active single-cell edit box cannot swallow multi-cell paste!
        [System.Windows.Forms.SendKeys]::SendWait("{ESC}")
        Start-Sleep -Milliseconds 150

        $gRect = [HolleyV6Win32]::GetGridRect($p.MainWindowHandle, 900)
        if (($gRect.Right - $gRect.Left) -le 10) { throw "Could not locate visible MFCGridCtrl (id=900)." }
        $tsv = [System.IO.File]::ReadAllText($TsvPath)
        [System.Windows.Forms.Clipboard]::SetText($tsv)

        if ($GridMode -eq "row16") {
            $cy = [int](($gRect.Top + $gRect.Bottom) / 2)
            [HolleyV6Win32]::DragSelect($gRect.Left + 18, $cy, $gRect.Right - 18, $cy)
        } else {
            $colW = ($gRect.Right - $gRect.Left) / 17.0
            $rowH = ($gRect.Bottom - $gRect.Top) / 17.0
            $cx = [int]($gRect.Left + $colW * ($StartCol + 1.5))
            $cy = [int]($gRect.Top  + $rowH * ($StartRow + 0.5))
            [HolleyV6Win32]::Click($cx, $cy, 180)
        }
        [System.Windows.Forms.SendKeys]::SendWait("^v")
        Start-Sleep -Milliseconds 300
        Write-Host "Pasted TSV ($TsvPath) into MFCGridCtrl ($GridMode)"
        if ($ScreenshotOut) { Save-HolleyCrop -Hwnd $p.MainWindowHandle -OutPath $ScreenshotOut -W $CropWidth -H $CropHeight }
    }

    "screenshot" {
        if (-not $ScreenshotOut) { throw "-ScreenshotOut is required." }
        $p = Get-HolleyProc
        [HolleyV6Win32]::SetForegroundWindow($p.MainWindowHandle) | Out-Null
        Start-Sleep -Milliseconds 150
        Save-HolleyCrop -Hwnd $p.MainWindowHandle -OutPath $ScreenshotOut -W $CropWidth -H $CropHeight
    }

    "save" {
        if (-not $BaseHefi -or -not $OutHefi) { throw "-BaseHefi and -OutHefi are required for verified save." }
        $p = Get-HolleyProc
        $outName = [System.IO.Path]::GetFileName($OutHefi)
        if ($p.MainWindowTitle -notmatch [regex]::Escape($outName)) {
            throw "SAFETY STOP: Open window title '$($p.MainWindowTitle)' does not match expected '$outName'!"
        }
        $baseBefore = (Get-FileHash -LiteralPath $BaseHefi -Algorithm SHA256).Hash
        # Post standard MFC ID_FILE_SAVE (57603 = 0xE103)
        [HolleyV6Win32]::PostMessage($p.MainWindowHandle, 0x0111, [IntPtr]57603, [IntPtr]::Zero) | Out-Null
        Start-Sleep -Milliseconds 1200

        $dlgs = [HolleyV6Win32]::ListDialogs([uint32]$p.Id)
        if ($dlgs.Count -gt 0) {
            throw "SAVE BLOCKED BY HOLLEY VALIDATION MODAL (inspect before continuing): $($dlgs -join ' | ')"
        }
        $baseAfter = (Get-FileHash -LiteralPath $BaseHefi -Algorithm SHA256).Hash
        $outAfter  = (Get-FileHash -LiteralPath $OutHefi -Algorithm SHA256).Hash
        if ($baseBefore -ne $baseAfter) { throw "CRITICAL: Baseline hash changed unexpectedly!" }
        if ($outAfter -eq $baseAfter) { throw "WARNING: Output file hash still equals baseline (save did not modify file)." }

        $b1 = [System.IO.File]::ReadAllBytes($BaseHefi)
        $b2 = [System.IO.File]::ReadAllBytes($OutHefi)
        $diffs = 0
        for ($i = 0; $i -lt [Math]::Min($b1.Length, $b2.Length); $i++) { if ($b1[$i] -ne $b2[$i]) { $diffs++ } }
        Write-Host "SAVED & VERIFIED: $OutHefi"
        Write-Host "  Baseline SHA256 (untouched): $baseAfter"
        Write-Host "  New File SHA256            : $outAfter"
        Write-Host "  Size Base=$($b1.Length) New=$($b2.Length) | Byte Diffs=$diffs"
    }
}
