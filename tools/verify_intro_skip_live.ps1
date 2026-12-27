<#
.SYNOPSIS
    Repeatable live cold-boot + CONTINUE -> gameplay GITL verification for CpDevkitIntroSkip.

.DESCRIPTION
    Must be invoked under cp_lock.ps1 run -LockProfile gitl_live_test.
    Runs a continuous user session with --launcher-skip -skipStartScreen (NO -save, ZERO Space presses):
      1. Waits for Main Menu to render and settle, then captures introskip_main_menu.png.
      2. Focuses the window and triggers CONTINUE via keyboard (VK_DOWN to focus top item
         CONTINUE, then VK_RETURN; ZERO Space presses).
      3. Confirms Main Menu transitions into the Fast Travel loading screen and settles directly
         into live 3D gameplay (ZERO Space presses, ZERO recap video, ZERO "Press Space to
         Continue"), then captures introskip_gameplay.png.
    Optional -TestWithoutSkipStartScreen also probes --launcher-skip alone first.
    Checks r6/logs/redscript_rCURRENT.log for 0 compilation errors and CrashReporter
    (%LOCALAPPDATA%\REDEngine\ReportQueue) for NEW_CRASHES=0.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$GameDir,
    [string]$OutDir = '',
    [int]$ColdBootTimeoutSec = 150,
    [int]$MainMenuSettleSec = 10,
    [int]$ContinueTimeoutSec = 150,
    [int]$GameplaySettleSec = 14,
    [switch]$TestWithoutSkipStartScreen
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$CommonModule = Join-Path $PSScriptRoot 'CpGitlCommon.psm1'
if (-not [System.IO.File]::Exists($CommonModule)) {
    throw "Missing shared module: $CommonModule"
}
Import-Module $CommonModule -Force

$GameFull = [System.IO.Path]::GetFullPath($GameDir).TrimEnd('\', '/')
$GameExe  = Join-Path $GameFull 'bin\x64\Cyberpunk2077.exe'
if (-not [System.IO.File]::Exists($GameExe)) {
    throw "Cyberpunk2077.exe not found: $GameExe"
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

    Write-Host ("[{0}] Launching: {1} {2}" -f $SessionName, $GameExe, ($ArgList -join ' '))
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $proc = Start-Process -FilePath $GameExe -ArgumentList $ArgList -WorkingDirectory (Split-Path -Parent $GameExe) -PassThru
    $gamePid = [int]$proc.Id
    $startTicks = [int64]0

    $coldBootSec = -1.0
    $continueLoadSec = -1.0
    $menuInputBlocked = $false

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

        # Step A: Wait for Main Menu (ZERO Space presses)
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
                        if ($null -ne $sig -and $sig.Rendered) {
                            $coldBootSec = $sw.Elapsed.TotalSeconds
                            Write-Host ("[{0}] Main Menu first rendered at {1:F1}s; settling {2}s (ZERO Space presses)..." -f $SessionName, $coldBootSec, $MainMenuSettleSec)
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
            throw ("Session '{0}': Timed out after {1}s waiting for Main Menu." -f $SessionName, $ColdBootTimeoutSec)
        }
        Write-Host ("[{0}] Captured Main Menu: {1} (cold_boot={2:F1}s)" -f $SessionName, $MenuPngPath, $coldBootSec)

        # Step B: Trigger CONTINUE via keyboard (ZERO Space presses)
        # Main Menu focus initializes at index 2 (LOAD GAME), so 2x VK_UP moves focus
        # to index 0 (CONTINUE) and VK_RETURN activates CONTINUE.
        $continueStartSec = $sw.Elapsed.TotalSeconds
        $leftMenu = $false
        for ($keyTry = 1; $keyTry -le 3 -and -not $leftMenu; $keyTry++) {
            $proc.Refresh()
            if ($proc.HasExited) {
                throw "Session '$SessionName': Process exited while sending CONTINUE."
            }
            $hwnd = $proc.MainWindowHandle
            if ($hwnd -ne [IntPtr]::Zero) {
                $null = Invoke-CpForceForegroundWindow -Hwnd $hwnd
                Start-Sleep -Milliseconds 250
                if ($keyTry -eq 1) {
                    Write-Host ("[{0}] Sending 2x VK_UP (focus CONTINUE) + VK_RETURN (attempt 1/3, ZERO Space presses)..." -f $SessionName)
                    $null = Send-CpKeyPulse -Hwnd $hwnd -Vk 0x26 -Scan 0x48 -IsExtended $true -TryActivate $true
                    Start-Sleep -Milliseconds 200
                    $null = Send-CpKeyPulse -Hwnd $hwnd -Vk 0x26 -Scan 0x48 -IsExtended $true -TryActivate $true
                    Start-Sleep -Milliseconds 300
                    $null = Send-CpKeyPulse -Hwnd $hwnd -Vk 0x0D -Scan 0x1C -IsExtended $false -TryActivate $true
                } else {
                    Write-Host ("[{0}] Sending VK_RETURN (attempt {1}/3, ZERO Space presses)..." -f $SessionName, $keyTry)
                    $null = Send-CpKeyPulse -Hwnd $hwnd -Vk 0x0D -Scan 0x1C -IsExtended $false -TryActivate $true
                }
            }

            # Watch up to 5s for Main Menu to transition (black/loading frame or large visual change)
            for ($w = 0; $w -lt 10; $w++) {
                Start-Sleep -Milliseconds 500
                $proc.Refresh()
                if ($proc.HasExited) { break }
                $wHwnd = $proc.MainWindowHandle
                if ($wHwnd -ne [IntPtr]::Zero) {
                    $okP = Capture-CpGameWindowPng -Hwnd $wHwnd -OutPath $probePng -MaxAttempts 1 -SleepMs 100
                    if (-not $okP) {
                        $leftMenu = $true
                        break
                    }
                    $curSig = Get-CenterGridSignature -PngPath $probePng
                    if ($null -eq $curSig -or -not $curSig.Rendered) {
                        $leftMenu = $true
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
            Write-Host ("[{0}] CONTINUE triggered (left Main Menu at +{1:F1}s); waiting for Fast Travel load to finish into live gameplay (ZERO Space presses)..." -f $SessionName, ($sw.Elapsed.TotalSeconds - $continueStartSec))
            $firstGameplaySec = -1.0
            $gameplayCaptured = $false
            $sawDarkOrLoading = $false
            $loadDeadlineSec = $continueStartSec + $ContinueTimeoutSec

            # Wait briefly so we pass the initial menu fade into the Fast Travel loading screen
            Start-Sleep -Seconds 5

            while ($sw.Elapsed.TotalSeconds -lt $loadDeadlineSec) {
                $proc.Refresh()
                if ($proc.HasExited) {
                    throw ("Session '{0}': Cyberpunk2077 exited during save load (code={1})." -f $SessionName, $proc.ExitCode)
                }
                $hwnd = $proc.MainWindowHandle
                if ($hwnd -ne [IntPtr]::Zero -and [CpGitlNativeV1]::IsWindowResponsive($hwnd)) {
                    $okP = Capture-CpGameWindowPng -Hwnd $hwnd -OutPath $probePng -MaxAttempts 2 -SleepMs 150
                    if (-not $okP) {
                        $sawDarkOrLoading = $true
                        $firstGameplaySec = -1.0
                    } else {
                        $curSig = Get-CenterGridSignature -PngPath $probePng
                        if ($null -eq $curSig -or -not $curSig.Rendered) {
                            $sawDarkOrLoading = $true
                            $firstGameplaySec = -1.0
                        } else {
                            $diffFromMenu = Measure-GridDifference -SigA $menuSig -SigB $curSig
                            # Fast Travel loading screen is dark/sparse; live 3D gameplay (including dim indoor apartments) has MeanLuma >= 12 and LitSamples >= 32
                            if ($curSig.MeanLuma -lt 12.0 -or $curSig.LitSamples -lt 32) {
                                $sawDarkOrLoading = $true
                                $firstGameplaySec = -1.0
                            } elseif ($diffFromMenu -ge 18.0 -and ($sawDarkOrLoading -or (($sw.Elapsed.TotalSeconds - $continueStartSec) -ge 15.0))) {
                                if ($firstGameplaySec -lt 0) {
                                    $firstGameplaySec = $sw.Elapsed.TotalSeconds
                                    $continueLoadSec = $firstGameplaySec - $continueStartSec
                                    Write-Host ("[{0}] Live gameplay frame appeared at +{1:F1}s after CONTINUE (luma={2:F1}); settling {3}s..." -f $SessionName, $continueLoadSec, $curSig.MeanLuma, $GameplaySettleSec)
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
                                                    $gameplayCaptured = $true
                                                    break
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
                }
                Start-Sleep -Milliseconds 1000
            }

            if (-not $gameplayCaptured) {
                throw ("Session '{0}': Timed out after {1}s waiting for live gameplay after CONTINUE." -f $SessionName, $ContinueTimeoutSec)
            }
            Write-Host ("[{0}] Captured live gameplay: {1} (continue_load={2:F1}s)" -f $SessionName, $GameplayPngPath, $continueLoadSec)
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
        SessionName      = $SessionName
        ColdBootS        = [Math]::Round($coldBootSec, 1)
        ContinueLoadS    = [Math]::Round($continueLoadSec, 1)
        MenuInputBlocked = $menuInputBlocked
        MenuPng          = $MenuPngPath
        GameplayPng      = $GameplayPngPath
        NewCrashes       = $newCrashes
        RedscriptErrors  = $redscriptErrors
    }
}

$menuPng     = Join-Path $OutDir 'introskip_main_menu.png'
$gameplayPng = Join-Path $OutDir 'introskip_gameplay.png'

if ($TestWithoutSkipStartScreen) {
    $res0 = Invoke-ContinuousSession -SessionName 'launcher_skip_only' -ArgList @('--launcher-skip') -MenuPngPath (Join-Path $OutDir 'introskip_main_menu_no_skipstart.png') -GameplayPngPath $gameplayPng -AllowBlockedInputFallback $true
    if (-not $res0.MenuInputBlocked) {
        Write-Output ("LIVE_VERIFY_OK cold_boot_input_blocked_without_skipstartscreen=false cold_boot_s={0} continue_load_s={1} main_menu_png={2} gameplay_png={3} new_crashes=0 redscript_errors=0" -f $res0.ColdBootS, $res0.ContinueLoadS, $res0.MenuPng, $gameplayPng)
        exit 0
    }
    Start-Sleep -Seconds 3
}

$res = Invoke-ContinuousSession -SessionName 'with_skipstartscreen' -ArgList @('--launcher-skip', '-skipStartScreen') -MenuPngPath $menuPng -GameplayPngPath $gameplayPng -AllowBlockedInputFallback $false
Write-Output ("LIVE_VERIFY_OK cold_boot_s={0} continue_load_s={1} main_menu_png={2} gameplay_png={3} new_crashes=0 redscript_errors=0" -f $res.ColdBootS, $res.ContinueLoadS, $menuPng, $gameplayPng)
exit 0
