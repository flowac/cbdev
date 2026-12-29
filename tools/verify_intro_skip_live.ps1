<#
.SYNOPSIS
    Repeatable live cold-boot + CONTINUE -> gameplay GITL verification for CpDevkitIntroSkip.

.DESCRIPTION
    Must be invoked under cp_lock.ps1 run -LockProfile gitl_live_test.
    Temporarily stashes dev CET harnesses (Edgerunners2076Dev, Edgerunners2078Dev,
    Edgerunners2079Dev) by default (or when -DisableDevCet is specified; pass -KeepDevCet
    to leave them active) and restores them in finally (unless -NoRestoreDevCet is set).
    Runs a continuous user session with exact Steam args --launcher-skip -skipStartScreen -modded
    (NO -save, ZERO Space presses):
      1. Inspects latest save metadata in SavedGamesDir to report isModded status.
      2. Waits for Main Menu to render and settle, then captures introskip_main_menu.png.
      3. Focuses the window and triggers CONTINUE by hovering and clicking directly on the
         CONTINUE button (x=0.125, y=0.402 of client area; fallback VK_RETURN while hovered;
         ZERO Space presses).
      4. Requires an actual dark/loading screen transition (rejects false-green submenus such as
         Load Game or Settings), captures a 10-frame rapid burst (100ms apart:
         load_burst_01.png..load_burst_10.png), measures top-right spinner red-pixel stability
         and dropout count across all 10 frames, and confirms settlement directly into live 3D
         gameplay (ZERO Space presses, ZERO recap video, ZERO "Press Space to Continue"), then
         captures introskip_gameplay.png.
    Optional -TestWithoutSkipStartScreen also probes --launcher-skip alone first.
    Checks r6/logs/redscript_rCURRENT.log for 0 compilation errors and CrashReporter
    (%LOCALAPPDATA%\REDEngine\ReportQueue) for NEW_CRASHES=0.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$GameDir,
    [string]$SavedGamesDir = '',
    [string]$OutDir = '',
    [int]$ColdBootTimeoutSec = 150,
    [int]$MaxColdBootSec = 45,
    [int]$MainMenuSettleSec = 10,
    [int]$ContinueTimeoutSec = 150,
    [int]$GameplaySettleSec = 14,
    [switch]$DirectExe,
    [switch]$DisableDevCet,
    [switch]$KeepDevCet,
    [switch]$NoRestoreDevCet,
    [switch]$TestWithoutSkipStartScreen
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$CommonModule = Join-Path $PSScriptRoot 'CpGitlCommon.psm1'
if (-not [System.IO.File]::Exists($CommonModule)) {
    throw "Missing shared module: $CommonModule"
}
Import-Module $CommonModule -Force

if (-not ('CpIntroSkipMouseV1' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class CpIntroSkipMouseV1 {
    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT {
        public uint type;
        public INPUTUNION u;
    }

    [StructLayout(LayoutKind.Explicit)]
    public struct INPUTUNION {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [DllImport("user32.dll")]
    public static extern bool SetCursorPos(int X, int Y);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

    public static bool HoverAndClickScreenPoint(int sx, int sy, bool doClick) {
        SetCursorPos(sx, sy);
        System.Threading.Thread.Sleep(60);

        // Nudge mouse via SendInput so REDengine registers hover over the menu button
        INPUT[] nudge = new INPUT[1];
        nudge[0].type = 0;
        nudge[0].u.mi.dx = 1;
        nudge[0].u.mi.dy = 0;
        nudge[0].u.mi.dwFlags = 0x0001; // MOUSEEVENTF_MOVE
        SendInput(1, nudge, Marshal.SizeOf(typeof(INPUT)));
        System.Threading.Thread.Sleep(180);

        if (!doClick) {
            return true;
        }

        INPUT[] down = new INPUT[1];
        down[0].type = 0;
        down[0].u.mi.dwFlags = 0x0002; // MOUSEEVENTF_LEFTDOWN
        SendInput(1, down, Marshal.SizeOf(typeof(INPUT)));
        System.Threading.Thread.Sleep(60);

        INPUT[] up = new INPUT[1];
        up[0].type = 0;
        up[0].u.mi.dwFlags = 0x0004; // MOUSEEVENTF_LEFTUP
        uint sent = SendInput(1, up, Marshal.SizeOf(typeof(INPUT)));
        return (sent == 1u);
    }
}
'@
}

function Invoke-ContinueHoverClick {
    param(
        [IntPtr]$Hwnd,
        [double]$NormX,
        [double]$NormY,
        [bool]$DoClick
    )
    $wx = 0; $wy = 0; $ww = 0; $wh = 0
    if (-not [CpGitlNativeV1]::TryGetWindowBounds($Hwnd, [ref]$wx, [ref]$wy, [ref]$ww, [ref]$wh)) {
        return $false
    }
    $sx = $wx + [int][Math]::Round($ww * $NormX)
    $sy = $wy + [int][Math]::Round($wh * $NormY)
    return [CpIntroSkipMouseV1]::HoverAndClickScreenPoint($sx, $sy, $DoClick)
}

$GameFull = [System.IO.Path]::GetFullPath($GameDir).TrimEnd('\', '/')
$GameExe  = Join-Path $GameFull 'bin\x64\Cyberpunk2077.exe'
if (-not [System.IO.File]::Exists($GameExe)) {
    throw "Cyberpunk2077.exe not found: $GameExe"
}
$PrelauncherExe = Join-Path $GameFull 'REDprelauncher.exe'
if (-not $DirectExe -and -not [System.IO.File]::Exists($PrelauncherExe)) {
    throw "REDprelauncher.exe not found: $PrelauncherExe (pass -DirectExe to launch Cyberpunk2077.exe directly)."
}

$RedscriptLog = Join-Path $GameFull 'r6\logs\redscript_rCURRENT.log'
$CrashDir     = Join-Path $env:LOCALAPPDATA 'REDEngine\ReportQueue'
$BrokerPaths  = Resolve-CpBrokerPaths
$ManagedPath  = $BrokerPaths.ManagedGamePath
$LastExitPath = $BrokerPaths.LastManagedExitPath

if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path $env:TEMP ("cpdevkit_introskip_live_{0}" -f ([DateTime]::UtcNow.ToString('yyyyMMdd_HHmmss')))
}
$OutDir = [System.IO.Path]::GetFullPath($OutDir)
if (-not [System.IO.Directory]::Exists($OutDir)) {
    [System.IO.Directory]::CreateDirectory($OutDir) | Out-Null
}

function Get-CrashReportCount {
    if (-not [System.IO.Directory]::Exists($CrashDir)) { return 0 }
    return @(Get-ChildItem -LiteralPath $CrashDir -ErrorAction SilentlyContinue).Count
}

function Get-CenterGridSignature {
    param([string]$PngPath)
    if (-not [System.IO.File]::Exists($PngPath)) { return $null }
    $bmp = $null
    try {
        $bmp = New-Object System.Drawing.Bitmap($PngPath)
        if ($bmp.Width -lt 100 -or $bmp.Height -lt 100) { return $null }
        $samples = New-Object System.Collections.ArrayList
        $litSamples = 0
        $sumLuma = 0.0
        for ($gy = 0; $gy -lt 8; $gy++) {
            $y = [int]($bmp.Height * (0.15 + (0.60 * ($gy + 0.5) / 8.0)))
            if ($y -ge $bmp.Height) { $y = $bmp.Height - 1 }
            for ($gx = 0; $gx -lt 8; $gx++) {
                $x = [int]($bmp.Width * (0.15 + (0.70 * ($gx + 0.5) / 8.0)))
                if ($x -ge $bmp.Width) { $x = $bmp.Width - 1 }
                $c = $bmp.GetPixel($x, $y)
                $luma = (0.299 * $c.R) + (0.587 * $c.G) + (0.114 * $c.B)
                $sumLuma += $luma
                if ($c.R -ge 16 -or $c.G -ge 16 -or $c.B -ge 16) {
                    $litSamples++
                }
                [void]$samples.Add(@([int]$c.R, [int]$c.G, [int]$c.B))
            }
        }
        $meanLuma = $sumLuma / 64.0
        return [ordered]@{
            Rendered   = (($litSamples -ge 12) -and ($meanLuma -ge 10.0))
            LitSamples = $litSamples
            MeanLuma   = $meanLuma
            Samples    = $samples
        }
    } finally {
        if ($null -ne $bmp) { $bmp.Dispose() }
    }
}

function Measure-GridDifference {
    param(
        [object]$SigA,
        [object]$SigB
    )
    if ($null -eq $SigA -or $null -eq $SigB) { return 0.0 }
    $sumDiff = 0.0
    for ($i = 0; $i -lt 64; $i++) {
        $a = $SigA.Samples[$i]
        $b = $SigB.Samples[$i]
        $d = ([Math]::Abs($a[0] - $b[0]) + [Math]::Abs($a[1] - $b[1]) + [Math]::Abs($a[2] - $b[2])) / 3.0
        $sumDiff += $d
    }
    return ($sumDiff / 64.0)
}

function Measure-TopRightSpinnerMetrics {
    param([string]$PngPath)
    if (-not [System.IO.File]::Exists($PngPath)) { return $null }
    $bmp = $null
    try {
        $bmp = New-Object System.Drawing.Bitmap($PngPath)
        $w = $bmp.Width
        $h = $bmp.Height
        if ($w -lt 100 -or $h -lt 100) { return $null }
        $x0 = [int]($w * 0.85)
        $x1 = [int]($w * 0.99)
        $y0 = [int]($h * 0.01)
        $y1 = [int]($h * 0.16)
        $redPx = 0
        $sumR = 0.0
        for ($y = $y0; $y -lt $y1; $y += 2) {
            for ($x = $x0; $x -lt $x1; $x += 2) {
                $c = $bmp.GetPixel($x, $y)
                if ($c.R -ge 120 -and ($c.R - $c.G) -ge 40 -and ($c.R - $c.B) -ge 40) {
                    $redPx++
                    $sumR += [double]$c.R
                }
            }
        }
        $avgR = if ($redPx -gt 0) { $sumR / [double]$redPx } else { 0.0 }
        return [ordered]@{
            RedPx = $redPx
            AvgR  = [Math]::Round($avgR, 1)
        }
    } finally {
        if ($null -ne $bmp) { $bmp.Dispose() }
    }
}

function Get-LatestSaveMetadataSummary {
    param([string]$SavesDir)
    $result = [ordered]@{
        SaveName = 'unknown'
        IsModded = 'unknown'
    }
    if ([string]::IsNullOrWhiteSpace($SavesDir) -or -not [System.IO.Directory]::Exists($SavesDir)) {
        return $result
    }
    $dirs = @(Get-ChildItem -LiteralPath $SavesDir -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)
    foreach ($d in $dirs) {
        $metaPath = Join-Path $d.FullName 'metadata.9.json'
        if ([System.IO.File]::Exists($metaPath)) {
            $result.SaveName = $d.Name
            try {
                $raw = Get-Content -LiteralPath $metaPath -Raw -Encoding UTF8 -ErrorAction Stop
                $json = ConvertFrom-Json -InputObject $raw
                if ($null -ne $json -and $null -ne $json.Data -and $null -ne $json.Data.metadata) {
                    $result.IsModded = [string]$json.Data.metadata.isModded
                }
            } catch {
                $result.IsModded = 'parse_error'
            }
            break
        }
    }
    return $result
}

function Invoke-ContinuousSession {
    param(
        [string]$SessionName,
        [string[]]$ArgList,
        [string]$MenuPngPath,
        [string]$GameplayPngPath,
        [bool]$AllowBlockedInputFallback
    )

    $runId = ("introskip_{0}_{1}" -f $SessionName, ([DateTime]::UtcNow.ToString('yyyyMMdd_HHmmss')))
    $crashBefore = Get-CrashReportCount
    $logWriteBefore = if ([System.IO.File]::Exists($RedscriptLog)) {
        [System.IO.File]::GetLastWriteTimeUtc($RedscriptLog).Ticks
    } else { [int64]0 }

    $existing = @(Get-Process -Name 'Cyberpunk2077' -ErrorAction SilentlyContinue)
    if ($existing.Count -gt 0) {
        throw "Refusing session '$SessionName': Cyberpunk2077 is already running (PID $($existing[0].Id))."
    }

    $launchFileTimeMin = [DateTime]::UtcNow.AddSeconds(-2).ToFileTimeUtc()
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $proc = $null
    if ($DirectExe) {
        Write-Host ("[{0}] Launching direct: {1} {2}" -f $SessionName, $GameExe, ($ArgList -join ' '))
        $proc = Start-Process -FilePath $GameExe -ArgumentList $ArgList -WorkingDirectory (Split-Path -Parent $GameExe) -PassThru
    } else {
        Write-Host ("[{0}] Launching via REDprelauncher: {1} {2}" -f $SessionName, $PrelauncherExe, ($ArgList -join ' '))
        $null = Start-Process -FilePath $PrelauncherExe -ArgumentList $ArgList -WorkingDirectory $GameFull -PassThru
        $spawnDeadline = [DateTime]::UtcNow.AddSeconds(45)
        while ([DateTime]::UtcNow -lt $spawnDeadline -and $null -eq $proc) {
            $cands = @(Get-Process -Name 'Cyberpunk2077' -ErrorAction SilentlyContinue)
            foreach ($cand in $cands) {
                $ct = [CpGitlNativeV1]::TryGetProcessCreationTicks([int]$cand.Id)
                if ($ct -le 0) {
                    try { $ct = [int64]$cand.StartTime.ToUniversalTime().ToFileTimeUtc() } catch {}
                }
                if ($ct -ge $launchFileTimeMin) {
                    $proc = $cand
                    break
                }
            }
            if ($null -eq $proc) { Start-Sleep -Milliseconds 250 }
        }
        if ($null -eq $proc) {
            throw "Session '$SessionName': REDprelauncher.exe did not spawn Cyberpunk2077.exe within 45s."
        }
        Write-Host ("[{0}] Bound to Cyberpunk2077.exe child PID={1} at {2:F1}s" -f $SessionName, $proc.Id, $sw.Elapsed.TotalSeconds)
    }
    $gamePid = [int]$proc.Id
    $startTicks = [int64]0

    $coldBootSec = -1.0
    $continueLoadSec = -1.0
    $menuInputBlocked = $false
    $sawLoadingScreen = $false
    $bootFramesCaptured = 0
    $loadBurstCaptured = 0
    $burstSpinnerMetrics = New-Object System.Collections.ArrayList
    $spinnerMinPx = 0
    $spinnerMaxPx = 0
    $spinnerMeanPx = 0.0
    $spinnerStdDev = 0.0
    $spinnerCvPct = 0.0
    $spinnerDropouts = 0

    try {
        for ($i = 0; $i -lt 30 -and $startTicks -le 0; $i++) {
            $startTicks = [CpGitlNativeV1]::TryGetProcessCreationTicks($gamePid)
            if ($startTicks -le 0) {
                try { $startTicks = [int64]$proc.StartTime.ToUniversalTime().ToFileTimeUtc() } catch {}
            }
            if ($startTicks -le 0) { Start-Sleep -Milliseconds 100 }
        }
        if ($startTicks -le 0) {
            throw "Failed to read creation ticks for PID $gamePid."
        }
        Write-CpManagedGameRecord -RecordPath $ManagedPath -GamePid $gamePid -StartFileTimeTicks $startTicks -ExePath $GameExe -RunId $runId

        $probePng = Join-Path $OutDir ("{0}_probe.png" -f $SessionName)
        $menuCaptured = $false
        $menuSig = $null
        $lastBootSnapSec = -10.0

        # Step A: Wait for Main Menu (ZERO Space presses) + capture periodic boot_*.png every ~4s
        while ($sw.Elapsed.TotalSeconds -lt $ColdBootTimeoutSec) {
            $proc.Refresh()
            if ($proc.HasExited) {
                throw ("Session '{0}': Cyberpunk2077 exited prematurely (code={1}) at {2:F1}s." -f $SessionName, $proc.ExitCode, $sw.Elapsed.TotalSeconds)
            }
            $hwnd = $proc.MainWindowHandle
            if ($hwnd -ne [IntPtr]::Zero -and [CpGitlNativeV1]::IsWindowResponsive($hwnd)) {
                if ($coldBootSec -lt 0) {
                    $okProbe = Capture-CpGameWindowPng -Hwnd $hwnd -OutPath $probePng -MaxAttempts 2 -SleepMs 150
                    if ($okProbe) {
                        $sig = Get-CenterGridSignature -PngPath $probePng
                        if (($sw.Elapsed.TotalSeconds - $lastBootSnapSec) -ge 4.0) {
                            $bootFramesCaptured++
                            $bootPng = Join-Path $OutDir ("boot_{0:D2}.png" -f $bootFramesCaptured)
                            try { [System.IO.File]::Copy($probePng, $bootPng, $true) } catch {}
                            $lastBootSnapSec = $sw.Elapsed.TotalSeconds
                        }
                        if ($null -ne $sig -and $sig.Rendered) {
                            $coldBootSec = $sw.Elapsed.TotalSeconds
                            Write-Host ("[{0}] Main Menu first rendered at {1:F1}s (boot_frames={2}); settling {3}s (ZERO Space presses)..." -f $SessionName, $coldBootSec, $bootFramesCaptured, $MainMenuSettleSec)
                        }
                    }
                } elseif (($sw.Elapsed.TotalSeconds - $coldBootSec) -ge $MainMenuSettleSec) {
                    for ($capTry = 1; $capTry -le 8; $capTry++) {
                        $proc.Refresh()
                        if ($proc.HasExited) { break }
                        $capHwnd = $proc.MainWindowHandle
                        if ($capHwnd -ne [IntPtr]::Zero) {
                            $null = Invoke-CpForceForegroundWindow -Hwnd $capHwnd
                            Start-Sleep -Milliseconds 300
                            $okCap = Capture-CpGameWindowPng -Hwnd $capHwnd -OutPath $MenuPngPath -MaxAttempts 4 -SleepMs 250
                            if ($okCap) {
                                $sig = Get-CenterGridSignature -PngPath $MenuPngPath
                                if ($null -ne $sig -and $sig.Rendered) {
                                    $menuSig = $sig
                                    $menuCaptured = $true
                                    break
                                }
                            }
                        }
                        Start-Sleep -Milliseconds 1000
                    }
                    if ($menuCaptured) { break }
                    $coldBootSec = -1.0
                }
            }
            Start-Sleep -Milliseconds 1000
        }

        if (-not $menuCaptured) {
            throw ("Session '{0}': Timed out after {1}s waiting for Main Menu (boot_frames={2})." -f $SessionName, $ColdBootTimeoutSec, $bootFramesCaptured)
        }
        Write-Host ("[{0}] Captured Main Menu: {1} (cold_boot={2:F1}s, boot_frames={3})" -f $SessionName, $MenuPngPath, $coldBootSec, $bootFramesCaptured)
        if ($MaxColdBootSec -gt 0 -and $coldBootSec -gt $MaxColdBootSec) {
            throw ("Session '{0}': Cold-boot SLA violated (cold_boot_s={1:F1}s > MaxColdBootSec={2}s; inspect boot_*.png in {3})." -f $SessionName, $coldBootSec, $MaxColdBootSec, $OutDir)
        }

        # Step B: Trigger CONTINUE via direct mouse hover+click (ZERO Space presses)
        # Main Menu spawns with cursor centered and no item highlighted, so hover+click
        # directly on CONTINUE (x=0.125, y=0.402 of client area); retry also sends VK_RETURN
        # while hovered.
        $continueStartSec = $sw.Elapsed.TotalSeconds
        $leftMenu = $false
        $sawLoadingDuringTrigger = $false
        for ($keyTry = 1; $keyTry -le 3 -and -not $leftMenu; $keyTry++) {
            $proc.Refresh()
            if ($proc.HasExited) {
                throw "Session '$SessionName': Process exited while sending CONTINUE."
            }
            $hwnd = $proc.MainWindowHandle
            if ($hwnd -ne [IntPtr]::Zero) {
                $null = Invoke-CpForceForegroundWindow -Hwnd $hwnd
                Start-Sleep -Milliseconds 250
                if ($keyTry -le 2) {
                    Write-Host ("[{0}] Hovering and clicking CONTINUE at (0.125, 0.402) (attempt {1}/3, ZERO Space presses)..." -f $SessionName, $keyTry)
                    $null = Invoke-ContinueHoverClick -Hwnd $hwnd -NormX 0.125 -NormY 0.402 -DoClick $true
                } else {
                    Write-Host ("[{0}] Hovering CONTINUE at (0.125, 0.402) + VK_RETURN (attempt 3/3, ZERO Space presses)..." -f $SessionName)
                    $null = Invoke-ContinueHoverClick -Hwnd $hwnd -NormX 0.125 -NormY 0.402 -DoClick $false
                    Start-Sleep -Milliseconds 150
                    $null = Send-CpKeyPulse -Hwnd $hwnd -Vk 0x0D -Scan 0x1C -IsExtended $false -TryActivate $true
                }
            }

            # Watch up to 4s for Main Menu to transition into dark/loading frame or large visual change
            for ($w = 0; $w -lt 16; $w++) {
                Start-Sleep -Milliseconds 250
                $proc.Refresh()
                if ($proc.HasExited) { break }
                $wHwnd = $proc.MainWindowHandle
                if ($wHwnd -ne [IntPtr]::Zero) {
                    $okP = Capture-CpGameWindowPng -Hwnd $wHwnd -OutPath $probePng -MaxAttempts 1 -SleepMs 80
                    if (-not $okP) {
                        $leftMenu = $true
                        $sawLoadingDuringTrigger = $true
                        break
                    }
                    $curSig = Get-CenterGridSignature -PngPath $probePng
                    if ($null -eq $curSig -or -not $curSig.Rendered -or $curSig.MeanLuma -lt 12.0 -or $curSig.LitSamples -lt 32) {
                        $leftMenu = $true
                        $sawLoadingDuringTrigger = $true
                        break
                    }
                    $diff = Measure-GridDifference -SigA $menuSig -SigB $curSig
                    if ($diff -ge 22.0) {
                        $leftMenu = $true
                        break
                    }
                }
            }
        }

        if (-not $leftMenu) {
            if ($AllowBlockedInputFallback) {
                $menuInputBlocked = $true
                Write-Host ("[{0}] OBSERVATION: Main Menu did not leave after keyboard CONTINUE (C++ engagement gate blocks Main Menu input without -skipStartScreen)." -f $SessionName)
            } else {
                throw "Session '$SessionName': Main Menu did not transition after keyboard CONTINUE."
            }
        } else {
            Write-Host ("[{0}] CONTINUE triggered (left Main Menu at +{1:F1}s); capturing 10-frame (100ms) loading burst immediately + verifying live gameplay (ZERO Space presses)..." -f $SessionName, ($sw.Elapsed.TotalSeconds - $continueStartSec))
            $firstGameplaySec = -1.0
            $gameplayCaptured = $false
            $sawLoadingScreen = $sawLoadingDuringTrigger
            $loadingProbeCount = if ($sawLoadingDuringTrigger) { 1 } else { 0 }
            $loadDeadlineSec = $continueStartSec + $ContinueTimeoutSec
            $loadingDetectDeadlineSec = $continueStartSec + 14.0

            # Capture the 10-frame rapid burst (100ms apart) immediately upon leaving Main Menu
            # so fast FastTravel loading screens (luma ~120, red spinner ~850px) are never missed.
            $burstHwnd = $proc.MainWindowHandle
            if ($burstHwnd -ne [IntPtr]::Zero) {
                $burstCount = 10
                for ($b = 1; $b -le $burstCount; $b++) {
                    $proc.Refresh()
                    if ($proc.HasExited) {
                        throw ("Session '{0}': Cyberpunk2077 exited during loading burst (code={1})." -f $SessionName, $proc.ExitCode)
                    }
                    $burstPath = Join-Path $OutDir ("load_burst_{0:D2}.png" -f $b)
                    $okBurst = Capture-CpGameWindowPng -Hwnd $burstHwnd -OutPath $burstPath -MaxAttempts 1 -SleepMs 40
                    if ($okBurst) {
                        $loadBurstCaptured++
                        $m = Measure-TopRightSpinnerMetrics -PngPath $burstPath
                        $bSig = Get-CenterGridSignature -PngPath $burstPath
                        $bLuma = if ($null -ne $bSig) { [Math]::Round($bSig.MeanLuma, 1) } else { -1.0 }
                        $bLit = if ($null -ne $bSig) { [int]$bSig.LitSamples } else { 0 }
                        $bDiff = if ($null -ne $bSig) { Measure-GridDifference -SigA $menuSig -SigB $bSig } else { 100.0 }
                        $bRedPx = if ($null -ne $m) { [int]$m.RedPx } else { 0 }
                        $bAvgR = if ($null -ne $m) { [double]$m.AvgR } else { 0.0 }
                        $bIsLoading = ($bLuma -lt 12.0) -or ($bLit -lt 32) -or (($bRedPx -ge 100) -and ($bDiff -ge 18.0))
                        if ($bIsLoading) {
                            $sawLoadingScreen = $true
                            $loadingProbeCount++
                        }
                        [void]$burstSpinnerMetrics.Add([ordered]@{
                            Frame   = $b
                            Path    = $burstPath
                            RedPx   = $bRedPx
                            AvgR    = $bAvgR
                            Luma    = $bLuma
                            Loading = $bIsLoading
                        })
                    }
                    if ($b -lt $burstCount) {
                        Start-Sleep -Milliseconds 100
                    }
                }

                # Evaluate spinner stability across active spinner loading frames (and detect any
                # mid-sequence dropout where RedPx drops < 20 between/during loading frames).
                $activeFrames = @($burstSpinnerMetrics | Where-Object { $_.Loading -and $_.RedPx -ge 20 })
                $evalFrames = if ($activeFrames.Count -gt 0) { $activeFrames } else { @($burstSpinnerMetrics) }
                if ($evalFrames.Count -gt 0) {
                    $pxList = @($evalFrames | ForEach-Object { [int]$_.RedPx })
                    $spinnerMinPx = ($pxList | Measure-Object -Minimum).Minimum
                    $spinnerMaxPx = ($pxList | Measure-Object -Maximum).Maximum
                    $sumPx = 0.0
                    foreach ($v in $pxList) { $sumPx += [double]$v }
                    $spinnerMeanPx = $sumPx / [double]$pxList.Count
                    $sumSq = 0.0
                    foreach ($v in $pxList) {
                        $diffPx = [double]$v - $spinnerMeanPx
                        $sumSq += ($diffPx * $diffPx)
                    }
                    $spinnerStdDev = [Math]::Sqrt($sumSq / [double]$pxList.Count)
                    $spinnerCvPct = if ($spinnerMeanPx -gt 0.0) { ($spinnerStdDev / $spinnerMeanPx) * 100.0 } else { 100.0 }
                    $dropoutThresh = [Math]::Max(20, [int][Math]::Floor($spinnerMeanPx * 0.35))

                    # Count any dropout frame between the first and last spinner-active frame
                    $firstActiveIdx = -1
                    $lastActiveIdx = -1
                    for ($idx = 0; $idx -lt $burstSpinnerMetrics.Count; $idx++) {
                        if ($burstSpinnerMetrics[$idx].RedPx -ge $dropoutThresh) {
                            if ($firstActiveIdx -lt 0) { $firstActiveIdx = $idx }
                            $lastActiveIdx = $idx
                        }
                    }
                    $spinnerDropouts = 0
                    if ($firstActiveIdx -ge 0 -and $lastActiveIdx -gt $firstActiveIdx) {
                        for ($idx = $firstActiveIdx; $idx -le $lastActiveIdx; $idx++) {
                            if ($burstSpinnerMetrics[$idx].RedPx -lt $dropoutThresh) {
                                $spinnerDropouts++
                            }
                        }
                    }
                }

                $frameSummary = ($burstSpinnerMetrics | ForEach-Object { ("f{0:D2}:{1}px(R={2:F0},L={3:F1})" -f $_.Frame, $_.RedPx, $_.AvgR, $_.Luma) }) -join ' '
                Write-Host ("[{0}] Captured {1}/10 loading burst frames in {2}" -f $SessionName, $loadBurstCaptured, $OutDir)
                Write-Host ("[{0}] Spinner 10-frame metrics: active={1}/10 min={2} max={3} mean={4:F1} stddev={5:F2} cv={6:F2}% dropouts={7} | {8}" -f $SessionName, $activeFrames.Count, $spinnerMinPx, $spinnerMaxPx, $spinnerMeanPx, $spinnerStdDev, $spinnerCvPct, $spinnerDropouts, $frameSummary)
            }

            while ($sw.Elapsed.TotalSeconds -lt $loadDeadlineSec) {
                $proc.Refresh()
                if ($proc.HasExited) {
                    throw ("Session '{0}': Cyberpunk2077 exited during save load (code={1})." -f $SessionName, $proc.ExitCode)
                }
                $hwnd = $proc.MainWindowHandle
                if ($hwnd -ne [IntPtr]::Zero -and [CpGitlNativeV1]::IsWindowResponsive($hwnd)) {
                    $okP = Capture-CpGameWindowPng -Hwnd $hwnd -OutPath $probePng -MaxAttempts 1 -SleepMs 100
                    $isLoadingFrame = $false
                    $curSig = $null
                    $curSpinner = $null
                    if (-not $okP) {
                        $isLoadingFrame = $true
                    } else {
                        $curSig = Get-CenterGridSignature -PngPath $probePng
                        $curSpinner = Measure-TopRightSpinnerMetrics -PngPath $probePng
                        $activeSpinnerThresh = if ($spinnerMeanPx -gt 200.0) {
                            [int][Math]::Max(450, [Math]::Floor($spinnerMeanPx * 0.55))
                        } else {
                            450
                        }
                        if ($null -eq $curSig -or -not $curSig.Rendered -or $curSig.MeanLuma -lt 12.0 -or $curSig.LitSamples -lt 32) {
                            $isLoadingFrame = $true
                        } elseif ($null -ne $curSpinner -and $curSpinner.RedPx -ge $activeSpinnerThresh) {
                            $isLoadingFrame = $true
                        }
                    }

                    if ($isLoadingFrame) {
                        $sawLoadingScreen = $true
                        $loadingProbeCount++
                        $firstGameplaySec = -1.0
                    } else {
                        # Bright/rendered frame with top-right loading spinner gone
                        $diffFromMenu = Measure-GridDifference -SigA $menuSig -SigB $curSig
                        if (-not $sawLoadingScreen) {
                            if ($diffFromMenu -ge 25.0 -and ($null -eq $curSpinner -or $curSpinner.RedPx -lt 100)) {
                                # Ultra-fast load transitioned directly into live gameplay
                                $sawLoadingScreen = $true
                            } elseif ($sw.Elapsed.TotalSeconds -ge $loadingDetectDeadlineSec) {
                                $failPng = Join-Path $OutDir ("{0}_false_green_submenu.png" -f $SessionName)
                                $null = Capture-CpGameWindowPng -Hwnd $hwnd -OutPath $failPng -MaxAttempts 2 -SleepMs 100
                                throw ("Session '{0}': Never observed a loading screen or gameplay transition within 14s after CONTINUE (saved diagnostic frame: {1})." -f $SessionName, $failPng)
                            }
                        }
                        if ($sawLoadingScreen -and $diffFromMenu -ge 18.0) {
                            if ($firstGameplaySec -lt 0) {
                                $firstGameplaySec = $sw.Elapsed.TotalSeconds
                                $continueLoadSec = $firstGameplaySec - $continueStartSec
                                Write-Host ("[{0}] Post-load live gameplay frame appeared at +{1:F1}s after CONTINUE (luma={2:F1}, loading_probes={3}); settling {4}s..." -f $SessionName, $continueLoadSec, $curSig.MeanLuma, $loadingProbeCount, $GameplaySettleSec)
                            } elseif (($sw.Elapsed.TotalSeconds - $firstGameplaySec) -ge $GameplaySettleSec) {
                                for ($capTry = 1; $capTry -le 8; $capTry++) {
                                    $proc.Refresh()
                                    if ($proc.HasExited) { break }
                                    $capHwnd = $proc.MainWindowHandle
                                    if ($capHwnd -ne [IntPtr]::Zero) {
                                        $null = Invoke-CpForceForegroundWindow -Hwnd $capHwnd
                                        Start-Sleep -Milliseconds 300
                                        $okCap = Capture-CpGameWindowPng -Hwnd $capHwnd -OutPath $GameplayPngPath -MaxAttempts 4 -SleepMs 250
                                        if ($okCap) {
                                            $gSig = Get-CenterGridSignature -PngPath $GameplayPngPath
                                            if ($null -ne $gSig -and $gSig.Rendered) {
                                                $gDiff = Measure-GridDifference -SigA $menuSig -SigB $gSig
                                                if ($gDiff -ge 18.0) {
                                                    $gameplayCaptured = $true
                                                    break
                                                }
                                            }
                                        }
                                    }
                                    Start-Sleep -Milliseconds 1000
                                }
                                if ($gameplayCaptured) { break }
                                $firstGameplaySec = -1.0
                            }
                        }
                    }
                }
                if (-not $sawLoadingScreen) {
                    Start-Sleep -Milliseconds 250
                } else {
                    Start-Sleep -Milliseconds 500
                }
            }

            if (-not $gameplayCaptured) {
                throw ("Session '{0}': Timed out after {1}s waiting for post-load live gameplay after CONTINUE (saw_loading={2})." -f $SessionName, $ContinueTimeoutSec, $sawLoadingScreen)
            }
            if ($loadBurstCaptured -lt 10) {
                throw ("Session '{0}': Expected 10/10 loading burst frames, captured {1}/10." -f $SessionName, $loadBurstCaptured)
            }
            if ($spinnerMaxPx -lt 20) {
                throw ("Session '{0}': Top-right loading spinner was not detected in 10-frame burst (maxRedPx={1})." -f $SessionName, $spinnerMaxPx)
            }
            if ($spinnerDropouts -gt 0) {
                throw ("Session '{0}': Detected {1} top-right spinner dropout/flicker frame(s) across 10-frame burst (min={2}, max={3}, mean={4:F1}, cv={5:F2}%)." -f $SessionName, $spinnerDropouts, $spinnerMinPx, $spinnerMaxPx, $spinnerMeanPx, $spinnerCvPct)
            }
            if ($spinnerCvPct -gt 35.0) {
                throw ("Session '{0}': Top-right spinner red-pixel variance too high across 10-frame burst (cv={1:F2}%, min={2}, max={3}, mean={4:F1})." -f $SessionName, $spinnerCvPct, $spinnerMinPx, $spinnerMaxPx, $spinnerMeanPx)
            }
            Write-Host ("[{0}] Captured live gameplay: {1} (continue_load={2:F1}s, load_burst={3}/10, spinner_min={4}, spinner_max={5}, spinner_cv={6:F2}%, dropouts={7})" -f $SessionName, $GameplayPngPath, $continueLoadSec, $loadBurstCaptured, $spinnerMinPx, $spinnerMaxPx, $spinnerCvPct, $spinnerDropouts)
        }

        if ([System.IO.File]::Exists($probePng)) {
            Remove-CpFileWithRetry -Path $probePng
        }
    } finally {
        if ($gamePid -gt 0 -and $startTicks -gt 0) {
            Stop-CpManagedCyberpunkProcess -ExpectedPid $gamePid -ExpectedFileTimeTicks $startTicks -RecordPath $ManagedPath -Reason ("verify_intro_skip_live " + $SessionName)
            Write-CpLastManagedExit -RecordPath $LastExitPath -GamePid $gamePid -StartFileTimeTicks $startTicks -RunId $runId
        }
    }

    $crashAfter = Get-CrashReportCount
    $newCrashes = [Math]::Max(0, $crashAfter - $crashBefore)

    $redscriptErrors = 0
    if ([System.IO.File]::Exists($RedscriptLog)) {
        $logWriteAfter = [System.IO.File]::GetLastWriteTimeUtc($RedscriptLog).Ticks
        if ($logWriteAfter -ge $logWriteBefore) {
            $logLines = @(Get-Content -LiteralPath $RedscriptLog -Encoding UTF8 -ErrorAction SilentlyContinue)
            foreach ($ln in $logLines) {
                if ($ln -match '\[ERROR\]|Compilation failed') {
                    $redscriptErrors++
                }
            }
        }
    }

    if ($newCrashes -gt 0) {
        throw "Session '$SessionName': Detected NEW_CRASHES=$newCrashes in $CrashDir."
    }
    if ($redscriptErrors -gt 0) {
        throw "Session '$SessionName': Detected $redscriptErrors error line(s) in $RedscriptLog."
    }

    return [ordered]@{
        SessionName        = $SessionName
        ColdBootS          = [Math]::Round($coldBootSec, 1)
        BootFramesCaptured = $bootFramesCaptured
        ContinueLoadS      = [Math]::Round($continueLoadSec, 1)
        MenuInputBlocked  = $menuInputBlocked
        SawLoadingScreen  = $sawLoadingScreen
        LoadBurstCaptured = $loadBurstCaptured
        SpinnerMinPx      = $spinnerMinPx
        SpinnerMaxPx      = $spinnerMaxPx
        SpinnerMeanPx     = [Math]::Round($spinnerMeanPx, 1)
        SpinnerStdDev     = [Math]::Round($spinnerStdDev, 2)
        SpinnerCvPct      = [Math]::Round($spinnerCvPct, 2)
        SpinnerDropouts   = $spinnerDropouts
        MenuPng           = $MenuPngPath
        GameplayPng       = $GameplayPngPath
        NewCrashes        = $newCrashes
        RedscriptErrors   = $redscriptErrors
    }
}

if ([string]::IsNullOrWhiteSpace($SavedGamesDir)) {
    $defaultSaves = Join-Path $env:USERPROFILE 'Saved Games\CD Projekt Red\Cyberpunk 2077'
    if ([System.IO.Directory]::Exists($defaultSaves)) {
        $SavedGamesDir = $defaultSaves
    }
}
$latestSave = Get-LatestSaveMetadataSummary -SavesDir $SavedGamesDir
Write-Host ("[verify_intro_skip_live] Latest save: {0} (isModded={1})" -f $latestSave.SaveName, $latestSave.IsModded)

$shouldDisableDevCet = (-not $KeepDevCet) -or $DisableDevCet
$cetModsDir = Join-Path $GameFull 'bin\x64\plugins\cyber_engine_tweaks\mods'
$devCetNames = @('Edgerunners2076Dev', 'Edgerunners2078Dev', 'Edgerunners2079Dev')
$cetStashDir = Join-Path (Split-Path -Parent $cetModsDir) ("_cpdevkit_introskip_cetstash_{0}_{1}" -f $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8)))
$stashedCetMods = New-Object System.Collections.ArrayList

$menuPng     = Join-Path $OutDir 'introskip_main_menu.png'
$gameplayPng = Join-Path $OutDir 'introskip_gameplay.png'

try {
    if ($shouldDisableDevCet -and [System.IO.Directory]::Exists($cetModsDir)) {
        foreach ($modName in $devCetNames) {
            $srcMod = Join-Path $cetModsDir $modName
            if ([System.IO.Directory]::Exists($srcMod)) {
                if (-not [System.IO.Directory]::Exists($cetStashDir)) {
                    [System.IO.Directory]::CreateDirectory($cetStashDir) | Out-Null
                }
                $dstMod = Join-Path $cetStashDir $modName
                [System.IO.Directory]::Move($srcMod, $dstMod)
                [void]$stashedCetMods.Add($modName)
                Write-Host ("[verify_intro_skip_live] Temporarily stashed dev CET harness: {0}" -f $modName)
            }
        }
        if ($stashedCetMods.Count -eq 0) {
            Write-Host '[verify_intro_skip_live] No dev CET harnesses present in GameDir (clean authentic environment).'
        }
    }

    if ($TestWithoutSkipStartScreen) {
        $res0 = Invoke-ContinuousSession -SessionName 'launcher_skip_only' -ArgList @('--launcher-skip', '-modded') -MenuPngPath (Join-Path $OutDir 'introskip_main_menu_no_skipstart.png') -GameplayPngPath $gameplayPng -AllowBlockedInputFallback $true
        if (-not $res0.MenuInputBlocked) {
            Write-Output ("LIVE_VERIFY_OK cold_boot_input_blocked_without_skipstartscreen=false latest_save={0} save_is_modded={1} dev_cet_stashed={2} cold_boot_s={3} continue_load_s={4} saw_loading={5} load_burst={6}/10 spinner_min_px={7} spinner_max_px={8} spinner_mean_px={9} spinner_stddev={10} spinner_cv_pct={11} spinner_dropouts={12} out_dir={13} main_menu_png={14} gameplay_png={15} new_crashes=0 redscript_errors=0" -f $latestSave.SaveName, $latestSave.IsModded, $stashedCetMods.Count, $res0.ColdBootS, $res0.ContinueLoadS, $res0.SawLoadingScreen, $res0.LoadBurstCaptured, $res0.SpinnerMinPx, $res0.SpinnerMaxPx, $res0.SpinnerMeanPx, $res0.SpinnerStdDev, $res0.SpinnerCvPct, $res0.SpinnerDropouts, $OutDir, $res0.MenuPng, $gameplayPng)
            exit 0
        }
        Start-Sleep -Seconds 3
    }

    $res = Invoke-ContinuousSession -SessionName 'with_skipstartscreen_modded' -ArgList @('--launcher-skip', '-skipStartScreen', '-modded') -MenuPngPath $menuPng -GameplayPngPath $gameplayPng -AllowBlockedInputFallback $false
    Write-Output ("LIVE_VERIFY_OK latest_save={0} save_is_modded={1} dev_cet_stashed={2} cold_boot_s={3} boot_frames={4} continue_load_s={5} saw_loading={6} load_burst={7}/10 spinner_min_px={8} spinner_max_px={9} spinner_mean_px={10} spinner_stddev={11} spinner_cv_pct={12} spinner_dropouts={13} out_dir={14} main_menu_png={15} gameplay_png={16} new_crashes=0 redscript_errors=0" -f $latestSave.SaveName, $latestSave.IsModded, $stashedCetMods.Count, $res.ColdBootS, $res.BootFramesCaptured, $res.ContinueLoadS, $res.SawLoadingScreen, $res.LoadBurstCaptured, $res.SpinnerMinPx, $res.SpinnerMaxPx, $res.SpinnerMeanPx, $res.SpinnerStdDev, $res.SpinnerCvPct, $res.SpinnerDropouts, $OutDir, $menuPng, $gameplayPng)
} finally {
    if ($stashedCetMods.Count -gt 0 -and -not $NoRestoreDevCet) {
        foreach ($modName in $stashedCetMods) {
            $stashedPath = Join-Path $cetStashDir $modName
            $origPath = Join-Path $cetModsDir $modName
            if ([System.IO.Directory]::Exists($stashedPath) -and -not [System.IO.Directory]::Exists($origPath)) {
                try {
                    [System.IO.Directory]::Move($stashedPath, $origPath)
                    Write-Host ("[verify_intro_skip_live] Restored dev CET harness: {0}" -f $modName)
                } catch {
                    Write-Warning ("Failed to restore dev CET harness {0} from {1}: {2}" -f $modName, $stashedPath, $_.Exception.Message)
                }
            }
        }
    }
    if ([System.IO.Directory]::Exists($cetStashDir)) {
        $remaining = @(Get-ChildItem -LiteralPath $cetStashDir -ErrorAction SilentlyContinue)
        if ($remaining.Count -eq 0) {
            Remove-Item -LiteralPath $cetStashDir -Force -ErrorAction SilentlyContinue
        }
    }
}
exit 0
