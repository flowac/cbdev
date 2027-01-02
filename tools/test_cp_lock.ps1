<#
.SYNOPSIS
    Self-contained, sandboxed offline test suite for cp_lock.ps1, deploy_to_gamedir.ps1,
    and init_vanilla_cache.ps1.

.DESCRIPTION
    100% portable, zero-secrets, strictly isolated inside %TEMP%\cp_lock_test_<pid>_<guid>.
    Never touches real <GameDir>, real Saved Games, live %LOCALAPPDATA%\cp_broker, or
    sibling repositories.
#>

[CmdletBinding()]
param(
    [int]$SuiteTimeoutSeconds = 300,
    [string]$Filter = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ToolsDir     = Split-Path -Parent $MyInvocation.MyCommand.Path
$CpLockPs1    = Join-Path $ToolsDir 'cp_lock.ps1'
$DeployPs1    = Join-Path $ToolsDir 'deploy_to_gamedir.ps1'
$InitCachePs1 = Join-Path $ToolsDir 'init_vanilla_cache.ps1'

$SandboxName   = "cp_lock_test_{0}_{1}" -f $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
$SandboxRoot   = [System.IO.Path]::GetFullPath((Join-Path $env:TEMP $SandboxName)).TrimEnd('\', '/')
$SandboxPrefix = $SandboxRoot + '\'
[System.IO.Directory]::CreateDirectory($SandboxRoot) | Out-Null

$TrackedProcs = New-Object System.Collections.ArrayList
$SuiteSw      = [System.Diagnostics.Stopwatch]::StartNew()
$PassCount    = 0
$FailCount    = 0

function Assert-InSandbox {
    param([string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
    if (-not $full.Equals($SandboxRoot, [StringComparison]::OrdinalIgnoreCase) -and
        -not $full.StartsWith($SandboxPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "SANDBOX GUARD VIOLATION: '$full' is outside '$SandboxRoot'."
    }
    return $full
}

function Assert-Budget {
    if ($SuiteSw.Elapsed.TotalSeconds -ge $SuiteTimeoutSeconds) {
        throw "Suite watchdog timeout exceeded (${SuiteTimeoutSeconds}s)."
    }
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
}

function Assert-Equal {
    param([object]$Actual, [object]$Expected, [string]$Message)
    if ($Actual -ne $Expected) {
        throw "Assertion failed ($Message): expected='$Expected' actual='$Actual'"
    }
}

function Get-FileSha256Upper {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $hash = $sha.ComputeHash($fs)
        return ([System.BitConverter]::ToString($hash)).Replace('-', '').ToUpperInvariant()
    } finally {
        $fs.Dispose()
        $sha.Dispose()
    }
}

function Start-TrackedPs {
    param(
        [string[]]$ArgList,
        [switch]$RedirectStdout,
        [hashtable]$Environment = $null
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $escaped = @()
    foreach ($a in $ArgList) {
        if ($a -match '[\s"]') {
            $escaped += ('"' + ($a -replace '"', '\"') + '"')
        } else {
            $escaped += $a
        }
    }
    $psi.Arguments = ($escaped -join ' ')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    if ($RedirectStdout) {
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
    }
    if ($null -ne $Environment) {
        foreach ($ek in $Environment.Keys) {
            $psi.EnvironmentVariables[[string]$ek] = [string]$Environment[$ek]
        }
    }
    $p = [System.Diagnostics.Process]::Start($psi)
    [void]$TrackedProcs.Add($p)
    return $p
}

function Invoke-PsSync {
    param(
        [string]$ScriptPath,
        [string[]]$ArgList,
        [int]$TimeoutMs = 60000,
        [hashtable]$Environment = $null
    )
    Assert-Budget
    $p = Start-TrackedPs -ArgList (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ScriptPath) + $ArgList) -RedirectStdout -Environment $Environment
    $stdoutTask = $p.StandardOutput.ReadToEndAsync()
    $stderrTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutMs)) {
        try { $p.Kill() } catch {}
        throw "$ScriptPath timed out after $($TimeoutMs)ms."
    }
    return [pscustomobject]@{
        ExitCode = $p.ExitCode
        Stdout   = $stdoutTask.GetAwaiter().GetResult()
        Stderr   = $stderrTask.GetAwaiter().GetResult()
    }
}

function Invoke-CpLockSync {
    param(
        [string[]]$ArgList,
        [hashtable]$Environment = $null
    )
    return Invoke-PsSync -ScriptPath $CpLockPs1 -ArgList $ArgList -TimeoutMs 60000 -Environment $Environment
}

function Test-CaseMatchesFilter {
    param(
        [string]$Name,
        [string]$FilterText
    )
    if ([string]::IsNullOrWhiteSpace($FilterText)) { return $true }
    $trimmed = $FilterText.Trim()
    if ($trimmed.IndexOf('*') -ge 0 -or $trimmed.IndexOf('?') -ge 0) {
        return ($Name -like $trimmed)
    }
    if ($trimmed -match '^(?i)Test\s+\d+$') {
        return ($Name -imatch ('^' + [regex]::Escape($trimmed) + '\b'))
    }
    return ($Name.IndexOf($trimmed, [StringComparison]::OrdinalIgnoreCase) -ge 0)
}

function Run-TestCase {
    param(
        [string]$Name,
        [scriptblock]$Body
    )
    if (-not (Test-CaseMatchesFilter -Name $Name -FilterText $Filter)) {
        return
    }
    Assert-Budget
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        & $Body
        $sw.Stop()
        $script:PassCount++
        Write-Output ("[PASS] {0} ({1:N2}s)" -f $Name, $sw.Elapsed.TotalSeconds)
    } catch {
        $sw.Stop()
        $script:FailCount++
        Write-Output ("[FAIL] {0} ({1:N2}s): {2}" -f $Name, $sw.Elapsed.TotalSeconds, $_.Exception.Message)
    }
}

# Compile disposable per-run unique mock game executable inside sandbox (parallel-safe)
$MockProcName = "MockCp_{0}_{1}" -f $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 6))
$MockExePath = Assert-InSandbox (Join-Path $SandboxRoot ($MockProcName + '.exe'))
$mockCs = @'
using System;
using System.Threading;
public static class Program {
    public static void Main(string[] args) {
        int ms = 30000;
        if (args.Length > 0) int.TryParse(args[0], out ms);
        Thread.Sleep(ms);
    }
}
'@
Add-Type -TypeDefinition $mockCs -OutputAssembly $MockExePath -OutputType ConsoleApplication

# Load Win32 helper for creation ticks lookup in tests
if (-not ([System.Management.Automation.PSTypeName]'TestWin32Helper').Type) {
    $helperCs = @'
using System;
using System.Runtime.InteropServices;
public static class TestWin32Helper {
    [StructLayout(LayoutKind.Sequential)]
    public struct FILETIME { public uint dwLow; public uint dwHigh; public long ToTicks() { return ((long)dwHigh << 32) | (uint)dwLow; } }
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetProcessTimes(IntPtr h, out FILETIME ct, out FILETIME et, out FILETIME kt, out FILETIME ut);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr h);
    public static long GetCreationTicks(int pid) {
        IntPtr h = OpenProcess(0x1000, false, (uint)pid);
        if (h == IntPtr.Zero) return 0;
        try {
            FILETIME ct, et, kt, ut;
            if (!GetProcessTimes(h, out ct, out et, out kt, out ut)) return 0;
            return ct.ToTicks();
        } finally { CloseHandle(h); }
    }
}
'@
    Add-Type -TypeDefinition $helperCs -Language CSharp
}

$DeployCmdInfo = Get-Command -Name $DeployPs1
$DeployHasRemoveIncompat = $DeployCmdInfo.Parameters.ContainsKey('RemoveIncompatibleMods')
$DeployHasUninstall      = $DeployCmdInfo.Parameters.ContainsKey('Uninstall')

try {
    # -----------------------------------------------------------------------
    # Test 1: PS 5.1 AST + ASCII-Only Check (*.ps1 and *.psm1)
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 1: PS 5.1 AST + ASCII-Only Check' {
        $psFiles = @(Get-ChildItem -LiteralPath $ToolsDir -File | Where-Object { $_.Extension -in @('.ps1', '.psm1') })
        Assert-True ($psFiles.Count -ge 5) 'Expected at least 5 tools/*.ps1 and *.psm1 files'
        foreach ($f in $psFiles) {
            $tokens = $null
            $parseErrors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$parseErrors)
            Assert-Equal $parseErrors.Count 0 ("AST parse errors in $($f.Name): " + (($parseErrors | ForEach-Object { $_.Message }) -join '; '))

            $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
            $nonAscii = 0
            foreach ($b in $bytes) {
                if ($b -gt 127) { $nonAscii++ }
            }
            Assert-Equal $nonAscii 0 "Non-ASCII byte(s) found in $($f.Name)"
        }
    }

    # -----------------------------------------------------------------------
    # Test 2: Real Mutual Exclusion
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 2: Real Mutual Exclusion' {
        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't2_broker')
        $wt1   = Assert-InSandbox (Join-Path $SandboxRoot 't2_wt1')
        $wt2   = Assert-InSandbox (Join-Path $SandboxRoot 't2_wt2')
        $logF  = Assert-InSandbox (Join-Path $SandboxRoot 't2_events.log')
        [System.IO.Directory]::CreateDirectory($wt1) | Out-Null
        [System.IO.Directory]::CreateDirectory($wt2) | Out-Null

        $scriptA = Assert-InSandbox (Join-Path $SandboxRoot 't2_a.ps1')
        $scriptB = Assert-InSandbox (Join-Path $SandboxRoot 't2_b.ps1')
        [System.IO.File]::WriteAllText($scriptA, "Add-Content -Path '$logF' -Value ('A START ' + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()); Start-Sleep -Milliseconds 700; Add-Content -Path '$logF' -Value ('A END ' + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())")
        [System.IO.File]::WriteAllText($scriptB, "Add-Content -Path '$logF' -Value ('B START ' + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()); Start-Sleep -Milliseconds 700; Add-Content -Path '$logF' -Value ('B END ' + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())")

        $pA = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1, 'run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '30', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptA)
        $pB = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1, 'run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt2, '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '30', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptB)

        Assert-True ($pA.WaitForExit(30000)) 'pA timed out'
        Assert-True ($pB.WaitForExit(30000)) 'pB timed out'
        Assert-Equal $pA.ExitCode 0 'pA exit code'
        Assert-Equal $pB.ExitCode 0 'pB exit code'

        $lines = @(Get-Content -LiteralPath $logF)
        Assert-Equal $lines.Count 4 'Expected 4 START/END lines'
        $first = ($lines[0] -split ' ')[0]
        $second = ($lines[1] -split ' ')[0]
        Assert-Equal $first $second 'First job must END before second job STARTs (zero overlap)'
    }

    # -----------------------------------------------------------------------
    # Test 3: Hierarchical Multi-Lock Anti-Deadlock + FIFO Order
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 3: Hierarchical Multi-Lock Anti-Deadlock + FIFO Order' {
        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't3_broker')
        $wt1   = Assert-InSandbox (Join-Path $SandboxRoot 't3_wt1')
        $wt2   = Assert-InSandbox (Join-Path $SandboxRoot 't3_wt2')
        $wt3   = Assert-InSandbox (Join-Path $SandboxRoot 't3_wt3')
        $wt4   = Assert-InSandbox (Join-Path $SandboxRoot 't3_wt4')
        foreach ($d in @($wt1, $wt2, $wt3, $wt4)) { [System.IO.Directory]::CreateDirectory($d) | Out-Null }

        # Part A: Staggered A=[wt1,gpu], B=[wt1,gpu], C=[wt2,gpu] -> zero deadlock
        $sShort = Assert-InSandbox (Join-Path $SandboxRoot 't3_short.ps1')
        [System.IO.File]::WriteAllText($sShort, 'Start-Sleep -Milliseconds 300')
        $p1 = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1, 'run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '30', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $sShort)
        Start-Sleep -Milliseconds 100
        $p2 = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1, 'run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '30', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $sShort)
        Start-Sleep -Milliseconds 100
        $p3 = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1, 'run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt2, '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '30', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $sShort)
        foreach ($pr in @($p1, $p2, $p3)) {
            Assert-True ($pr.WaitForExit(30000)) 'Multi-lock job timed out (deadlock?)'
            Assert-Equal $pr.ExitCode 0 'Multi-lock job exit code'
        }

        # Part B: Strict FIFO order A -> B -> C -> D on gpu_exclusive
        $fifoLog = Assert-InSandbox (Join-Path $SandboxRoot 't3_fifo.log')
        $pHoldA = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1, 'hold', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '20', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog') -RedirectStdout
        $lineA = $pHoldA.StandardOutput.ReadLine()
        Assert-Equal $lineA 'LEASE_ACQUIRED' 'Holder A must print LEASE_ACQUIRED'
        Add-Content -Path $fifoLog -Value 'A'

        $waiterSpecs = @(
            @{ Label = 'B'; Wt = $wt2; ExpectedDepth = 1 },
            @{ Label = 'C'; Wt = $wt3; ExpectedDepth = 2 },
            @{ Label = 'D'; Wt = $wt4; ExpectedDepth = 3 }
        )
        $waiterProcs = @()
        foreach ($ws in $waiterSpecs) {
            $wScript = Assert-InSandbox (Join-Path $SandboxRoot ("t3_w_{0}.ps1" -f $ws.Label))
            [System.IO.File]::WriteAllText($wScript, "Add-Content -Path '$fifoLog' -Value '$($ws.Label)'")
            $wp = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1, 'run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $ws.Wt, '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '30', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $wScript)
            $waiterProcs += $wp

            # Poll status -Json until gpu_exclusive queue depth == ExpectedDepth
            $qSw = [System.Diagnostics.Stopwatch]::StartNew()
            $observed = $false
            while ($qSw.Elapsed.TotalSeconds -lt 15) {
                $st = Invoke-CpLockSync -ArgList @('status', '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-Json')
                if ($st.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($st.Stdout)) {
                    $stObj = $st.Stdout | ConvertFrom-Json
                    $qProp = $stObj.queue.PSObject.Properties['gpu_exclusive']
                    if ($null -ne $qProp -and @($qProp.Value).Count -eq $ws.ExpectedDepth) {
                        $observed = $true
                        break
                    }
                }
                Start-Sleep -Milliseconds 100
            }
            Assert-True $observed "Expected gpu_exclusive queue depth $($ws.ExpectedDepth) for waiter $($ws.Label)"
        }

        # Release A
        $pHoldA.Kill()
        [void]$pHoldA.WaitForExit(5000)

        foreach ($wp in $waiterProcs) {
            Assert-True ($wp.WaitForExit(30000)) 'FIFO waiter timed out'
            Assert-Equal $wp.ExitCode 0 'FIFO waiter exit code'
        }

        $order = (Get-Content -LiteralPath $fifoLog) -join '->'
        Assert-Equal $order 'A->B->C->D' 'Strict FIFO order'
    }

    # -----------------------------------------------------------------------
    # Test 4: Dead & Reused-PID Ticket Pruning
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 4: Dead & Reused-PID Ticket Pruning' {
        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't4_broker')
        $wt1   = Assert-InSandbox (Join-Path $SandboxRoot 't4_wt1')
        [System.IO.Directory]::CreateDirectory($wt1) | Out-Null

        $gpuQ = Assert-InSandbox (Join-Path (Join-Path $bRoot 'queue') 'gpu_exclusive')
        [System.IO.Directory]::CreateDirectory($gpuQ) | Out-Null

        # Seed earliest ticket with dead PID and second ticket with LIVE PID ($PID) + wrong creation_ticks
        $deadTicket   = Assert-InSandbox (Join-Path $gpuQ '00000000000000000001_999999_12345_dead0001.ticket')
        $reusedTicket = Assert-InSandbox (Join-Path $gpuQ ("00000000000000000002_{0}_1_reus0002.ticket" -f $PID))
        [System.IO.File]::WriteAllText($deadTicket, 'dead')
        [System.IO.File]::WriteAllText($reusedTicket, 'reused')

        $res = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '15', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'PRUNED_OK')
        Assert-Equal $res.ExitCode 0 "Pruned acquisition failed: $($res.Stderr)"
        Assert-True (-not [System.IO.File]::Exists($deadTicket)) 'Dead ticket should be pruned'
        Assert-True (-not [System.IO.File]::Exists($reusedTicket)) 'Reused-PID ticket should be pruned'
    }

    # -----------------------------------------------------------------------
    # Test 5: TerminateProcess Crash Auto-Release + hold Lifecycle
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 5: TerminateProcess Crash Auto-Release + hold Lifecycle' {
        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't5_broker')
        $wt1   = Assert-InSandbox (Join-Path $SandboxRoot 't5_wt1')
        [System.IO.Directory]::CreateDirectory($wt1) | Out-Null

        $pHold = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1, 'hold', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '15', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog') -RedirectStdout
        $ready = $pHold.StandardOutput.ReadLine()
        Assert-Equal $ready 'LEASE_ACQUIRED' 'hold must flush LEASE_ACQUIRED'

        $st1 = Invoke-CpLockSync -ArgList @('status', '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-Json')
        $st1Obj = $st1.Stdout | ConvertFrom-Json
        $gpuHolder = @($st1Obj.holders | Where-Object { $_.resource -eq 'gpu_exclusive' })
        Assert-Equal $gpuHolder.Count 1 'Expected 1 gpu_exclusive holder'
        Assert-Equal $gpuHolder[0].stale $false 'Holder should be live'

        Stop-Process -Id $pHold.Id -Force
        Assert-True ($pHold.WaitForExit(5000)) 'Killed hold process did not exit within 5s'

        $st2 = Invoke-CpLockSync -ArgList @('status', '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-Json')
        $st2Obj = $st2.Stdout | ConvertFrom-Json
        $staleHolder = @($st2Obj.holders | Where-Object { $_.resource -eq 'gpu_exclusive' })
        Assert-True ($staleHolder.Count -eq 1 -and $staleHolder[0].stale -eq $true) 'Crashed sidecar should report stale=true'

        $resNext = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '10', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'RECOVERED_OK')
        Assert-Equal $resNext.ExitCode 0 "Next acquisition after crash failed: $($resNext.Stderr)"
    }

    # -----------------------------------------------------------------------
    # Test 6: Win32 Job Object Child-Tree Kill (KILL_ON_JOB_CLOSE)
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 6: Win32 Job Object Child-Tree Kill' {
        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't6_broker')
        $wt1   = Assert-InSandbox (Join-Path $SandboxRoot 't6_wt1')
        $childPidFile = Assert-InSandbox (Join-Path $SandboxRoot 't6_child.pid')
        $grandPidFile = Assert-InSandbox (Join-Path $SandboxRoot 't6_grand.pid')
        [System.IO.Directory]::CreateDirectory($wt1) | Out-Null

        $spawnerPs1 = Assert-InSandbox (Join-Path $SandboxRoot 't6_spawner.ps1')
        $spawnerBody = @"
Set-Content -Path '$childPidFile' -Value `$PID
`$gc = Start-Process -FilePath '$MockExePath' -ArgumentList '60000' -PassThru -WindowStyle Hidden
Set-Content -Path '$grandPidFile' -Value `$gc.Id
Start-Sleep -Seconds 60
"@
        [System.IO.File]::WriteAllText($spawnerPs1, $spawnerBody)

        $res = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'offline_verify', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-AcquireTimeoutSeconds', '10', '-MaxRunSeconds', '2', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $spawnerPs1)
        Assert-Equal $res.ExitCode 124 "Expected timeout exit code 124 (stderr=$($res.Stderr))"

        Assert-True ([System.IO.File]::Exists($childPidFile)) 'Child PID file missing'
        Assert-True ([System.IO.File]::Exists($grandPidFile)) 'Grandchild PID file missing'
        $cPid = [int](Get-Content -LiteralPath $childPidFile -Raw).Trim()
        $gPid = [int](Get-Content -LiteralPath $grandPidFile -Raw).Trim()

        $deadSw = [System.Diagnostics.Stopwatch]::StartNew()
        $bothDead = $false
        while ($deadSw.Elapsed.TotalSeconds -lt 5) {
            $cAlive = $null -ne (Get-Process -Id $cPid -ErrorAction SilentlyContinue)
            $gAlive = $null -ne (Get-Process -Id $gPid -ErrorAction SilentlyContinue)
            if (-not $cAlive -and -not $gAlive) {
                $bothDead = $true
                break
            }
            Start-Sleep -Milliseconds 100
        }
        Assert-True $bothDead "Child ($cPid) and grandchild ($gPid) must both be dead within 5s"
    }

    # -----------------------------------------------------------------------
    # Test 7: Exit-Code Contract & HUMAN_PAUSE / Unmanaged vs Managed PID Safety
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 7: Exit-Code Contract & HUMAN_PAUSE / Managed PID Safety' {
        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't7_broker')
        $wt1   = Assert-InSandbox (Join-Path $SandboxRoot 't7_wt1')
        $gDir  = Assert-InSandbox (Join-Path $SandboxRoot 't7_gamedir')
        $sDir  = Assert-InSandbox (Join-Path $SandboxRoot 't7_saves')
        foreach ($d in @($wt1, $gDir, $sDir)) { [System.IO.Directory]::CreateDirectory($d) | Out-Null }

        # 7a. pause -> status paused -> gitl_live_test exits 20 -> resume unblocks
        $rPause = Invoke-CpLockSync -ArgList @('pause', '-BrokerRoot', $bRoot, '-Reason', 'UnitTestPause')
        Assert-Equal $rPause.ExitCode 0 'pause exit code'
        $rStat = Invoke-CpLockSync -ArgList @('status', '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-Json')
        Assert-Equal (($rStat.Stdout | ConvertFrom-Json).human_pause) $true 'status should show human_pause=true'

        $rBlocked = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gDir, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $rBlocked.ExitCode 20 'HUMAN_PAUSE must return exit 20'

        $rResume = Invoke-CpLockSync -ArgList @('resume', '-BrokerRoot', $bRoot)
        Assert-Equal $rResume.ExitCode 0 'resume exit code'

        # 7b. Unmanaged MockCyberpunk2077.exe -> exit 21 and stays alive
        $mockProc = Start-Process -FilePath $MockExePath -ArgumentList '30000' -PassThru -WindowStyle Hidden
        [void]$TrackedProcs.Add($mockProc)
        Start-Sleep -Milliseconds 150

        $rUnm = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gDir, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $rUnm.ExitCode 21 'Unmanaged game process must return exit 21'
        Assert-True (-not $mockProc.HasExited) 'Unmanaged game process must stay alive'

        # 7c. Clear 7b human_activity.json, record exact (PID, CreationTimeTicks) in managed_game.json -> reconciler kills it and runs payload (0)
        $mgDir = Assert-InSandbox (Join-Path $bRoot 'state')
        [System.IO.Directory]::CreateDirectory($mgDir) | Out-Null
        $haPath = Assert-InSandbox (Join-Path $mgDir 'human_activity.json')
        if ([System.IO.File]::Exists($haPath)) { [System.IO.File]::Delete($haPath) }
        $mgPath = Assert-InSandbox (Join-Path $mgDir 'managed_game.json')
        $mockTicks = [TestWin32Helper]::GetCreationTicks($mockProc.Id)
        $mgJson = ([ordered]@{
            pid                  = $mockProc.Id
            start_time_utc_ticks = $mockTicks
            exe_path             = $MockExePath
            run_id               = 'test_orphan'
        } | ConvertTo-Json)
        [System.IO.File]::WriteAllText($mgPath, $mgJson)

        $rMan = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gDir, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'MANAGED_CLEAN')
        Assert-Equal $rMan.ExitCode 0 "Managed orphan cleanup + payload failed: $($rMan.Stderr)"
        Assert-True ($mockProc.WaitForExit(3000)) 'Managed orphan process should have been killed'
        Assert-True (-not [System.IO.File]::Exists($mgPath)) 'managed_game.json should be cleared'
        Assert-True ([System.IO.File]::Exists((Join-Path $mgDir 'last_managed_exit.json'))) 'last_managed_exit.json should be written on managed cleanup'

        # 7d. Synthetic version.json mismatch -> exit 23
        $vCache = Assert-InSandbox (Join-Path $bRoot 'vanilla_251_cache')
        [System.IO.Directory]::CreateDirectory($vCache) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $vCache 'version.json'), '{"game_exe_sha256":"0000000000000000000000000000000000000000000000000000000000000000"}')
        $fakeExeDir = Assert-InSandbox (Join-Path (Join-Path $gDir 'bin') 'x64')
        [System.IO.Directory]::CreateDirectory($fakeExeDir) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $fakeExeDir 'Cyberpunk2077.exe'), 'FAKE_BINARY_MISMATCH')

        $rVer = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gDir, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $rVer.ExitCode 23 'Version mismatch must return exit 23'

        # 7e. Lock acquisition timeout -> exit 22
        $pHold = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1, 'hold', '-LockProfile', 'offline_verify', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-AcquireTimeoutSeconds', '10', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog') -RedirectStdout
        Assert-Equal ($pHold.StandardOutput.ReadLine()) 'LEASE_ACQUIRED' 'hold ready for timeout test'
        try {
            $rTo = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'offline_verify', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-AcquireTimeoutSeconds', '1', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
            Assert-Equal $rTo.ExitCode 22 'Acquire timeout must return exit 22'
        } finally {
            $pHold.Kill()
            [void]$pHold.WaitForExit(5000)
        }
    }

    # -----------------------------------------------------------------------
    # Test 8: Fail-Closed Global Save-Journal Replay
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 8: Fail-Closed Global Save-Journal Replay' {
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem

        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't8_broker')
        $wt1   = Assert-InSandbox (Join-Path $SandboxRoot 't8_wt1')
        $gDir  = Assert-InSandbox (Join-Path $SandboxRoot 't8_gamedir')
        $sDir  = Assert-InSandbox (Join-Path $SandboxRoot 't8_saves')
        $otherSaves = Assert-InSandbox (Join-Path $SandboxRoot 't8_other_saves')
        $cetDir = Assert-InSandbox (Join-Path $SandboxRoot 't8_cet')
        $jDir  = Assert-InSandbox (Join-Path $bRoot 'saves')
        $bakDir = Assert-InSandbox (Join-Path $jDir 'backups')
        foreach ($d in @($wt1, $gDir, $sDir, $otherSaves, $cetDir, $jDir, $bakDir)) { [System.IO.Directory]::CreateDirectory($d) | Out-Null }

        $jPath = Assert-InSandbox (Join-Path $jDir 'active_save_journal.json')
        $auto0Dir = Assert-InSandbox (Join-Path $sDir 'AutoSave-0')
        $auto1Dir = Assert-InSandbox (Join-Path $sDir 'AutoSave-1')
        $ponr0Dir = Assert-InSandbox (Join-Path $sDir 'PointOfNoReturnSave-0')
        $man901Dir = Assert-InSandbox (Join-Path $sDir 'ManualSave-901')
        foreach ($d in @($auto0Dir, $auto1Dir, $ponr0Dir, $man901Dir)) { [System.IO.Directory]::CreateDirectory($d) | Out-Null }

        $origBytes = 'GOOD_AUTOSAVE_0_PAYLOAD_BYTES'
        $pastTime = [DateTime]::UtcNow.AddMinutes(-5)
        [System.IO.File]::WriteAllText((Join-Path $auto0Dir 'sav.dat'), 'CORRUPTED_BYTES')
        [System.IO.File]::WriteAllText((Join-Path $auto1Dir 'sav.dat'), 'NEW_VOLATILE_SAVE')
        [System.IO.File]::WriteAllText((Join-Path $ponr0Dir 'sav.dat'), 'NEW_PONR_SAVE')
        [System.IO.File]::WriteAllText((Join-Path $man901Dir 'sav.dat'), 'STAGED_DISPOSABLE')
        foreach ($sf in @((Join-Path $auto0Dir 'sav.dat'), (Join-Path $auto1Dir 'sav.dat'), (Join-Path $ponr0Dir 'sav.dat'))) {
            [System.IO.File]::SetLastWriteTimeUtc($sf, $pastTime)
        }
        foreach ($sd in @($auto0Dir, $auto1Dir, $ponr0Dir)) {
            [System.IO.Directory]::SetLastWriteTimeUtc($sd, $pastTime)
        }

        [System.IO.File]::WriteAllText((Join-Path $cetDir 'gitl_cmd.json'), '{"stale":true}')
        [System.IO.File]::WriteAllText((Join-Path $cetDir 'gitl_req.json'), '{"stale":true}')
        [System.IO.File]::WriteAllText((Join-Path $cetDir 'gitl_res.json'), '{"stale":true}')
        [System.IO.File]::WriteAllText((Join-Path $cetDir 'gitl_input_req.json'), '{"stale":true}')
        [System.IO.File]::WriteAllText((Join-Path $cetDir 'gitl_input_ack.json'), '{"stale":true}')
        [System.IO.File]::WriteAllText((Join-Path $cetDir 'db.sqlite3'), 'KEEP_DB')
        [System.IO.File]::WriteAllText((Join-Path $cetDir 'live_debug.txt'), 'KEEP_LOG')

        # Seed stale Edgerunners2076Dev, introskip stash, and unrelated OtherCetMod under GameDir
        $t8CetBase  = Assert-InSandbox (Join-Path $gDir 'bin\x64\plugins\cyber_engine_tweaks')
        $t8DevDir   = Assert-InSandbox (Join-Path $t8CetBase 'mods\Edgerunners2076Dev')
        $t8OtherCet = Assert-InSandbox (Join-Path $t8CetBase 'mods\OtherCetMod')
        $t8StashDir = Assert-InSandbox (Join-Path $t8CetBase '_cpdevkit_introskip_cetstash_99_deadbeef')
        foreach ($d in @($t8DevDir, $t8OtherCet, $t8StashDir)) { [System.IO.Directory]::CreateDirectory($d) | Out-Null }
        [System.IO.File]::WriteAllText((Join-Path $t8DevDir 'init.lua'), '-- stale 2076 dev')
        [System.IO.File]::WriteAllText((Join-Path $t8OtherCet 'init.lua'), '-- keep third party')
        [System.IO.File]::WriteAllText((Join-Path $t8StashDir 'stale.txt'), 'stale')

        # 8a. Mismatched savedGamesDir -> exit 23 without deleting anything
        $badDirJournal = ([ordered]@{
            schemaVersion = 1
            runId = 'r1'
            savedGamesDir = $otherSaves
            stagedSlotName = 'ManualSave-901'
            stagedSlotDir = (Join-Path $otherSaves 'ManualSave-901')
            preExistingVolatileSaves = @('AutoSave-0')
            backupZipPath = ''
            runStartUtcTicks = 1
        } | ConvertTo-Json)
        [System.IO.File]::WriteAllText($jPath, $badDirJournal)
        $rBadDir = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gDir, '-SavedGamesDir', $sDir, '-CetHarnessDir', $cetDir, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $rBadDir.ExitCode 23 'Mismatched savedGamesDir must exit 23'
        Assert-True ([System.IO.Directory]::Exists($man901Dir)) 'Nothing should be deleted on mismatch'

        # 8a2. Omitting -SavedGamesDir against a sandboxed journal fails closed exit 23 without deleting saves
        $rOmitSaves = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gDir, '-CetHarnessDir', $cetDir, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $rOmitSaves.ExitCode 23 'Omitting -SavedGamesDir against sandboxed journal must fail closed exit 23'
        Assert-True ([System.IO.Directory]::Exists($man901Dir)) 'Nothing should be deleted when -SavedGamesDir omitted'

        # 8b. Zip-slip entry -> exit 23 without deleting anything
        $slipZip = Assert-InSandbox (Join-Path $jDir 'slip.zip')
        $za = [System.IO.Compression.ZipFile]::Open($slipZip, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $ent = $za.CreateEntry('..\evil.txt')
            $sw = New-Object System.IO.StreamWriter($ent.Open())
            $sw.Write('EVIL')
            $sw.Dispose()
        } finally { $za.Dispose() }

        $slipJournal = ([ordered]@{
            schemaVersion = 1
            runId = 'r2'
            savedGamesDir = $sDir
            stagedSlotName = 'ManualSave-901'
            stagedSlotDir = $man901Dir
            preExistingVolatileSaves = @('AutoSave-0')
            backupZipPath = $slipZip
            runStartUtcTicks = 1
        } | ConvertTo-Json)
        [System.IO.File]::WriteAllText($jPath, $slipJournal)
        $rSlip = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gDir, '-SavedGamesDir', $sDir, '-CetHarnessDir', $cetDir, '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $rSlip.ExitCode 23 'Zip-slip must exit 23'
        Assert-True ([System.IO.Directory]::Exists($man901Dir)) 'Nothing should be deleted on zip-slip'

        # 8c. Valid journal + backup zip + rotation in sandbox backups dir
        $baseBakTime = [DateTime]::UtcNow.AddMinutes(-20)
        for ($bi = 1; $bi -le 4; $bi++) {
            $oldZip = Assert-InSandbox (Join-Path $bakDir ("old_{0:D2}.zip" -f $bi))
            [System.IO.File]::WriteAllText($oldZip, "OLD_ZIP_$bi")
            [System.IO.File]::SetLastWriteTimeUtc($oldZip, $baseBakTime.AddMinutes($bi))
        }
        $goodZip = Assert-InSandbox (Join-Path $bakDir 'good.zip')
        $za2 = [System.IO.Compression.ZipFile]::Open($goodZip, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $ent2 = $za2.CreateEntry('AutoSave-0/sav.dat')
            $sw2 = New-Object System.IO.StreamWriter($ent2.Open())
            $sw2.Write($origBytes)
            $sw2.Dispose()
        } finally { $za2.Dispose() }
        [System.IO.File]::SetLastWriteTimeUtc($goodZip, $baseBakTime.AddMinutes(10))

        $goodJournal = ([ordered]@{
            schemaVersion = 1
            runId = 'r3'
            savedGamesDir = $sDir
            stagedSlotName = 'ManualSave-901'
            stagedSlotDir = $man901Dir
            preExistingVolatileSaves = @('AutoSave-0')
            backupZipPath = $goodZip
            runStartUtcTicks = 1
        } | ConvertTo-Json)
        [System.IO.File]::WriteAllText($jPath, $goodJournal)
        $rGood = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gDir, '-SavedGamesDir', $sDir, '-CetHarnessDir', $cetDir, '-KeepBackupZips', '2', '-GameProcessName', $MockProcName, '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'REPLAY_OK')
        Assert-Equal $rGood.ExitCode 0 "Valid replay failed: $($rGood.Stderr)"
        Assert-Equal (Get-Content -LiteralPath (Join-Path $auto0Dir 'sav.dat') -Raw) $origBytes 'AutoSave-0 exact bytes restored'
        Assert-True (-not [System.IO.Directory]::Exists($auto1Dir)) 'AutoSave-1 deleted'
        Assert-True (-not [System.IO.Directory]::Exists($ponr0Dir)) 'PointOfNoReturnSave-0 deleted'
        Assert-True (-not [System.IO.Directory]::Exists($man901Dir)) 'ManualSave-901 deleted'
        Assert-True (-not [System.IO.File]::Exists($jPath)) 'Journal deleted'
        Assert-True (-not [System.IO.File]::Exists((Join-Path $cetDir 'gitl_cmd.json'))) 'Stale gitl_cmd.json deleted'
        Assert-True (-not [System.IO.File]::Exists((Join-Path $cetDir 'gitl_req.json'))) 'Stale gitl_req.json deleted'
        Assert-True (-not [System.IO.File]::Exists((Join-Path $cetDir 'gitl_res.json'))) 'Stale gitl_res.json deleted'
        Assert-True (-not [System.IO.File]::Exists((Join-Path $cetDir 'gitl_input_req.json'))) 'Stale gitl_input_req.json deleted'
        Assert-True (-not [System.IO.File]::Exists((Join-Path $cetDir 'gitl_input_ack.json'))) 'Stale gitl_input_ack.json deleted'
        Assert-True ([System.IO.File]::Exists((Join-Path $cetDir 'db.sqlite3'))) 'CET db.sqlite3 preserved'
        Assert-True ([System.IO.File]::Exists((Join-Path $cetDir 'live_debug.txt'))) 'CET live_debug.txt preserved'
        Assert-True (-not [System.IO.Directory]::Exists($t8DevDir)) 'Reconcile must purge stale Edgerunners2076Dev dir'
        Assert-True (-not [System.IO.Directory]::Exists($t8StashDir)) 'Reconcile must purge leaked _cpdevkit_introskip_cetstash_* dir'
        Assert-True ([System.IO.File]::Exists((Join-Path $t8OtherCet 'init.lua'))) 'Reconcile must preserve non-Edgerunners CET mods'

        $remBakZips = @(Get-ChildItem -LiteralPath $bakDir -Filter '*.zip' -File | Sort-Object Name)
        Assert-Equal $remBakZips.Count 2 'Backup zip rotation should retain newest 2 zips'
        Assert-True ([System.IO.File]::Exists($goodZip)) 'Newest good.zip retained'
        Assert-True ([System.IO.File]::Exists((Join-Path $bakDir 'old_04.zip'))) 'Second newest old_04.zip retained'
        Assert-True (-not [System.IO.File]::Exists((Join-Path $bakDir 'old_01.zip'))) 'Oldest old_01.zip pruned'
    }

    # -----------------------------------------------------------------------
    # Test 9: deploy_to_gamedir.ps1
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 9: deploy_to_gamedir.ps1' {
        $src   = Assert-InSandbox (Join-Path $SandboxRoot 't9_src')
        $gd    = Assert-InSandbox (Join-Path $SandboxRoot 't9_gamedir')
        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't9_broker')
        $sDir  = Assert-InSandbox (Join-Path $SandboxRoot 't9_saves')
        $srcScripts = Assert-InSandbox (Join-Path $src 'r6\scripts\TestMod')
        $srcTweaks  = Assert-InSandbox (Join-Path $src 'r6\tweaks\TestMod')
        $srcArch    = Assert-InSandbox (Join-Path $src 'archive\pc\mod')
        $srcCet     = Assert-InSandbox (Join-Path $src 'tools\cet_dev_harness')
        $dstOtherScripts = Assert-InSandbox (Join-Path $gd 'r6\scripts\OtherMod')
        $dstArch    = Assert-InSandbox (Join-Path $gd 'archive\pc\mod')
        $dstCet     = Assert-InSandbox (Join-Path $gd 'bin\x64\plugins\cyber_engine_tweaks\mods\TestModDev')
        $dstOtherCet = Assert-InSandbox (Join-Path $gd 'bin\x64\plugins\cyber_engine_tweaks\mods\OtherCetMod')
        $dstStale2076Dev = Assert-InSandbox (Join-Path $gd 'bin\x64\plugins\cyber_engine_tweaks\mods\Edgerunners2076Dev')
        foreach ($d in @($bRoot, $sDir, $srcScripts, $srcTweaks, $srcArch, $srcCet, $dstOtherScripts, $dstArch, $dstCet, $dstOtherCet, $dstStale2076Dev)) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }

        [System.IO.File]::WriteAllText((Join-Path $srcScripts 'Main.reds'), '// v1')
        [System.IO.File]::WriteAllText((Join-Path $srcTweaks 'Main.yaml'), 'key: 1')
        [System.IO.File]::WriteAllText((Join-Path $srcArch 'TestMod.archive'), 'ARCHIVE_V1')
        [System.IO.File]::WriteAllText((Join-Path $srcArch 'TestMod.xl'), 'xl: 1')
        [System.IO.File]::WriteAllText((Join-Path $srcCet 'init.lua'), '-- init')
        [System.IO.File]::WriteAllText((Join-Path $srcCet 'scenarios.lua'), '-- scen')

        [System.IO.File]::WriteAllText((Join-Path $dstOtherScripts 'Keep.reds'), '// other')
        [System.IO.File]::WriteAllText((Join-Path $dstArch 'OtherMod.archive'), 'OTHER_ARCHIVE')
        [System.IO.File]::WriteAllText((Join-Path $dstArch 'TestMod_Old.archive'), 'STALE_ARCHIVE')
        [System.IO.File]::WriteAllText((Join-Path $dstCet 'db.sqlite3'), 'CET_DB')
        [System.IO.File]::WriteAllText((Join-Path $dstCet 'live_debug.txt'), 'CET_LOG')
        [System.IO.File]::WriteAllText((Join-Path $dstOtherCet 'init.lua'), '-- keep other cet')
        [System.IO.File]::WriteAllText((Join-Path $dstStale2076Dev 'init.lua'), '-- stale dev')

        $baseDepArgs = @('-SourceDir', $src, '-GameDir', $gd, '-ModFolderName', 'TestMod', '-CetModName', 'TestModDev', '-ArchivePrefix', 'TestMod', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot, '-SavedGamesDir', $sDir, '-CooldownSeconds', '0')

        # 9a. Refuse invalid -ModFolderName and -ArchivePrefix
        $rBad1 = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $src, '-GameDir', $gd, '-ModFolderName', '..\evil', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot, '-SavedGamesDir', $sDir, '-CooldownSeconds', '0')
        Assert-True ($rBad1.ExitCode -ne 0) 'Invalid ModFolderName must fail'

        $rBad2 = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $src, '-GameDir', $gd, '-ModFolderName', 'TestMod', '-ArchivePrefix', 'bad*prefix', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot, '-SavedGamesDir', $sDir, '-CooldownSeconds', '0')
        Assert-True ($rBad2.ExitCode -ne 0) 'Invalid ArchivePrefix must fail'
        Assert-True ([System.IO.File]::Exists((Join-Path $dstArch 'OtherMod.archive'))) 'OtherMod.archive untouched after invalid calls'

        # 9b. Refuse when MockCyberpunk2077.exe is running (exit 21)
        $mp = Start-Process -FilePath $MockExePath -ArgumentList '30000' -PassThru -WindowStyle Hidden
        [void]$TrackedProcs.Add($mp)
        Start-Sleep -Milliseconds 150
        try {
            $rRun = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $baseDepArgs
            Assert-Equal $rRun.ExitCode 21 'Deploy must fail with exit 21 while game is running'
        } finally {
            $mp.Kill()
            [void]$mp.WaitForExit(5000)
        }

        # 9c. Default deploy (zero *Dev CET dirs; preserves non-Edgerunners CET mods)
        $rDep1 = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $baseDepArgs
        Assert-Equal $rDep1.ExitCode 0 "Deploy 1 failed: $($rDep1.Stderr)"
        Assert-True ($rDep1.Stdout -match 'DEPLOY_OK') "Expected DEPLOY_OK, got: $($rDep1.Stdout)"
        Assert-True (-not [System.IO.File]::Exists((Join-Path $dstArch 'TestMod_Old.archive'))) 'Stale archive removed'
        Assert-True ([System.IO.File]::Exists((Join-Path $dstArch 'OtherMod.archive'))) 'OtherMod.archive preserved'
        Assert-True ([System.IO.File]::Exists((Join-Path $dstOtherScripts 'Keep.reds'))) 'OtherMod script preserved'
        Assert-True (-not [System.IO.Directory]::Exists($dstCet)) 'Default deploy must remove target *Dev CET dir'
        Assert-True (-not [System.IO.Directory]::Exists($dstStale2076Dev)) 'Default deploy must purge stale Edgerunners2076Dev dir'
        Assert-True ([System.IO.File]::Exists((Join-Path $dstOtherCet 'init.lua'))) 'Non-Edgerunners CET mod preserved'
        Assert-True ([System.IO.File]::Exists((Join-Path $gd '.cp_deployed_marker_TestMod.json'))) 'Per-mod marker written'

        # 9d. Second default deploy skips (0 copies)
        $rDep2 = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $baseDepArgs
        Assert-Equal $rDep2.ExitCode 0 'Deploy 2 failed'
        Assert-True ($rDep2.Stdout -match 'DEPLOY_SKIPPED.*copies=0') "Expected DEPLOY_SKIPPED copies=0, got: $($rDep2.Stdout)"

        # 9d2. -IncludeCetDevHarness invalidates marker, stages CET harness, then default deploy purges it again
        [System.IO.Directory]::CreateDirectory($dstStale2076Dev) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $dstStale2076Dev 'init.lua'), '-- sibling')
        $rDepInc = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList ($baseDepArgs + @('-IncludeCetDevHarness'))
        Assert-Equal $rDepInc.ExitCode 0 "IncludeCetDevHarness deploy failed: $($rDepInc.Stderr)"
        Assert-True ($rDepInc.Stdout -match 'DEPLOY_OK') "Expected DEPLOY_OK on -IncludeCetDevHarness toggle, got: $($rDepInc.Stdout)"
        Assert-True ([System.IO.File]::Exists((Join-Path $dstCet 'init.lua'))) 'CET init.lua staged with -IncludeCetDevHarness'
        Assert-True (-not [System.IO.Directory]::Exists($dstStale2076Dev)) 'Sibling Edgerunners2076Dev purged with -IncludeCetDevHarness'
        $rDepIncSkip = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList ($baseDepArgs + @('-IncludeCetDevHarness'))
        Assert-True ($rDepIncSkip.Stdout -match 'DEPLOY_SKIPPED') 'Second -IncludeCetDevHarness deploy should skip'
        $rDepOff = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $baseDepArgs
        Assert-Equal $rDepOff.ExitCode 0 'Default deploy after -IncludeCetDevHarness failed'
        Assert-True ($rDepOff.Stdout -match 'DEPLOY_OK') 'Toggling -IncludeCetDevHarness off must invalidate marker'
        Assert-True (-not [System.IO.Directory]::Exists($dstCet)) 'Toggling -IncludeCetDevHarness off must remove *Dev CET dir'

        # 9e. Script-only edit skips unchanged archive copy (mtime unchanged)
        $dstMainArch = Join-Path $dstArch 'TestMod.archive'
        $mtimeBefore = (New-Object System.IO.FileInfo($dstMainArch)).LastWriteTimeUtc.Ticks
        Start-Sleep -Milliseconds 100
        [System.IO.File]::WriteAllText((Join-Path $srcScripts 'Main.reds'), '// v2')
        $rDep3 = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $baseDepArgs
        Assert-Equal $rDep3.ExitCode 0 'Deploy 3 failed'
        $mtimeAfter = (New-Object System.IO.FileInfo($dstMainArch)).LastWriteTimeUtc.Ticks
        Assert-Equal $mtimeAfter $mtimeBefore 'Unchanged archive mtime must remain identical on script-only edit'

        # 9f. Deleting a deployed archive forces redeploy instead of DEPLOY_SKIPPED
        [System.IO.File]::Delete($dstMainArch)
        $rDep4 = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $baseDepArgs
        Assert-Equal $rDep4.ExitCode 0 'Deploy 4 after missing file failed'
        Assert-True ($rDep4.Stdout -match 'DEPLOY_OK') "Expected DEPLOY_OK after deleting deployed archive, got: $($rDep4.Stdout)"
        Assert-True ([System.IO.File]::Exists($dstMainArch)) 'Deleted archive restored by redeploy'

        # 9g. Canonical -IncompatibleModNames + -RemoveIncompatibleMods removes full *Dev dir
        if ($DeployHasRemoveIncompat) {
            $incScripts = Assert-InSandbox (Join-Path $gd 'r6\scripts\Edgerunners2079')
            $incCetDir  = Assert-InSandbox (Join-Path $gd 'bin\x64\plugins\cyber_engine_tweaks\mods\Edgerunners2079Dev')
            [System.IO.Directory]::CreateDirectory($incScripts) | Out-Null
            [System.IO.Directory]::CreateDirectory($incCetDir) | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $incScripts 'Main2079.reds'), '// 2079')
            [System.IO.File]::WriteAllText((Join-Path $incCetDir 'init.lua'), '-- 2079 init')
            [System.IO.File]::WriteAllText((Join-Path $incCetDir 'db.sqlite3'), 'INCOMPAT_DB')
            $incArgs = $baseDepArgs + @('-IncompatibleModNames', 'Edgerunners2079', '-DryRun')
            $rIncWarn = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $incArgs
            Assert-Equal $rIncWarn.ExitCode 0 'Warn-only deploy should succeed'
            Assert-True ($rIncWarn.Stderr -match 'INCOMPATIBLE_MOD_WARNING') 'Should emit INCOMPATIBLE_MOD_WARNING'
            Assert-True ([System.IO.Directory]::Exists($incScripts)) 'Incompatible files must remain without switch'
            $rIncRem = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList ($baseDepArgs + @('-IncompatibleModNames', 'Edgerunners2079', '-RemoveIncompatibleMods'))
            Assert-Equal $rIncRem.ExitCode 0 "RemoveIncompatibleMods failed: $($rIncRem.Stderr)"
            Assert-True (-not [System.IO.Directory]::Exists($incScripts)) 'Incompatible scripts removed with switch'
            Assert-True (-not [System.IO.Directory]::Exists($incCetDir)) 'Incompatible *Dev CET dir fully removed'
        }

        # 9g2. Optional r6/audioware/<ModFolderName> mirror: SHA-256 manifest, skip, stale pruning, -DryRun no-op
        $srcAudio  = Assert-InSandbox (Join-Path $src 'r6\audioware\TestMod')
        $srcAudioSub = Join-Path $srcAudio 'sfx'
        $dstAudio  = Join-Path $gd 'r6\audioware\TestMod'
        $dstAudioOther = Join-Path $gd 'r6\audioware\OtherAudioMod'
        [System.IO.Directory]::CreateDirectory($srcAudioSub) | Out-Null
        [System.IO.Directory]::CreateDirectory($dstAudioOther) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $srcAudio 'audios.yml'), "version: 1.0.0`nsfx:`n  horn: sfx/horn.ogg`n")
        [System.IO.File]::WriteAllText((Join-Path $srcAudioSub 'horn.ogg'), 'OGG_V1')
        [System.IO.File]::WriteAllText((Join-Path $dstAudioOther 'keep.ogg'), 'OTHER_AUDIO_KEEP')

        $rAw1 = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $baseDepArgs
        Assert-Equal $rAw1.ExitCode 0 "Audioware deploy 1 failed: $($rAw1.Stderr)"
        Assert-True ([System.IO.File]::Exists((Join-Path $dstAudio 'audios.yml'))) 'audios.yml mirrored to r6/audioware/TestMod'
        Assert-True ([System.IO.File]::Exists((Join-Path $dstAudio 'sfx\horn.ogg'))) 'sfx/horn.ogg mirrored to r6/audioware/TestMod'
        Assert-True ([System.IO.File]::Exists((Join-Path $dstAudioOther 'keep.ogg'))) 'Other mod under r6/audioware preserved'

        $rAwSkip = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $baseDepArgs
        Assert-True ($rAwSkip.Stdout -match 'DEPLOY_SKIPPED') 'Unchanged audioware payload must DEPLOY_SKIPPED'

        Start-Sleep -Milliseconds 80
        [System.IO.File]::WriteAllText((Join-Path $srcAudio 'audios.yml'), "version: 1.0.0`nsfx:`n  horn: sfx/horn.ogg`n  horn2: sfx/horn.ogg`n")
        $rAw2 = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $baseDepArgs
        Assert-True ($rAw2.Stdout -match 'DEPLOY_OK') 'audios.yml edit must invalidate marker content_sha256'

        $dstDryContentBefore = Get-Content -LiteralPath (Join-Path $dstAudio 'audios.yml') -Raw
        [System.IO.File]::WriteAllText((Join-Path $srcAudio 'audios.yml'), "version: 1.0.0`nsfx:`n  changed_only_in_dryrun: sfx/horn.ogg`n")
        $rAwDry = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList ($baseDepArgs + @('-DryRun'))
        Assert-Equal $rAwDry.ExitCode 0 'Audioware -DryRun must exit 0'
        Assert-Equal (Get-Content -LiteralPath (Join-Path $dstAudio 'audios.yml') -Raw) $dstDryContentBefore 'Audioware -DryRun must not write destination files'

        [System.IO.File]::WriteAllText((Join-Path $dstAudio 'stale_extra.ogg'), 'STALE_AUDIO')
        [System.IO.File]::Delete((Join-Path $dstAudio 'sfx\horn.ogg'))
        $rAw3 = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $baseDepArgs
        Assert-Equal $rAw3.ExitCode 0 "Audioware stale-prune deploy failed: $($rAw3.Stderr)"
        Assert-True (-not [System.IO.File]::Exists((Join-Path $dstAudio 'stale_extra.ogg'))) 'Stale file in r6/audioware/TestMod pruned by mirror'
        Assert-True ([System.IO.File]::Exists((Join-Path $dstAudio 'sfx\horn.ogg'))) 'Missing file in r6/audioware/TestMod restored by mirror'
        Assert-True ([System.IO.File]::Exists((Join-Path $dstAudioOther 'keep.ogg'))) 'Other r6/audioware mod still untouched after stale pruning'

        # 9g3. Absent source r6/audioware/<Mod> is a pure no-op for deploy
        $srcNoAw = Assert-InSandbox (Join-Path $SandboxRoot 't9_noaw_src')
        $gdNoAw = Assert-InSandbox (Join-Path $SandboxRoot 't9_noaw_gd')
        [System.IO.Directory]::CreateDirectory((Join-Path $srcNoAw 'r6\scripts\NoAwMod')) | Out-Null
        [System.IO.Directory]::CreateDirectory((Join-Path $gdNoAw 'r6\audioware\ExistingAudio')) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $gdNoAw 'r6\audioware\ExistingAudio\keep.ogg'), 'KEEP_EXISTING')
        $rNoAw = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $srcNoAw, '-GameDir', $gdNoAw, '-ModFolderName', 'NoAwMod', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot, '-SavedGamesDir', $sDir, '-CooldownSeconds', '0')
        Assert-Equal $rNoAw.ExitCode 0 "Absent-source deploy failed: $($rNoAw.Stderr)"
        Assert-True (-not [System.IO.Directory]::Exists((Join-Path $gdNoAw 'r6\audioware\NoAwMod'))) 'Absent source r6/audioware/<Mod> must not create destination folder'
        Assert-True ([System.IO.File]::Exists((Join-Path $gdNoAw 'r6\audioware\ExistingAudio\keep.ogg'))) 'Existing r6/audioware content untouched by absent-source deploy'

        # 9h. Repo-specific -Uninstall removes full *Dev CET dir and r6/audioware/<Mod>
        if ($DeployHasUninstall) {
            [System.IO.Directory]::CreateDirectory($dstCet) | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $dstCet 'db.sqlite3'), 'UNINSTALL_DB')
            $rUn = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-GameDir', $gd, '-ModFolderName', 'TestMod', '-CetModName', 'TestModDev', '-ArchivePrefix', 'TestMod', '-Uninstall', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot, '-SavedGamesDir', $sDir, '-CooldownSeconds', '0')
            Assert-Equal $rUn.ExitCode 0 "Uninstall failed: $($rUn.Stderr)"
            Assert-True ($rUn.Stdout -match 'UNINSTALL_OK') "Expected UNINSTALL_OK, got: $($rUn.Stdout)"
            Assert-True (-not [System.IO.Directory]::Exists((Join-Path $gd 'r6\scripts\TestMod'))) 'Mod scripts removed by -Uninstall'
            Assert-True (-not [System.IO.Directory]::Exists($dstCet)) 'Mod *Dev CET dir fully removed by -Uninstall'
            Assert-True ([System.IO.File]::Exists((Join-Path $dstArch 'OtherMod.archive'))) 'OtherMod.archive preserved by -Uninstall'
            Assert-True (-not [System.IO.Directory]::Exists($dstAudio)) 'r6/audioware/TestMod removed by -Uninstall'
            Assert-True ([System.IO.File]::Exists((Join-Path $dstAudioOther 'keep.ogg'))) 'Other r6/audioware mod preserved by -Uninstall'
        }
    }

    # -----------------------------------------------------------------------
    # Test 10: init_vanilla_cache.ps1
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 10: init_vanilla_cache.ps1' {
        $gd    = Assert-InSandbox (Join-Path $SandboxRoot 't10_gamedir')
        $cache = Assert-InSandbox (Join-Path $SandboxRoot 't10_cache')
        $exeDir = Assert-InSandbox (Join-Path $gd 'bin\x64')
        $sccDir = Assert-InSandbox (Join-Path $gd 'engine\tools')
        $r6Cache = Assert-InSandbox (Join-Path $gd 'r6\cache')
        foreach ($d in @($exeDir, $sccDir, $r6Cache)) { [System.IO.Directory]::CreateDirectory($d) | Out-Null }

        $exeF = Join-Path $exeDir 'Cyberpunk2077.exe'
        $sccF = Join-Path $sccDir 'scc_lib.dll'
        $plainF = Join-Path $r6Cache 'final.redscripts'
        $bkF    = Join-Path $r6Cache 'final.redscripts.bk'
        $modF   = Join-Path $r6Cache 'final.redscripts.modded'

        [System.IO.File]::WriteAllText($exeF, 'SYNTH_EXE_251')
        [System.IO.File]::WriteAllText($sccF, 'SYNTH_SCC_LIB')
        [System.IO.File]::WriteAllText($plainF, 'SYNTH_VANILLA_BUNDLE')
        [System.IO.File]::WriteAllText($modF, 'MODDED_BUNDLE_NEVER_COPY')

        $hExe = Get-FileSha256Upper $exeF
        $hScc = Get-FileSha256Upper $sccF
        $hVan = Get-FileSha256Upper $plainF

        # 10a. Without .bk, accepts unmodified final.redscripts matching explicit expected hash
        $r1 = Invoke-PsSync -ScriptPath $InitCachePs1 -ArgList @('-GameDir', $gd, '-CacheDir', $cache, '-AllowCustomHashes', '-ExpectedGameExeSha256', $hExe, '-ExpectedSccLibSha256', $hScc, '-ExpectedFinalRedscriptsSha256', $hVan)
        Assert-Equal $r1.ExitCode 0 "init 1 failed: $($r1.Stderr)"
        $v1 = Get-Content -LiteralPath (Join-Path $cache 'version.json') -Raw | ConvertFrom-Json
        Assert-Equal $v1.source_name 'final.redscripts' 'source_name should be final.redscripts'
        Assert-True ([System.IO.File]::Exists((Join-Path $cache 'final.redscripts.bk'))) 'Cached bundle must be named final.redscripts.bk'

        # 10b. With .bk present, prefers .bk and overwrites read-only cache cleanly
        [System.IO.File]::WriteAllText($bkF, 'SYNTH_VANILLA_BUNDLE')
        $r2 = Invoke-PsSync -ScriptPath $InitCachePs1 -ArgList @('-GameDir', $gd, '-CacheDir', $cache, '-AllowCustomHashes', '-ExpectedGameExeSha256', $hExe, '-ExpectedSccLibSha256', $hScc, '-ExpectedFinalRedscriptsSha256', $hVan)
        Assert-Equal $r2.ExitCode 0 "re-init over read-only cache failed: $($r2.Stderr)"
        $v2 = Get-Content -LiteralPath (Join-Path $cache 'version.json') -Raw | ConvertFrom-Json
        Assert-Equal $v2.source_name 'final.redscripts.bk' 'source_name should prefer final.redscripts.bk'

        # 10c. Refuses mismatched final.redscripts
        [System.IO.File]::Delete($bkF)
        [System.IO.File]::WriteAllText($plainF, 'TAMPERED_SOURCE_BUNDLE')
        $rBad = Invoke-PsSync -ScriptPath $InitCachePs1 -ArgList @('-GameDir', $gd, '-CacheDir', $cache, '-AllowCustomHashes', '-ExpectedGameExeSha256', $hExe, '-ExpectedSccLibSha256', $hScc, '-ExpectedFinalRedscriptsSha256', $hVan)
        Assert-True ($rBad.ExitCode -ne 0) 'Mismatched final.redscripts must be refused'

        # 10d. -VerifyOnly passes on valid cache and fails on tampered cache
        $rV1 = Invoke-PsSync -ScriptPath $InitCachePs1 -ArgList @('-CacheDir', $cache, '-VerifyOnly')
        Assert-Equal $rV1.ExitCode 0 'VerifyOnly must pass on valid cache'

        $cachedBundle = Join-Path $cache 'final.redscripts.bk'
        $fi = New-Object System.IO.FileInfo($cachedBundle)
        $fi.IsReadOnly = $false
        [System.IO.File]::WriteAllText($cachedBundle, 'TAMPERED_CACHE')
        $rV2 = Invoke-PsSync -ScriptPath $InitCachePs1 -ArgList @('-CacheDir', $cache, '-VerifyOnly')
        Assert-True ($rV2.ExitCode -ne 0) 'VerifyOnly must fail on tampered cache'
    }

    # -----------------------------------------------------------------------
    # Test 11: NUL stdin anti-hang, -CommandBase64 flag isolation, deploy fail-fast
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 11: NUL stdin anti-hang, -CommandBase64, deploy fail-fast' {
        $wt11 = Assert-InSandbox (Join-Path $SandboxRoot 't11_wt')
        $br11 = Assert-InSandbox (Join-Path $SandboxRoot 't11_broker')
        $gd11 = Assert-InSandbox (Join-Path $SandboxRoot 't11_gamedir')
        $sd11 = Assert-InSandbox (Join-Path $SandboxRoot 't11_saves')
        foreach ($d in @($wt11, $br11, $gd11, $sd11)) { [System.IO.Directory]::CreateDirectory($d) | Out-Null }

        # 11a. Interactive Read-Host inside cp_lock.ps1 run must complete < 5s (hStdInput bound to NUL)
        $nulTokens = @('powershell.exe', '-NoProfile', '-Command', "Read-Host 'prompt'; exit 0")
        $nulB64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $nulTokens -Compress)))
        $swNul = [System.Diagnostics.Stopwatch]::StartNew()
        $rNul = Invoke-PsSync -ScriptPath $CpLockPs1 -ArgList @(
            'run', '-LockProfile', 'offline_verify', '-Worktree', $wt11, '-BrokerRoot', $br11,
            '-AcquireTimeoutSeconds', '10', '-MaxRunSeconds', '10',
            '-CommandBase64', $nulB64
        )
        $swNul.Stop()
        Assert-Equal $rNul.ExitCode 0 "NUL stdin Read-Host failed: $($rNul.Stderr)"
        Assert-True ($swNul.Elapsed.TotalSeconds -lt 5.0) ("Read-Host under cp_lock.ps1 took too long ({0:N2}s >= 5s)" -f $swNul.Elapsed.TotalSeconds)

        # 11b. -CommandBase64 passes duplicate -GameDir / -SavedGamesDir flags with zero ParameterAlreadyBound
        $echoScript = Join-Path $wt11 'echo_args.ps1'
        [System.IO.File]::WriteAllText($echoScript, "param([string]`$GameDir='', [string]`$SavedGamesDir='')`nWrite-Output (`"G=`$GameDir|S=`$SavedGamesDir`")`nexit 0`n")
        $childTokens = @('powershell.exe', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $echoScript, '-GameDir', 'C:\Fake Game Dir', '-SavedGamesDir', 'C:\Fake Saves')
        $childJson = ConvertTo-Json -InputObject $childTokens -Compress
        $childB64  = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($childJson))
        $rB64 = Invoke-PsSync -ScriptPath $CpLockPs1 -ArgList @(
            'run', '-LockProfile', 'offline_verify', '-Worktree', $wt11, '-BrokerRoot', $br11,
            '-GameDir', $gd11, '-SavedGamesDir', $sd11,
            '-AcquireTimeoutSeconds', '10', '-MaxRunSeconds', '15',
            '-CommandBase64', $childB64
        )
        Assert-Equal $rB64.ExitCode 0 "-CommandBase64 failed: $($rB64.Stderr)"
        Assert-True ($rB64.Stdout -match 'G=C:\\Fake Game Dir\|S=C:\\Fake Saves') "Expected exact child args, got: $($rB64.Stdout)"

        # 11c. deploy_to_gamedir.ps1 with omitted -GameDir fails fast (non-zero, no interactive prompt)
        $swDep = [System.Diagnostics.Stopwatch]::StartNew()
        $rNoGd = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-DryRun', '-GameProcessName', $MockProcName, '-BrokerRoot', $br11, '-SavedGamesDir', $sd11, '-CooldownSeconds', '0')
        $swDep.Stop()
        Assert-True ($rNoGd.ExitCode -ne 0) 'deploy_to_gamedir.ps1 must fail fast when -GameDir is omitted'
        Assert-True ($swDep.Elapsed.TotalSeconds -lt 5.0) ("deploy_to_gamedir.ps1 stalled on missing -GameDir ({0:N2}s)" -f $swDep.Elapsed.TotalSeconds)

        # 11d. canonical deploy_to_gamedir.ps1 fails fast when -SourceDir or -ModFolderName is omitted
        $rNoSrc = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-GameDir', $gd11, '-ModFolderName', 'TestMod', '-DryRun', '-GameProcessName', $MockProcName, '-BrokerRoot', $br11, '-SavedGamesDir', $sd11, '-CooldownSeconds', '0')
        Assert-True ($rNoSrc.ExitCode -ne 0) 'Canonical deploy_to_gamedir.ps1 must fail fast when -SourceDir is omitted'
        $rNoMod = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $wt11, '-GameDir', $gd11, '-DryRun', '-GameProcessName', $MockProcName, '-BrokerRoot', $br11, '-SavedGamesDir', $sd11, '-CooldownSeconds', '0')
        Assert-True ($rNoMod.ExitCode -ne 0) 'Canonical deploy_to_gamedir.ps1 must fail fast when -ModFolderName is omitted'
    }

    # -----------------------------------------------------------------------
    # Test 12: reconcile locking, nested run skip-reconcile, IOCP drain, deploy stale-file detection
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 12: reconcile lock, nested skip-reconcile, IOCP drain, deploy stale check' {
        $wt12 = Assert-InSandbox (Join-Path $SandboxRoot 't12_wt')
        $br12 = Assert-InSandbox (Join-Path $SandboxRoot 't12_broker')
        $src12 = Assert-InSandbox (Join-Path $SandboxRoot 't12_src')
        $gd12 = Assert-InSandbox (Join-Path $SandboxRoot 't12_gd')
        $sd12 = Assert-InSandbox (Join-Path $SandboxRoot 't12_saves')
        foreach ($d in @($wt12, $br12, $src12, $gd12, $sd12, (Join-Path $src12 'r6\scripts\TestMod'))) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }

        # 12a. reconcile must fail closed (exit 22) when target lock is held
        $holder = Start-TrackedPs -ArgList @(
            '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1,
            'hold', '-LockProfile', 'offline_verify', '-Worktree', $wt12, '-BrokerRoot', $br12, '-PollMs', '50'
        ) -RedirectStdout
        try {
            $leaseLine = $holder.StandardOutput.ReadLine()
            Assert-Equal $leaseLine 'LEASE_ACQUIRED' 'Holder did not acquire lease for Test 12a'
            $rRecBlocked = Invoke-PsSync -ScriptPath $CpLockPs1 -ArgList @(
                'reconcile', '-LockProfile', 'offline_verify', '-Worktree', $wt12, '-BrokerRoot', $br12,
                '-AcquireTimeoutSeconds', '1', '-PollMs', '50'
            )
            Assert-Equal $rRecBlocked.ExitCode 22 "reconcile should exit 22 while lock is held, got $($rRecBlocked.ExitCode)"
        } finally {
            if ($null -ne $holder -and -not $holder.HasExited) {
                try { $holder.Kill() } catch {}
                try { [void]$holder.WaitForExit(3000) } catch {}
            }
        }

        # 12b. nested run inside active parent lease skips Invoke-PreAcquireReconcile
        $nestedCmd = @('powershell.exe', '-NoProfile', '-NonInteractive', '-Command', 'Write-Output NESTED_OK; exit 0')
        $nestedB64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $nestedCmd -Compress)))
        $outerCmd = @(
            'powershell.exe', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1,
            'run', '-LockProfile', 'offline_verify', '-Worktree', $wt12, '-BrokerRoot', $br12,
            '-CommandBase64', $nestedB64
        )
        $outerB64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $outerCmd -Compress)))
        $rNest = Invoke-PsSync -ScriptPath $CpLockPs1 -ArgList @(
            'run', '-LockProfile', 'offline_verify', '-Worktree', $wt12, '-BrokerRoot', $br12,
            '-AcquireTimeoutSeconds', '10', '-MaxRunSeconds', '15',
            '-CommandBase64', $outerB64
        )
        Assert-Equal $rNest.ExitCode 0 "Nested run failed: $($rNest.Stderr)"
        Assert-True ($rNest.Stdout -match 'NESTED_OK') "Expected NESTED_OK from nested run, got: $($rNest.Stdout)"

        # 12c. IOCP grandchild drain: child spawns short-lived grandchild and exits immediately -> cp_lock exits cleanly
        $gcTokens = @('powershell.exe', '-NoProfile', '-NonInteractive', '-Command', "Start-Process -FilePath cmd.exe -ArgumentList '/c ping -n 2 127.0.0.1 >nul' -WindowStyle Hidden; Write-Output PARENT_DONE; exit 0")
        $gcB64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $gcTokens -Compress)))
        $rGc = Invoke-PsSync -ScriptPath $CpLockPs1 -ArgList @(
            'run', '-LockProfile', 'offline_verify', '-Worktree', $wt12, '-BrokerRoot', $br12,
            '-AcquireTimeoutSeconds', '10', '-MaxRunSeconds', '15',
            '-CommandBase64', $gcB64
        )
        Assert-Equal $rGc.ExitCode 0 "IOCP grandchild drain test failed: $($rGc.Stderr)"
        Assert-True ($rGc.Stdout -match 'PARENT_DONE') 'Expected PARENT_DONE from IOCP test'

        # 12d. deploy_to_gamedir.ps1 detects stale extra script file and redeploys instead of DEPLOY_SKIPPED
        [System.IO.File]::WriteAllText((Join-Path $src12 'r6\scripts\TestMod\Core.reds'), '// core')
        $dep12Args = @('-SourceDir', $src12, '-GameDir', $gd12, '-ModFolderName', 'TestMod', '-CetModName', 'TestModDev', '-ArchivePrefix', 'TestMod', '-GameProcessName', $MockProcName, '-BrokerRoot', $br12, '-SavedGamesDir', $sd12, '-CooldownSeconds', '0')
        $rD1 = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $dep12Args
        Assert-Equal $rD1.ExitCode 0 "t12 deploy 1 failed: $($rD1.Stderr)"
        $staleFile = Join-Path $gd12 'r6\scripts\TestMod\StaleExtra.reds'
        [System.IO.File]::WriteAllText($staleFile, '// stale')
        $rD2 = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList $dep12Args
        Assert-Equal $rD2.ExitCode 0 "t12 deploy 2 failed: $($rD2.Stderr)"
        Assert-True ($rD2.Stdout -match 'DEPLOY_OK') "Expected DEPLOY_OK when stale file present, got: $($rD2.Stdout)"
        Assert-True (-not [System.IO.File]::Exists($staleFile)) 'Stale extra script must be removed by robocopy /MIR'
    }

    # -----------------------------------------------------------------------
    # Test 13: Option 1 Autodetect, Profile Matrix, Spin-Loop Bailout & Cooldown
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 13: Option 1 Autodetect, Profile Matrix & Cooldown' {
        $bRootIdle = Assert-InSandbox (Join-Path $SandboxRoot 't13_broker_idle')
        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't13_broker')
        $wt1   = Assert-InSandbox (Join-Path $SandboxRoot 't13_wt1')
        $wt2   = Assert-InSandbox (Join-Path $SandboxRoot 't13_wt2')
        $gDir  = Assert-InSandbox (Join-Path $SandboxRoot 't13_gd')
        $sDir  = Assert-InSandbox (Join-Path $SandboxRoot 't13_saves')
        foreach ($d in @($wt1, $wt2, $gDir, $sDir)) { [System.IO.Directory]::CreateDirectory($d) | Out-Null }

        # 13a. status on idle non-existent broker is strictly side-effect-free
        $rIdle = Invoke-CpLockSync -ArgList @('status', '-BrokerRoot', $bRootIdle, '-GameProcessName', $MockProcName, '-SavedGamesDir', $sDir, '-Json')
        Assert-Equal $rIdle.ExitCode 0 'Idle status should succeed'
        Assert-True (-not [System.IO.Directory]::Exists($bRootIdle)) 'status must not create BrokerRoot when no unmanaged game is active'
        $idleObj = $rIdle.Stdout | ConvertFrom-Json
        Assert-Equal $idleObj.unmanaged_game_running $false 'Idle status unmanaged_game_running must be false'
        Assert-Equal $idleObj.human_cooldown_active $false 'Idle status human_cooldown_active must be false'

        # 13b. Unmanaged mock game blocks gitl_live_test, blender_mcp_session, tts_gpu_gen pre-queue (0 tickets),
        #      while CPU-only offline_verify and blender_headless_cpu still succeed (0).
        $mockProc = Start-Process -FilePath $MockExePath -ArgumentList '30000' -PassThru -WindowStyle Hidden
        [void]$TrackedProcs.Add($mockProc)
        Start-Sleep -Milliseconds 150
        try {
            foreach ($prof in @('gitl_live_test', 'blender_mcp_session', 'tts_gpu_gen')) {
                $rBlk = Invoke-CpLockSync -ArgList @('run', '-LockProfile', $prof, '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gDir, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '5', '-Skip', 'Reconcile,Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
                Assert-Equal $rBlk.ExitCode 21 "Profile $prof must exit 21 when unmanaged game is running (even with -Skip Reconcile)"
            }
            $qDirCheck = Join-Path $bRoot 'queue'
            $anyTickets = @()
            if ([System.IO.Directory]::Exists($qDirCheck)) {
                $anyTickets = @(Get-ChildItem -LiteralPath $qDirCheck -Filter '*.ticket' -File -Recurse -ErrorAction SilentlyContinue)
            }
            Assert-Equal $anyTickets.Count 0 'Blocked profiles must exit 21 BEFORE creating queue tickets'

            foreach ($cpuProf in @('offline_verify', 'blender_headless_cpu')) {
                $rCpu = Invoke-CpLockSync -ArgList @('run', '-LockProfile', $cpuProf, '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '5', '-Command', 'cmd.exe', '/c', 'echo', 'CPU_OK')
                Assert-Equal $rCpu.ExitCode 0 "CPU-only profile $cpuProf must succeed while unmanaged game runs: $($rCpu.Stderr)"
            }

            $rStLive = Invoke-CpLockSync -ArgList @('status', '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-SavedGamesDir', $sDir, '-CooldownSeconds', '2', '-Json')
            $stLiveObj = $rStLive.Stdout | ConvertFrom-Json
            Assert-Equal $stLiveObj.unmanaged_game_running $true 'status must report unmanaged_game_running=true'
            Assert-True (@($stLiveObj.unmanaged_game_pids) -contains $mockProc.Id) 'status must include unmanaged PID'
        } finally {
            if (-not $mockProc.HasExited) {
                $mockProc.Kill()
                [void]$mockProc.WaitForExit(5000)
            }
        }

        # 13c. Post-exit cooldown active immediately after unmanaged game exits -> exit 21, then unblocks after expiry
        $rStCool = Invoke-CpLockSync -ArgList @('status', '-BrokerRoot', $bRoot, '-GameProcessName', $MockProcName, '-SavedGamesDir', $sDir, '-CooldownSeconds', '2', '-Json')
        $stCoolObj = $rStCool.Stdout | ConvertFrom-Json
        Assert-Equal $stCoolObj.unmanaged_game_running $false 'unmanaged_game_running should be false after exit'
        Assert-Equal $stCoolObj.human_cooldown_active $true 'human_cooldown_active should be true immediately after exit'

        $rCoolBlk = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $rCoolBlk.ExitCode 21 'Post-exit cooldown must block tts_gpu_gen with exit 21'

        Start-Sleep -Milliseconds 2300
        $rAfterCool = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'UNBLOCKED')
        Assert-Equal $rAfterCool.ExitCode 0 "Cooldown expiry should unblock tts_gpu_gen: $($rAfterCool.Stderr)"

        # 13d. Mid-wait FIFO spin-loop bailout when unmanaged game launches while waiter is queued
        $pHold = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1, 'hold', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '15', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog') -RedirectStdout
        Assert-Equal ($pHold.StandardOutput.ReadLine()) 'LEASE_ACQUIRED' 'Holder acquired for spin-loop test'
        $pWait = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CpLockPs1, 'run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt2, '-BrokerRoot', $bRoot, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '20', '-PollMs', '50', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        $mockMid = $null
        try {
            $gpuQDir = Join-Path (Join-Path $bRoot 'queue') 'gpu_exclusive'
            $qSw = [System.Diagnostics.Stopwatch]::StartNew()
            $queued = $false
            while ($qSw.Elapsed.TotalSeconds -lt 10) {
                if ([System.IO.Directory]::Exists($gpuQDir) -and @([System.IO.Directory]::GetFiles($gpuQDir, '*.ticket')).Count -ge 1) {
                    $queued = $true
                    break
                }
                Start-Sleep -Milliseconds 50
            }
            Assert-True $queued 'Waiter must enqueue ticket on gpu_exclusive'

            $mockMid = Start-Process -FilePath $MockExePath -ArgumentList '15000' -PassThru -WindowStyle Hidden
            [void]$TrackedProcs.Add($mockMid)

            Assert-True ($pWait.WaitForExit(10000)) 'Queued waiter must bail out promptly when human launches game'
            Assert-Equal $pWait.ExitCode 21 'Queued waiter must exit 21 on mid-wait human launch'
            Assert-Equal @([System.IO.Directory]::GetFiles($gpuQDir, '*.ticket')).Count 0 'Bailed waiter must clean up its ticket'
        } finally {
            if ($null -ne $mockMid -and -not $mockMid.HasExited) {
                try { $mockMid.Kill(); [void]$mockMid.WaitForExit(3000) } catch {}
            }
            if (-not $pHold.HasExited) {
                try { $pHold.Kill(); [void]$pHold.WaitForExit(3000) } catch {}
            }
        }
    }

    # -----------------------------------------------------------------------
    # Test 14: Zero-Daemon Fallback & deploy_to_gamedir.ps1 Broker Guards
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 14: Zero-Daemon Fallback & deploy_to_gamedir.ps1 Guards' {
        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't14_broker')
        $wt1   = Assert-InSandbox (Join-Path $SandboxRoot 't14_wt1')
        $src   = Assert-InSandbox (Join-Path $SandboxRoot 't14_src')
        $gd    = Assert-InSandbox (Join-Path $SandboxRoot 't14_gd')
        $sDir  = Assert-InSandbox (Join-Path $SandboxRoot 't14_saves')
        $steamUd = Assert-InSandbox (Join-Path $SandboxRoot 't14_steam_userdata')
        $vdfDir = Assert-InSandbox (Join-Path $steamUd '999999\1091500')
        $srcScripts = Assert-InSandbox (Join-Path $src 'r6\scripts\TestMod')
        $man0Dir = Assert-InSandbox (Join-Path $sDir 'ManualSave-0')
        foreach ($d in @($bRoot, $wt1, $src, $gd, $sDir, $vdfDir, $srcScripts, $man0Dir)) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }
        [System.IO.File]::WriteAllText((Join-Path $srcScripts 'Main.reds'), '// test')

        # 14a. Unobserved ManualSave-0 write within cooldown blocks gitl_live_test AND deploy_to_gamedir.ps1 (exit 21)
        [System.IO.File]::WriteAllText((Join-Path $man0Dir 'sav.dat'), 'HUMAN_SAVE_NOW')
        $rFbLock = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gd, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $rFbLock.ExitCode 21 'Unobserved non-staged save write within cooldown must block gitl_live_test (exit 21)'

        $rFbDep = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $src, '-GameDir', $gd, '-ModFolderName', 'TestMod', '-CetModName', 'TestModDev', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot, '-SavedGamesDir', $sDir, '-CooldownSeconds', '2', '-DryRun')
        Assert-Equal $rFbDep.ExitCode 21 'Unobserved non-staged save write within cooldown must block deploy_to_gamedir.ps1 (exit 21)'

        Start-Sleep -Milliseconds 2300
        $rAfterFb = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gd, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'OK')
        Assert-Equal $rAfterFb.ExitCode 0 "Should unblock after save-mtime cooldown expires: $($rAfterFb.Stderr)"

        # 14b. Unobserved remotecache.vdf write within cooldown blocks gitl_live_test (exit 21)
        $bRoot2 = Assert-InSandbox (Join-Path $SandboxRoot 't14_broker2')
        $sDir2  = Assert-InSandbox (Join-Path $SandboxRoot 't14_saves2')
        [System.IO.Directory]::CreateDirectory($sDir2) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $vdfDir 'remotecache.vdf'), 'VDF_UPDATE_NOW')
        $rVdf = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot2, '-GameDir', $gd, '-SavedGamesDir', $sDir2, '-SteamUserdataDir', $steamUd, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $rVdf.ExitCode 21 'Recent remotecache.vdf mtime must trigger zero-daemon cooldown (exit 21)'

        # 14c. Save write within last_managed_exit.json settle window does NOT false-positive
        $bRoot3 = Assert-InSandbox (Join-Path $SandboxRoot 't14_broker3')
        $stDir3 = Assert-InSandbox (Join-Path $bRoot3 'state')
        $sDir3  = Assert-InSandbox (Join-Path $SandboxRoot 't14_saves3')
        $auto3  = Assert-InSandbox (Join-Path $sDir3 'AutoSave-0')
        foreach ($d in @($stDir3, $auto3)) { [System.IO.Directory]::CreateDirectory($d) | Out-Null }
        $nowT = [DateTime]::UtcNow.Ticks
        $lmeJson = ([ordered]@{
            schemaVersion           = 1
            pid                     = 12345
            start_time_utc_ticks    = 111
            run_id                  = 'managed_prev'
            exit_utc_ticks          = $nowT
            saves_settled_utc_ticks = $nowT
        } | ConvertTo-Json)
        [System.IO.File]::WriteAllText((Join-Path $stDir3 'last_managed_exit.json'), $lmeJson)
        [System.IO.File]::WriteAllText((Join-Path $auto3 'sav.dat'), 'SETTLED_MANAGED_SAVE')

        $rNoFp = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot3, '-GameDir', $gd, '-SavedGamesDir', $sDir3, '-GameProcessName', $MockProcName, '-CooldownSeconds', '10', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO_FP_OK')
        Assert-Equal $rNoFp.ExitCode 0 "Writes within last_managed_exit settle window must not false-positive: $($rNoFp.Stderr)"

        $rDepNoFp = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $src, '-GameDir', $gd, '-ModFolderName', 'TestMod', '-CetModName', 'TestModDev', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot3, '-SavedGamesDir', $sDir3, '-CooldownSeconds', '10', '-DryRun')
        Assert-Equal $rDepNoFp.ExitCode 0 "deploy_to_gamedir.ps1 must not false-positive within last_managed_exit settle window: $($rDepNoFp.Stderr)"

        # 14d. HUMAN_PAUSE blocks deploy_to_gamedir.ps1 with exit 20
        $rP = Invoke-CpLockSync -ArgList @('pause', '-BrokerRoot', $bRoot3, '-Reason', 'DeployPauseTest')
        Assert-Equal $rP.ExitCode 0 'pause failed'
        $rDepPause = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $src, '-GameDir', $gd, '-ModFolderName', 'TestMod', '-CetModName', 'TestModDev', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot3, '-SavedGamesDir', $sDir3, '-CooldownSeconds', '0', '-DryRun')
        Assert-Equal $rDepPause.ExitCode 20 'HUMAN_PAUSE must block deploy_to_gamedir.ps1 with exit 20'
    }

    # -----------------------------------------------------------------------
    # Test 15: Human-Save Guard on Orphaned active_save_journal.json
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 15: Human-Save Guard on Orphaned Save Journal' {
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem

        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't15_broker')
        $stDir = Assert-InSandbox (Join-Path $bRoot 'state')
        $jDir  = Assert-InSandbox (Join-Path $bRoot 'saves')
        $wt1   = Assert-InSandbox (Join-Path $SandboxRoot 't15_wt1')
        $gd    = Assert-InSandbox (Join-Path $SandboxRoot 't15_gd')
        $sDir  = Assert-InSandbox (Join-Path $SandboxRoot 't15_saves')
        $auto0 = Assert-InSandbox (Join-Path $sDir 'AutoSave-0')
        $auto1 = Assert-InSandbox (Join-Path $sDir 'AutoSave-1')
        $ponr0 = Assert-InSandbox (Join-Path $sDir 'PointOfNoReturnSave-0')
        $man901 = Assert-InSandbox (Join-Path $sDir 'ManualSave-901')
        foreach ($d in @($stDir, $jDir, $wt1, $gd, $sDir, $auto0, $auto1, $ponr0, $man901)) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }

        $bakZip = Assert-InSandbox (Join-Path $jDir 'backup.zip')
        $za = [System.IO.Compression.ZipFile]::Open($bakZip, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $ent = $za.CreateEntry('AutoSave-0/sav.dat')
            $sw = New-Object System.IO.StreamWriter($ent.Open())
            $sw.Write('OLD_BACKUP_BYTES')
            $sw.Dispose()
        } finally { $za.Dispose() }

        $tRunStart  = [DateTime]::UtcNow.AddMinutes(-30)
        $tRunMaxEnd = [DateTime]::UtcNow.AddMinutes(-15)
        $tHumanPlay = [DateTime]::UtcNow.AddMinutes(-5)

        $humanAuto0 = 'HUMAN_NEW_AUTOSAVE_0'
        $humanAuto1 = 'HUMAN_NEW_AUTOSAVE_1'
        $humanPonr0 = 'HUMAN_NEW_PONR_0'
        [System.IO.File]::WriteAllText((Join-Path $auto0 'sav.dat'), $humanAuto0)
        [System.IO.File]::WriteAllText((Join-Path $auto1 'sav.dat'), $humanAuto1)
        [System.IO.File]::WriteAllText((Join-Path $ponr0 'sav.dat'), $humanPonr0)
        [System.IO.File]::WriteAllText((Join-Path $man901 'sav.dat'), 'STAGED_SLOT')
        foreach ($f in @((Join-Path $auto0 'sav.dat'), (Join-Path $auto1 'sav.dat'), (Join-Path $ponr0 'sav.dat'))) {
            [System.IO.File]::SetLastWriteTimeUtc($f, $tRunStart.AddMinutes(1))
        }
        foreach ($d in @($auto0, $auto1, $ponr0)) {
            [System.IO.Directory]::SetLastWriteTimeUtc($d, $tRunStart.AddMinutes(1))
        }

        $jPath = Assert-InSandbox (Join-Path $jDir 'active_save_journal.json')
        $journalJson = ([ordered]@{
            schemaVersion = 1
            runId = 'orphan_r1'
            savedGamesDir = $sDir
            stagedSlotName = 'ManualSave-901'
            stagedSlotDir = $man901
            preExistingVolatileSaves = @('AutoSave-0')
            backupZipPath = $bakZip
            runStartUtcTicks = $tRunStart.Ticks
            runMaxEndUtcTicks = $tRunMaxEnd.Ticks
        } | ConvertTo-Json)
        [System.IO.File]::WriteAllText($jPath, $journalJson)

        # 15a. Intervening human_activity.json -> exit 23 (HUMAN_SAVE_GUARD), human saves & journal untouched
        $haPath = Assert-InSandbox (Join-Path $stDir 'human_activity.json')
        $haJson = ([ordered]@{
            schemaVersion = 1
            last_seen_unmanaged_pid = 4321
            last_seen_unmanaged_start_ticks = 999
            last_seen_unmanaged_utc_ticks = $tHumanPlay.Ticks
            last_seen_unmanaged_utc = $tHumanPlay.ToString('o')
            cooldown_until_utc_ticks = $tHumanPlay.Ticks
            last_source = 'process'
        } | ConvertTo-Json)
        [System.IO.File]::WriteAllText($haPath, $haJson)

        $r15a = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gd, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $r15a.ExitCode 23 '15a: intervening human_activity.json must fail closed (exit 23)'
        Assert-True ($r15a.Stderr -match 'HUMAN_SAVE_GUARD') "15a: expected HUMAN_SAVE_GUARD diagnostic, got: $($r15a.Stderr)"
        Assert-Equal (Get-Content -LiteralPath (Join-Path $auto0 'sav.dat') -Raw) $humanAuto0 '15a: AutoSave-0 preserved'
        Assert-True ([System.IO.Directory]::Exists($auto1)) '15a: AutoSave-1 preserved'
        Assert-True ([System.IO.File]::Exists($jPath)) '15a: journal preserved'
        Assert-True ([System.IO.File]::Exists($bakZip)) '15a: backupZip preserved'

        # 15b. Post-run ManualSave-0 (no human_activity.json) -> exit 23 (HUMAN_SAVE_GUARD)
        [System.IO.File]::Delete($haPath)
        $man0 = Assert-InSandbox (Join-Path $sDir 'ManualSave-0')
        [System.IO.Directory]::CreateDirectory($man0) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $man0 'sav.dat'), 'HUMAN_MANUAL_SAVE')
        [System.IO.File]::SetLastWriteTimeUtc((Join-Path $man0 'sav.dat'), $tHumanPlay)
        [System.IO.Directory]::SetLastWriteTimeUtc($man0, $tHumanPlay)

        $r15b = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gd, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $r15b.ExitCode 23 '15b: post-run ManualSave-0 must fail closed (exit 23)'
        Assert-True ($r15b.Stderr -match 'HUMAN_SAVE_GUARD') '15b: expected HUMAN_SAVE_GUARD diagnostic'
        Assert-Equal (Get-Content -LiteralPath (Join-Path $auto0 'sav.dat') -Raw) $humanAuto0 '15b: AutoSave-0 preserved'
        Assert-True ([System.IO.Directory]::Exists($auto1)) '15b: AutoSave-1 preserved'

        # 15c. Post-runMaxEndUtcTicks PointOfNoReturnSave-0 -> exit 23 (HUMAN_SAVE_GUARD)
        Remove-Item -LiteralPath $man0 -Recurse -Force
        [System.IO.File]::SetLastWriteTimeUtc((Join-Path $ponr0 'sav.dat'), $tHumanPlay)
        $r15c = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gd, '-SavedGamesDir', $sDir, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $r15c.ExitCode 23 '15c: post-runMaxEndUtcTicks volatile save must fail closed (exit 23)'
        Assert-True ($r15c.Stderr -match 'HUMAN_SAVE_GUARD') '15c: expected HUMAN_SAVE_GUARD diagnostic'
        Assert-Equal (Get-Content -LiteralPath (Join-Path $ponr0 'sav.dat') -Raw) $humanPonr0 '15c: PointOfNoReturnSave-0 preserved'
        Assert-Equal (Get-Content -LiteralPath (Join-Path $auto0 'sav.dat') -Raw) $humanAuto0 '15c: AutoSave-0 preserved'
    }

    # -----------------------------------------------------------------------
    # Test 16: Sibling Repo Typed Shims (H3 workspace hash parity & C1 param merge)
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 16: Sibling Repo Typed Shims (H3 & C1)' {
        $parentRoot = Split-Path -Parent (Split-Path -Parent $ToolsDir)
        $bRoot16 = Assert-InSandbox (Join-Path $SandboxRoot 't16_broker')
        $wt16    = Assert-InSandbox (Join-Path $SandboxRoot 't16_wt')
        $src16   = Assert-InSandbox (Join-Path $SandboxRoot 't16_src')
        $gd16    = Assert-InSandbox (Join-Path $SandboxRoot 't16_gd')
        $sd16    = Assert-InSandbox (Join-Path $SandboxRoot 't16_saves')
        foreach ($d in @($bRoot16, $wt16, $src16, $gd16, $sd16, (Join-Path $src16 'r6\scripts\Edgerunners2078'))) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }
        [System.IO.File]::WriteAllText((Join-Path $src16 'r6\scripts\Edgerunners2078\ShimTest.reds'), '// shim')

        # 16a. cp_lock.ps1 shim workspace:<hash> parity (H3) + -CommandBase64 + exit code passthrough
        $cb2078LockShim = Join-Path $parentRoot 'cb2078\tools\cp_lock.ps1'
        if ([System.IO.File]::Exists($cb2078LockShim)) {
            $printHeldTokens = @('powershell.exe', '-NoProfile', '-NonInteractive', '-Command', 'Write-Output ("HELD=" + $env:CP_LOCK_HELD_RESOURCES); exit 7')
            $printHeldB64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $printHeldTokens -Compress)))

            $rCanon = Invoke-PsSync -ScriptPath $CpLockPs1 -ArgList @('run', '-LockProfile', 'offline_verify', '-Worktree', $wt16, '-BrokerRoot', $bRoot16, '-AcquireTimeoutSeconds', '10', '-MaxRunSeconds', '15', '-CommandBase64', $printHeldB64)
            $rShim  = Invoke-PsSync -ScriptPath $cb2078LockShim -ArgList @('run', '-LockProfile', 'offline_verify', '-Worktree', $wt16, '-BrokerRoot', $bRoot16, '-AcquireTimeoutSeconds', '10', '-MaxRunSeconds', '15', '-CommandBase64', $printHeldB64)
            Assert-Equal $rCanon.ExitCode 7 "Canonical cp_lock exit code mismatch: $($rCanon.ExitCode)"
            Assert-Equal $rShim.ExitCode 7 "Shim cp_lock exit code mismatch: $($rShim.ExitCode) stderr=$($rShim.Stderr)"
            Assert-Equal $rShim.Stdout.Trim() $rCanon.Stdout.Trim() "Shim workspace:<hash> must match canonical exactly (shim=$($rShim.Stdout.Trim()) canon=$($rCanon.Stdout.Trim()))"

            # Also verify positional -Command remaining args through shim
            $rShimCmd = Invoke-PsSync -ScriptPath $cb2078LockShim -ArgList @('run', '-LockProfile', 'offline_verify', '-Worktree', $wt16, '-BrokerRoot', $bRoot16, '-AcquireTimeoutSeconds', '10', '-MaxRunSeconds', '15', '-Command', 'cmd.exe', '/c', 'echo', 'SHIM_CMD_OK')
            Assert-Equal $rShimCmd.ExitCode 0 "Shim -Command forwarding failed: $($rShimCmd.Stderr)"
            Assert-True ($rShimCmd.Stdout -match 'SHIM_CMD_OK') "Expected SHIM_CMD_OK, got: $($rShimCmd.Stdout)"
        }

        # 16b. deploy_to_gamedir.ps1 shims across cb2076/cb2078/cb2079: omitted -SourceDir defaults to repo root AND explicit -SourceDir works (C1)
        foreach ($repoName in @('cb2076', 'cb2078', 'cb2079')) {
            $depShim = Join-Path $parentRoot ($repoName + '\tools\deploy_to_gamedir.ps1')
            if ([System.IO.File]::Exists($depShim)) {
                $rDef = Invoke-PsSync -ScriptPath $depShim -ArgList @('-GameDir', $gd16, '-DryRun', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot16, '-SavedGamesDir', $sd16, '-CooldownSeconds', '0')
                Assert-Equal $rDef.ExitCode 0 "$repoName deploy shim omitted -SourceDir failed: $($rDef.Stderr)"
                Assert-True ($rDef.Stdout -match 'DEPLOY_DRYRUN') "$repoName deploy shim expected DEPLOY_DRYRUN, got: $($rDef.Stdout)"

                $rExp = Invoke-PsSync -ScriptPath $depShim -ArgList @('-SourceDir', $src16, '-GameDir', $gd16, '-DryRun', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot16, '-SavedGamesDir', $sd16, '-CooldownSeconds', '0')
                Assert-Equal $rExp.ExitCode 0 "$repoName deploy shim explicit -SourceDir failed (C1): $($rExp.Stderr)"
                Assert-True ($rExp.Stdout -match 'DEPLOY_DRYRUN') "$repoName deploy shim explicit -SourceDir expected DEPLOY_DRYRUN, got: $($rExp.Stdout)"
            }
        }

        # 16c. cb2078 shim allows 3-mod co-install with Edgerunners2079 by default, forwards explicit -IncompatibleModNames, and cb2079 shim supports -Uninstall
        $depShim2078 = Join-Path $parentRoot 'cb2078\tools\deploy_to_gamedir.ps1'
        $depShim2079 = Join-Path $parentRoot 'cb2079\tools\deploy_to_gamedir.ps1'
        if ([System.IO.File]::Exists($depShim2078) -and [System.IO.File]::Exists($depShim2079)) {
            $inc2079 = Assert-InSandbox (Join-Path $gd16 'r6\scripts\Edgerunners2079')
            [System.IO.Directory]::CreateDirectory($inc2079) | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $inc2079 'Probe.reds'), '// 2079')

            $r2078Co = Invoke-PsSync -ScriptPath $depShim2078 -ArgList @('-SourceDir', $src16, '-GameDir', $gd16, '-DryRun', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot16, '-SavedGamesDir', $sd16, '-CooldownSeconds', '0')
            Assert-Equal $r2078Co.ExitCode 0 "cb2078 shim co-install dry-run failed: $($r2078Co.Stderr)"
            Assert-True ($r2078Co.Stderr -notmatch 'INCOMPATIBLE_MOD_WARNING') 'cb2078 shim must allow 3-mod co-install with Edgerunners2079 by default'

            $r2078Warn = Invoke-PsSync -ScriptPath $depShim2078 -ArgList @('-SourceDir', $src16, '-GameDir', $gd16, '-DryRun', '-IncompatibleModNames', 'Edgerunners2079', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot16, '-SavedGamesDir', $sd16, '-CooldownSeconds', '0')
            Assert-Equal $r2078Warn.ExitCode 0 "cb2078 shim explicit IncompatibleModNames failed: $($r2078Warn.Stderr)"
            Assert-True ($r2078Warn.Stderr -match 'INCOMPATIBLE_MOD_WARNING') 'cb2078 shim must forward explicit -IncompatibleModNames'

            $r2079Un = Invoke-PsSync -ScriptPath $depShim2079 -ArgList @('-GameDir', $gd16, '-Uninstall', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot16, '-SavedGamesDir', $sd16, '-CooldownSeconds', '0')
            Assert-Equal $r2079Un.ExitCode 0 "cb2079 shim -Uninstall failed: $($r2079Un.Stderr)"
            Assert-True ($r2079Un.Stdout -match 'UNINSTALL_OK') "cb2079 shim expected UNINSTALL_OK, got: $($r2079Un.Stdout)"
            Assert-True (-not [System.IO.Directory]::Exists($inc2079)) 'cb2079 shim -Uninstall must remove Edgerunners2079 scripts'
        }
    }

    # -----------------------------------------------------------------------
    # Test 17: Crash-Safe last_alive_utc_ticks Step 3 Attribution & Exit Ordering
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 17: Managed Heartbeat Step 3 Non-Poisoning & Exit Ordering' {
        Import-Module (Join-Path $ToolsDir 'CpGitlCommon.psm1') -DisableNameChecking -Force

        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't17_broker')
        $wt1   = Assert-InSandbox (Join-Path $SandboxRoot 't17_wt')
        $gd    = Assert-InSandbox (Join-Path $SandboxRoot 't17_gd')
        $sd    = Assert-InSandbox (Join-Path $SandboxRoot 't17_saves')
        $src   = Assert-InSandbox (Join-Path $SandboxRoot 't17_src')
        foreach ($d in @($bRoot, $wt1, $gd, $sd, (Join-Path $src 'r6\scripts\TestMod'))) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }
        [System.IO.File]::WriteAllText((Join-Path $src 'r6\scripts\TestMod\Main.reds'), '// ok')
        $bp = Resolve-CpBrokerPaths -BrokerRoot $bRoot
        [System.IO.Directory]::CreateDirectory($bp.StateDir) | Out-Null

        # 17a. Live managed game + fresh AutoSave must NOT trigger Step 3 or poison human_activity.json
        $mp = Start-Process -FilePath $MockExePath -ArgumentList '30000' -PassThru -WindowStyle Hidden
        [void]$TrackedProcs.Add($mp)
        Start-Sleep -Milliseconds 150
        try {
            $mTicks = Get-CpProcessCreationTicks -TargetPid $mp.Id
            Write-CpManagedGameRecord -RecordPath $bp.ManagedGamePath -GamePid $mp.Id -StartFileTimeTicks $mTicks -ExePath $MockExePath -RunId 't17_live'
            $auto0 = Assert-InSandbox (Join-Path $sd 'AutoSave-0')
            [System.IO.Directory]::CreateDirectory($auto0) | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $auto0 'sav.dat'), 'MANAGED_AUTOSAVE')

            $stLive = Invoke-CpLockSync -ArgList @('status', '-BrokerRoot', $bRoot, '-SavedGamesDir', $sd, '-GameProcessName', $MockProcName, '-CooldownSeconds', '30', '-Json')
            Assert-Equal $stLive.ExitCode 0 '17a status failed'
            $stObj = $stLive.Stdout | ConvertFrom-Json
            Assert-Equal $stObj.unmanaged_game_running $false '17a managed game must not appear unmanaged'
            Assert-Equal $stObj.human_cooldown_active $false '17a live managed game must skip Step 3 cooldown'
            Assert-True (-not [System.IO.File]::Exists($bp.HumanActivityPath)) '17a status must not create human_activity.json'

            # deploy_to_gamedir must exit 21 while managed game runs WITHOUT writing human_activity.json
            $rDepRun = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $src, '-GameDir', $gd, '-ModFolderName', 'TestMod', '-GameProcessName', $MockProcName, '-BrokerRoot', $bRoot, '-SavedGamesDir', $sd, '-CooldownSeconds', '30')
            Assert-Equal $rDepRun.ExitCode 21 '17a deploy while managed game running must exit 21'
            Assert-True (-not [System.IO.File]::Exists($bp.HumanActivityPath)) '17a deploy must NOT poison human_activity.json for managed PID'

            # 17b. Simulate hard crash (kill game without writing last_managed_exit.json; heartbeat covers fresh save)
            Update-CpManagedGameHeartbeat -RecordPath $bp.ManagedGamePath -GamePid $mp.Id -StartFileTimeTicks $mTicks -RunId 't17_live'
            $mp.Kill()
            [void]$mp.WaitForExit(3000)
        } finally {
            if (-not $mp.HasExited) { $mp.Kill(); [void]$mp.WaitForExit(2000) }
        }

        $rCrashRec = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gd, '-SavedGamesDir', $sd, '-GameProcessName', $MockProcName, '-CooldownSeconds', '30', '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'POST_CRASH_OK')
        Assert-Equal $rCrashRec.ExitCode 0 "17b post-crash acquire must not self-poison: $($rCrashRec.Stderr)"
        Assert-True (-not [System.IO.File]::Exists($bp.HumanActivityPath)) '17b human_activity.json must stay absent after managed crash'
        Assert-True ([System.IO.File]::Exists($bp.LastManagedExitPath)) '17b last_managed_exit.json written'
        Assert-True (-not [System.IO.File]::Exists($bp.ManagedGamePath)) '17b managed_game.json removed'

        # 17c. Stop-CpManagedCyberpunkProcess writes last_managed_exit.json BEFORE deleting managed_game.json
        $mp2 = Start-Process -FilePath $MockExePath -ArgumentList '30000' -PassThru -WindowStyle Hidden
        [void]$TrackedProcs.Add($mp2)
        Start-Sleep -Milliseconds 120
        $m2Ticks = Get-CpProcessCreationTicks -TargetPid $mp2.Id
        Write-CpManagedGameRecord -RecordPath $bp.ManagedGamePath -GamePid $mp2.Id -StartFileTimeTicks $m2Ticks -ExePath $MockExePath -RunId 't17_stop_order'
        if ([System.IO.File]::Exists($bp.LastManagedExitPath)) { [System.IO.File]::Delete($bp.LastManagedExitPath) }
        $stopRes17c = Stop-CpManagedCyberpunkProcess -ExpectedPid $mp2.Id -ExpectedFileTimeTicks $m2Ticks -RecordPath $bp.ManagedGamePath -RunId 't17_stop_order'
        Assert-Equal $stopRes17c $true '17c Stop-CpManagedCyberpunkProcess must return true after process exits'
        Assert-True ([System.IO.File]::Exists($bp.LastManagedExitPath)) '17c Stop-CpManagedCyberpunkProcess must write last_managed_exit.json'
        Assert-True (-not [System.IO.File]::Exists($bp.ManagedGamePath)) '17c Stop-CpManagedCyberpunkProcess must remove managed_game.json'
        $lmeObj = Get-Content -LiteralPath $bp.LastManagedExitPath -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal $lmeObj.run_id 't17_stop_order' '17c last_managed_exit run_id matches'
    }

    # -----------------------------------------------------------------------
    # Test 18: Warm Multi-Slot Fixture Swap & Additive stagedSlotDirs Replay
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 18: Warm Fixture Swap & stagedSlotDirs Replay' {
        Import-Module (Join-Path $ToolsDir 'CpGitlCommon.psm1') -DisableNameChecking -Force
        Add-Type -AssemblyName System.IO.Compression.FileSystem

        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't18_broker')
        $wt1   = Assert-InSandbox (Join-Path $SandboxRoot 't18_wt')
        $gd    = Assert-InSandbox (Join-Path $SandboxRoot 't18_gd')
        $sd    = Assert-InSandbox (Join-Path $SandboxRoot 't18_saves')
        $fix2  = Assert-InSandbox (Join-Path $SandboxRoot 't18_fix2')
        $user900 = Assert-InSandbox (Join-Path $sd 'ManualSave-900')
        $slot901 = Assert-InSandbox (Join-Path $sd 'ManualSave-901')
        foreach ($d in @($bRoot, $wt1, $gd, $sd, $fix2, $user900, $slot901)) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }
        [System.IO.File]::WriteAllText((Join-Path $user900 'sav.dat'), 'USER_900_PRESERVE')
        [System.IO.File]::WriteAllText((Join-Path $slot901 'sav.dat'), 'OLD_FIXTURE_901')
        [System.IO.File]::WriteAllText((Join-Path $fix2 'sav.dat'), 'NEW_FIXTURE_V2')

        $bp = Resolve-CpBrokerPaths -BrokerRoot $bRoot
        [System.IO.Directory]::CreateDirectory($bp.SavesDir) | Out-Null
        [System.IO.Directory]::CreateDirectory($bp.StateDir) | Out-Null

        $jObj = [ordered]@{
            schemaVersion            = 1
            runId                    = 't18_warm'
            savedGamesDir            = $sd
            stagedSlotName           = 'ManualSave-901'
            stagedSlotDir            = $slot901
            preExistingVolatileSaves = @()
            backupZipPath            = ''
            runStartUtcTicks         = [DateTime]::UtcNow.AddMinutes(-2).Ticks
            runMaxEndUtcTicks        = [DateTime]::UtcNow.AddMinutes(10).Ticks
        }
        Write-CpJsonAtomic -Path $bp.ActiveJournalPath -Object $jObj -Depth 6

        # 18a. Normal warm fixture swap allocates ManualSave-902, deletes 901, preserves user ManualSave-900
        $swap = Invoke-CpSwapWarmSaveFixture -JournalPath $bp.ActiveJournalPath -SavedGamesDir $sd -FixtureSourceDir $fix2 -CurrentSlotName 'ManualSave-901' -MinSlotNum 900 -MaxSlotNum 999
        Assert-Equal $swap.NewSlotName 'ManualSave-902' '18a swap should skip existing 900/901 and pick ManualSave-902'
        Assert-True ([System.IO.File]::Exists((Join-Path $swap.NewSlotDir 'sav.dat'))) '18a new slot populated'
        Assert-True (-not [System.IO.Directory]::Exists($slot901)) '18a old slot removed'
        Assert-True ([System.IO.File]::Exists((Join-Path $user900 'sav.dat'))) '18a pre-existing user ManualSave-900 preserved'

        # 18a2. Add-CpWarmPrestagedFixtures pre-stages sibling fixtures into distinct ManualSave-9yy slots and records stagedSlotDirs
        $preRoot = Assert-InSandbox (Join-Path $SandboxRoot 't18_prestage_root')
        $preS1 = Join-Path $preRoot 'S1_Base'
        $preS2 = Join-Path $preRoot 'S2_Alt'
        foreach ($d in @($preS1, $preS2)) { [System.IO.Directory]::CreateDirectory($d) | Out-Null }
        [System.IO.File]::WriteAllText((Join-Path $preS1 'metadata.9.json'), '{}')
        [System.IO.File]::WriteAllText((Join-Path $preS1 'sav.dat'), 'S1_DATA')
        [System.IO.File]::WriteAllText((Join-Path $preS2 'metadata.9.json'), '{}')
        [System.IO.File]::WriteAllText((Join-Path $preS2 'sav.dat'), 'S2_DATA')
        $preMap = Add-CpWarmPrestagedFixtures -JournalPath $bp.ActiveJournalPath -SavedGamesDir $sd -FixturesRoot $preRoot -PrimaryFixtureName 'S1_Base' -PrimarySlotName 'ManualSave-902' -MinSlotNum 900 -MaxSlotNum 999
        Assert-Equal $preMap['S1_Base'] 'ManualSave-902' '18a2 primary slot preserved'
        Assert-Equal $preMap['S2_Alt'] 'ManualSave-901' '18a2 sibling S2_Alt pre-staged into free ManualSave-901'
        Assert-True ([System.IO.File]::Exists((Join-Path $slot901 'sav.dat'))) '18a2 S2_Alt sav.dat copied'

        # 18b. Simulate crash with BOTH 901 and 902 in stagedSlotDirs -> cp_lock replay deletes both & preserves 900
        [System.IO.Directory]::CreateDirectory($slot901) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $slot901 'sav.dat'), 'CRASH_LEFTOVER_901')
        $midSwapJ = [ordered]@{
            schemaVersion            = 1
            runId                    = 't18_crash'
            savedGamesDir            = $sd
            stagedSlotName           = 'ManualSave-902'
            stagedSlotDir            = $swap.NewSlotDir
            stagedSlotDirs           = @($slot901, $swap.NewSlotDir)
            preExistingVolatileSaves = @()
            backupZipPath            = ''
            runStartUtcTicks         = [DateTime]::UtcNow.AddMinutes(-2).Ticks
            runMaxEndUtcTicks        = [DateTime]::UtcNow.AddMinutes(10).Ticks
        }
        Write-CpJsonAtomic -Path $bp.ActiveJournalPath -Object $midSwapJ -Depth 6

        $rMid = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gd, '-SavedGamesDir', $sd, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'MID_SWAP_REPLAY_OK')
        Assert-Equal $rMid.ExitCode 0 "18b mid-swap replay failed: $($rMid.Stderr)"
        Assert-True (-not [System.IO.Directory]::Exists($slot901)) '18b old slot 901 deleted'
        Assert-True (-not [System.IO.Directory]::Exists($swap.NewSlotDir)) '18b new slot 902 deleted'
        Assert-True ([System.IO.File]::Exists((Join-Path $user900 'sav.dat'))) '18b user ManualSave-900 preserved'
        Assert-True (-not [System.IO.File]::Exists($bp.ActiveJournalPath)) '18b journal removed'

        # 18c. Invalid stagedSlotDirs entry (non-9xx) fails closed in CpGitlCommon & cp_lock
        $badSlot = Assert-InSandbox (Join-Path $sd 'ManualSave-0')
        [System.IO.Directory]::CreateDirectory($badSlot) | Out-Null
        $badJ = [ordered]@{
            schemaVersion            = 1
            runId                    = 't18_bad'
            savedGamesDir            = $sd
            stagedSlotName           = 'ManualSave-902'
            stagedSlotDir            = $swap.NewSlotDir
            stagedSlotDirs           = @($badSlot)
            preExistingVolatileSaves = @()
            backupZipPath            = ''
            runStartUtcTicks         = [DateTime]::UtcNow.AddMinutes(-2).Ticks
        }
        Write-CpJsonAtomic -Path $bp.ActiveJournalPath -Object $badJ -Depth 6
        $rBad = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt1, '-BrokerRoot', $bRoot, '-GameDir', $gd, '-SavedGamesDir', $sd, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
        Assert-Equal $rBad.ExitCode 23 '18c invalid stagedSlotDirs must fail closed exit 23'
        Assert-True ([System.IO.Directory]::Exists($badSlot)) '18c ManualSave-0 must never be deleted'
    }

    # -----------------------------------------------------------------------
    # Test 19: Exclusive Edgerunners207*Dev Staging & Teardown Purge
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 19: Exclusive Edgerunners207*Dev Staging & Purge' {
        Import-Module (Join-Path $ToolsDir 'CpGitlCommon.psm1') -DisableNameChecking -Force

        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't19_broker')
        $gd    = Assert-InSandbox (Join-Path $SandboxRoot 't19_gd')
        $srcH  = Assert-InSandbox (Join-Path $SandboxRoot 't19_harness')
        $archDir = Assert-InSandbox (Join-Path $SandboxRoot 't19_logs')
        $cetBase = Assert-InSandbox (Join-Path $gd 'bin\x64\plugins\cyber_engine_tweaks')
        $modsDir = Assert-InSandbox (Join-Path $cetBase 'mods')
        $sib2076 = Assert-InSandbox (Join-Path $modsDir 'Edgerunners2076Dev')
        $sib2078 = Assert-InSandbox (Join-Path $modsDir 'Edgerunners2078Dev')
        $thirdParty = Assert-InSandbox (Join-Path $modsDir 'AppearanceMenuMod')
        $stashDir = Assert-InSandbox (Join-Path $cetBase '_cpdevkit_introskip_cetstash_12_abcdef01')
        foreach ($d in @($bRoot, $srcH, $sib2076, $sib2078, $thirdParty, $stashDir)) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }
        $srcScenDir = Join-Path $srcH 'scenarios'
        [System.IO.Directory]::CreateDirectory($srcScenDir) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $srcH 'init.lua'), '-- 2079 init')
        [System.IO.File]::WriteAllText((Join-Path $srcH 'scenarios.lua'), '-- 2079 scenarios')
        [System.IO.File]::WriteAllText((Join-Path $srcScenDir 'core_gameplay.lua'), '-- 2079 core')
        [System.IO.File]::WriteAllText((Join-Path $srcScenDir 'fitment_probes.lua'), '-- 2079 fitment')
        [System.IO.File]::WriteAllText((Join-Path $sib2076 'init.lua'), '-- 2076')
        [System.IO.File]::WriteAllText((Join-Path $sib2078 'init.lua'), '-- 2078')
        [System.IO.File]::WriteAllText((Join-Path $thirdParty 'init.lua'), '-- keep amm')

        # 19a. Sync-CpExclusiveCetHarness stages ONLY Edgerunners2079Dev (recursively) & purges siblings + stash
        $dst2079 = Sync-CpExclusiveCetHarness -GameDir $gd -SourceHarnessDir $srcH -ActiveCetModName 'Edgerunners2079Dev'
        Assert-True ([System.IO.File]::Exists((Join-Path $dst2079 'init.lua'))) '19a active init.lua staged'
        Assert-True ([System.IO.File]::Exists((Join-Path $dst2079 'scenarios.lua'))) '19a active scenarios.lua staged'
        Assert-True ([System.IO.File]::Exists((Join-Path $dst2079 'scenarios\core_gameplay.lua'))) '19a recursive scenarios/core_gameplay.lua staged'
        Assert-True ([System.IO.File]::Exists((Join-Path $dst2079 'scenarios\fitment_probes.lua'))) '19a recursive scenarios/fitment_probes.lua staged'
        Assert-True (-not [System.IO.Directory]::Exists($sib2076)) '19a sibling 2076 purged'
        Assert-True (-not [System.IO.Directory]::Exists($sib2078)) '19a sibling 2078 purged'
        Assert-True (-not [System.IO.Directory]::Exists($stashDir)) '19a stale introskip stash purged'
        Assert-True ([System.IO.File]::Exists((Join-Path $thirdParty 'init.lua'))) '19a non-Edgerunners CET mod preserved'

        # 19a2. Re-sync prunes stale scenarios/stale.lua & empty subdirs while preserving CET runtime files
        $staleScenLua = Join-Path $dst2079 'scenarios\stale.lua'
        $staleSubDir  = Join-Path $dst2079 'scenarios\obsolete_sub'
        [System.IO.Directory]::CreateDirectory($staleSubDir) | Out-Null
        [System.IO.File]::WriteAllText($staleScenLua, '-- stale')
        [System.IO.File]::WriteAllText((Join-Path $staleSubDir 'old.lua'), '-- stale nested')
        [System.IO.File]::WriteAllText((Join-Path $dst2079 'db.sqlite3'), 'SQLITE_KEEP')
        [System.IO.File]::WriteAllText((Join-Path $dst2079 'config.json'), '{}')
        [System.IO.File]::WriteAllText((Join-Path $dst2079 'Edgerunners2079Dev.log'), 'LOG_KEEP')
        [System.IO.File]::WriteAllText((Join-Path $dst2079 'live_debug.txt'), 'DBG_KEEP')
        $null = Sync-CpExclusiveCetHarness -GameDir $gd -SourceHarnessDir $srcH -ActiveCetModName 'Edgerunners2079Dev'
        Assert-True (-not [System.IO.File]::Exists($staleScenLua)) '19a2 stale scenarios/stale.lua pruned'
        Assert-True (-not [System.IO.Directory]::Exists($staleSubDir)) '19a2 empty stale subdir pruned'
        Assert-True ([System.IO.File]::Exists((Join-Path $dst2079 'scenarios\core_gameplay.lua'))) '19a2 active submodule kept'
        Assert-True ([System.IO.File]::Exists((Join-Path $dst2079 'db.sqlite3'))) '19a2 db.sqlite3 preserved'
        Assert-True ([System.IO.File]::Exists((Join-Path $dst2079 'config.json'))) '19a2 config.json preserved'
        Assert-True ([System.IO.File]::Exists((Join-Path $dst2079 'Edgerunners2079Dev.log'))) '19a2 .log preserved'
        Assert-True ([System.IO.File]::Exists((Join-Path $dst2079 'live_debug.txt'))) '19a2 live_debug.txt preserved'

        # 19b. Live warm_gitl_session.json blocks purge unless IgnoreServerPid matches
        [System.IO.File]::WriteAllText((Join-Path $dst2079 'Edgerunners2079Dev.log'), 'LOG_LINE_1')
        [System.IO.File]::WriteAllText((Join-Path $dst2079 'live_debug.txt'), 'DBG_LINE_1')
        Write-CpWarmSessionRecord -BrokerRoot $bRoot -SessionData @{
            sessionId           = 't19_ws'
            repoName            = 'cb2079'
            serverPid           = $PID
            serverStartUtcTicks = (Get-CpProcessCreationTicks -TargetPid $PID)
            gamePid             = 0
            gameStartUtcTicks   = 0
        }
        $skipRes = Remove-CpAllDevCetHarnesses -GameDir $gd -ArchiveLogsToDir $archDir -BrokerRoot $bRoot -GameProcessName $MockProcName
        Assert-Equal $skipRes.Skipped $true '19b live warm session must skip purge'
        Assert-Equal $skipRes.Reason 'WarmSessionLive' '19b skip reason must be WarmSessionLive'
        Assert-True ([System.IO.Directory]::Exists($dst2079)) '19b active harness preserved while warm session live'

        # 19c. After removing warm session record, purge archives logs first then removes all *Dev dirs
        Remove-CpWarmSessionRecord -BrokerRoot $bRoot
        $purgeRes = Remove-CpAllDevCetHarnesses -GameDir $gd -ArchiveLogsToDir $archDir -BrokerRoot $bRoot -GameProcessName $MockProcName
        Assert-Equal $purgeRes.Skipped $false '19c purge should run'
        Assert-True (-not [System.IO.Directory]::Exists($dst2079)) '19c active *Dev dir purged'
        Assert-True ([System.IO.File]::Exists((Join-Path $archDir 'Edgerunners2079Dev.log'))) '19c log archived before delete'
        Assert-True ([System.IO.File]::Exists((Join-Path $archDir 'Edgerunners2079Dev_live_debug.txt'))) '19c live_debug archived before delete'
        Assert-True ([System.IO.File]::Exists((Join-Path $thirdParty 'init.lua'))) '19c non-Edgerunners CET mod preserved'
    }

    # -----------------------------------------------------------------------
    # Test 20: Invoke-CpPruneTestResults Retention & Safety
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 20: Invoke-CpPruneTestResults Retention & Safety' {
        Import-Module (Join-Path $ToolsDir 'CpGitlCommon.psm1') -DisableNameChecking -Force

        $resRoot = Assert-InSandbox (Join-Path $SandboxRoot 't20_results')
        [System.IO.Directory]::CreateDirectory($resRoot) | Out-Null

        # Root file (legacy journal) and non-matching custom dir must never be deleted
        $rootJournal = Join-Path $resRoot 'active_save_journal.json'
        $customDir   = Join-Path $resRoot 'manual_notes'
        [System.IO.File]::WriteAllText($rootJournal, '{"legacy":true}')
        [System.IO.Directory]::CreateDirectory($customDir) | Out-Null

        # Create 14 timestamped dirs with explicit CreationTimeUtc ordering
        $baseUtc = [DateTime]::UtcNow.AddHours(-20)
        $createdDirs = @()
        for ($i = 1; $i -le 14; $i++) {
            $dName = if (($i % 2) -eq 0) { "20260417_10{0:D2}00_abcd1234" -f $i } else { "20260417_10{0:D2}00" -f $i }
            $dPath = Join-Path $resRoot $dName
            [System.IO.Directory]::CreateDirectory($dPath) | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $dPath 'report.json'), ('X' * 1024))
            [System.IO.Directory]::SetCreationTimeUtc($dPath, $baseUtc.AddMinutes($i))
            $createdDirs += $dPath
        }
        $protectedOld = $createdDirs[0] # oldest run, explicitly protected

        # 20a. DryRun reports 3 deletions (14 total - 1 protected - 10 kept = 3) without deleting anything
        $dryRes = Invoke-CpPruneTestResults -ResultsRoot $resRoot -KeepLatestRuns 10 -ProtectDirs @($protectedOld) -DryRun
        Assert-Equal @($dryRes.Deleted).Count 3 '20a DryRun should plan 3 deletions'
        Assert-True ($dryRes.ReclaimedBytes -ge 3072) '20a DryRun should report reclaimed bytes'
        Assert-True ([System.IO.Directory]::Exists($createdDirs[1])) '20a DryRun must not delete dirs'

        # 20b. Real prune deletes oldest 3 non-protected, keeps 10 newest + protected + customDir + rootJournal
        $realRes = Invoke-CpPruneTestResults -ResultsRoot $resRoot -KeepLatestRuns 10 -ProtectDirs @($protectedOld)
        Assert-Equal @($realRes.Deleted).Count 3 '20b Real prune should delete 3 dirs'
        Assert-True ([System.IO.Directory]::Exists($protectedOld)) '20b Protected oldest dir preserved'
        Assert-True (-not [System.IO.Directory]::Exists($createdDirs[1])) '20b 2nd oldest dir deleted'
        Assert-True (-not [System.IO.Directory]::Exists($createdDirs[2])) '20b 3rd oldest dir deleted'
        Assert-True (-not [System.IO.Directory]::Exists($createdDirs[3])) '20b 4th oldest dir deleted'
        Assert-True ([System.IO.Directory]::Exists($createdDirs[4])) '20b 5th oldest (10th newest) kept'
        Assert-True ([System.IO.Directory]::Exists($createdDirs[13])) '20b newest kept'
        Assert-True ([System.IO.File]::Exists($rootJournal)) '20b root file preserved'
        Assert-True ([System.IO.Directory]::Exists($customDir)) '20b non-matching custom dir preserved'
    }

    # -----------------------------------------------------------------------
    # Test 21: Warm Session FIFO File-IPC, WarmStatus, HUMAN_PAUSE & ModStat
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 21: Warm Session FIFO IPC, WarmStatus & HUMAN_PAUSE' {
        Import-Module (Join-Path $ToolsDir 'CpGitlCommon.psm1') -DisableNameChecking -Force

        $bRoot = Assert-InSandbox (Join-Path $SandboxRoot 't21_broker')
        $wt    = Assert-InSandbox (Join-Path $SandboxRoot 't21_wt')
        $wtScr = Assert-InSandbox (Join-Path $wt 'r6\scripts\Edgerunners2076')
        [System.IO.Directory]::CreateDirectory($bRoot) | Out-Null
        [System.IO.Directory]::CreateDirectory($wtScr) | Out-Null
        $redsFile = Join-Path $wtScr 'Probe.reds'
        [System.IO.File]::WriteAllText($redsFile, '// v1')

        # 21a. Fast worktree mod stat detects file edits
        $stat1 = Get-CpWorktreeModStat -WorktreeRoot $wt -ModFolderName 'Edgerunners2076'
        Assert-Equal $stat1.fileCount 1 '21a fileCount should be 1'
        Assert-Equal (Test-CpWorktreeModStatChanged -BootStat $stat1 -CurrentStat $stat1) $false '21a unchanged stat'
        [System.IO.File]::WriteAllText($redsFile, '// v2 longer')
        $stat2 = Get-CpWorktreeModStat -WorktreeRoot $wt -ModFolderName 'Edgerunners2076'
        Assert-Equal (Test-CpWorktreeModStatChanged -BootStat $stat1 -CurrentStat $stat2) $true '21a changed stat detected'

        # 21b. Spawn a tiny mock warm server process using CpGitlCommon FIFO helpers
        $mockSrv = Assert-InSandbox (Join-Path $SandboxRoot 't21_warm_srv.ps1')
        $modPathEsc = (Join-Path $ToolsDir 'CpGitlCommon.psm1').Replace("'", "''")
        $bRootEsc   = $bRoot.Replace("'", "''")
        $srvBody = @"
Import-Module '$modPathEsc' -Force
`$myTicks = Get-CpProcessCreationTicks -TargetPid `$PID
Write-CpWarmSessionRecord -BrokerRoot '$bRootEsc' -SessionData @{
    sessionId           = 't21_sess'
    repoName            = 'cb2076'
    cetModName          = 'Edgerunners2076Dev'
    serverPid           = `$PID
    serverStartUtcTicks = `$myTicks
    gamePid             = `$PID
    gameStartUtcTicks   = `$myTicks
}
`$sw = [System.Diagnostics.Stopwatch]::StartNew()
while (`$sw.Elapsed.TotalSeconds -lt 15) {
    `$req = Read-CpNextWarmRequest -BrokerRoot '$bRootEsc'
    if (`$null -ne `$req) {
        if (`$req.action -eq 'stop') {
            Write-CpWarmResponse -BrokerRoot '$bRootEsc' -RequestId `$req.reqId -ResponseObj @{ ok = `$true; exitCode = 0; stopped = `$true }
            break
        }
        Write-CpWarmResponse -BrokerRoot '$bRootEsc' -RequestId `$req.reqId -ResponseObj @{ ok = `$true; exitCode = 0; mode = 'warm'; echo = `$req.payload.tag }
    }
    Start-Sleep -Milliseconds 50
}
Remove-CpWarmSessionRecord -BrokerRoot '$bRootEsc'
"@
        [System.IO.File]::WriteAllText($mockSrv, $srvBody)
        $srvProc = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $mockSrv)

        # Wait for WarmStatus to become live
        $liveReady = $false
        $wSw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($wSw.Elapsed.TotalSeconds -lt 10) {
            $ws = Get-CpWarmSessionStatus -BrokerRoot $bRoot -RepoName 'cb2076'
            if ($ws.isLive -and $ws.gameAlive -and $ws.repoMatches) { $liveReady = $true; break }
            Start-Sleep -Milliseconds 80
        }
        Assert-True $liveReady '21b WarmStatus must detect live mock server'

        # 21c. Send-CpWarmRequest round-trip
        $rSend = Send-CpWarmRequest -BrokerRoot $bRoot -RepoName 'cb2076' -Action 'run' -Payload @{ tag = 'hello_warm' } -WaitTimeoutSec 10
        Assert-Equal $rSend.ExitCode 0 "21c Send-CpWarmRequest failed: $($rSend.Error)"
        Assert-Equal $rSend.Response.echo 'hello_warm' '21c warm response echo matches'

        # 21d. HUMAN_PAUSE causes Send-CpWarmRequest to return exit 20
        $bp21 = Resolve-CpBrokerPaths -BrokerRoot $bRoot
        [System.IO.File]::WriteAllText($bp21.HumanPausePath, '{"paused":true}')
        $rPause = Send-CpWarmRequest -BrokerRoot $bRoot -RepoName 'cb2076' -Action 'run' -Payload @{ tag = 'blocked' } -WaitTimeoutSec 5
        Assert-Equal $rPause.ExitCode 20 '21d HUMAN_PAUSE must return exit 20'
        [System.IO.File]::Delete($bp21.HumanPausePath)

        # 21e. Stop request cleanly stops server and clears warm_gitl_session.json
        $rStop = Send-CpWarmRequest -BrokerRoot $bRoot -RepoName 'cb2076' -Action 'stop' -WaitTimeoutSec 10
        Assert-Equal $rStop.ExitCode 0 "21e Stop request failed: $($rStop.Error)"
        Assert-True ($srvProc.WaitForExit(5000)) '21e mock warm server exited cleanly'
        $wsAfter = Get-CpWarmSessionStatus -BrokerRoot $bRoot -RepoName 'cb2076'
        Assert-Equal $wsAfter.exists $false '21e warm_gitl_session.json removed after stop'

        # 21f. Synchronous -Action 'stop' barrier with delayed child mock game + active_save_journal.json + immediate cp_lock.ps1 acquire
        $bRoot21f = Assert-InSandbox (Join-Path $SandboxRoot 't21f_broker')
        $wt21f    = Assert-InSandbox (Join-Path $SandboxRoot 't21f_wt')
        $gd21f    = Assert-InSandbox (Join-Path $SandboxRoot 't21f_gd')
        $sd21f    = Assert-InSandbox (Join-Path $SandboxRoot 't21f_saves')
        foreach ($d in @($bRoot21f, $wt21f, $gd21f, $sd21f)) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }
        $bp21f = Resolve-CpBrokerPaths -BrokerRoot $bRoot21f
        $staged21f = Assert-InSandbox (Join-Path $sd21f 'ManualSave-901')
        [System.IO.Directory]::CreateDirectory($staged21f) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $staged21f 'sav.dat'), 'WARM_STAGED')

        $mockSrv21f = Assert-InSandbox (Join-Path $SandboxRoot 't21f_warm_srv.ps1')
        $bRoot21fEsc = $bRoot21f.Replace("'", "''")
        $sd21fEsc    = $sd21f.Replace("'", "''")
        $mockExeEsc  = $MockExePath.Replace("'", "''")
        $stagedEsc   = $staged21f.Replace("'", "''")
        $srvBody21f = @"
Import-Module '$modPathEsc' -Force
`$bp = Resolve-CpBrokerPaths -BrokerRoot '$bRoot21fEsc'
`$child = Start-Process -FilePath '$mockExeEsc' -ArgumentList '30000' -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 120
`$childTicks = Get-CpProcessCreationTicks -TargetPid `$child.Id
`$myTicks = Get-CpProcessCreationTicks -TargetPid `$PID
`$runId = 't21f_run_01'
Write-CpManagedGameRecord -RecordPath `$bp.ManagedGamePath -GamePid `$child.Id -StartFileTimeTicks `$childTicks -ExePath '$mockExeEsc' -RunId `$runId
`$startTicks = [int64][DateTime]::UtcNow.Ticks
Write-CpJsonAtomic -Path `$bp.ActiveJournalPath -Object ([ordered]@{
    schemaVersion            = 1
    runId                    = `$runId
    savedGamesDir            = '$sd21fEsc'
    stagedSlotName           = 'ManualSave-901'
    stagedSlotDir            = '$stagedEsc'
    preExistingVolatileSaves = @()
    backupZipPath            = ''
    runStartUtcTicks         = `$startTicks
    runMaxEndUtcTicks        = (`$startTicks + 6000000000L)
}) -Depth 6
Write-CpWarmSessionRecord -BrokerRoot '$bRoot21fEsc' -SessionData @{
    sessionId           = `$runId
    journalRunId        = `$runId
    repoName            = 'cb2079'
    cetModName          = 'Edgerunners2079Dev'
    savedGamesDir       = '$sd21fEsc'
    serverPid           = `$PID
    serverStartUtcTicks = `$myTicks
    gamePid             = `$child.Id
    gameStartUtcTicks   = `$childTicks
}
`$sw = [System.Diagnostics.Stopwatch]::StartNew()
while (`$sw.Elapsed.TotalSeconds -lt 15) {
    `$req = Read-CpNextWarmRequest -BrokerRoot '$bRoot21fEsc'
    if (`$null -ne `$req -and `$req.action -eq 'stop') {
        Write-CpWarmResponse -BrokerRoot '$bRoot21fEsc' -RequestId `$req.reqId -ResponseObj @{ ok = `$true; exitCode = 0; stopped = `$true }
        break
    }
    Start-Sleep -Milliseconds 50
}
# Simulate delayed child game teardown (~1.2s after writing stop response)
Start-Sleep -Milliseconds 1200
`$null = Stop-CpManagedCyberpunkProcess -ExpectedPid `$child.Id -ExpectedFileTimeTicks `$childTicks -RecordPath `$bp.ManagedGamePath -LastManagedExitPath `$bp.LastManagedExitPath -RunId `$runId
if ([System.IO.Directory]::Exists('$stagedEsc')) { [System.IO.Directory]::Delete('$stagedEsc', `$true) }
if ([System.IO.File]::Exists(`$bp.ActiveJournalPath)) { [System.IO.File]::Delete(`$bp.ActiveJournalPath) }
Clear-CpWarmIpcDir -BrokerRoot '$bRoot21fEsc'
Remove-CpWarmSessionRecord -BrokerRoot '$bRoot21fEsc'
"@
        [System.IO.File]::WriteAllText($mockSrv21f, $srvBody21f)
        $srvProc21f = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $mockSrv21f)

        $ready21f = $false
        $childPid21f = 0
        $childTicks21f = [int64]0
        $wSw21f = [System.Diagnostics.Stopwatch]::StartNew()
        while ($wSw21f.Elapsed.TotalSeconds -lt 10) {
            $ws21f = Get-CpWarmSessionStatus -BrokerRoot $bRoot21f -RepoName 'cb2079'
            if ($ws21f.isLive -and $ws21f.gameAlive -and $ws21f.repoMatches) {
                $childPid21f = [int]$ws21f.session.gamePid
                $childTicks21f = [int64]$ws21f.session.gameStartUtcTicks
                $ready21f = $true
                break
            }
            Start-Sleep -Milliseconds 80
        }
        Assert-True $ready21f '21f delayed-child mock warm server must become live'

        $stopSw21f = [System.Diagnostics.Stopwatch]::StartNew()
        $rStop21f = Send-CpWarmRequest -BrokerRoot $bRoot21f -RepoName 'cb2079' -Action 'stop' -WaitTimeoutSec 15
        $stopSw21f.Stop()
        Assert-Equal $rStop21f.ExitCode 0 "21f Stop request failed: $($rStop21f.Error)"
        Assert-True ($stopSw21f.ElapsedMilliseconds -ge 900) "21f Stop must wait for delayed child teardown (elapsed=$($stopSw21f.ElapsedMilliseconds)ms)"
        Assert-Equal (Test-CpProcessAliveExact -TargetPid $childPid21f -ExpectedCreationTicks $childTicks21f) $false '21f child mock game must have exited before Stop returns'
        Assert-True (-not [System.IO.File]::Exists($bp21f.WarmSessionPath)) '21f warm_gitl_session.json must be absent when Stop returns'
        Assert-True (-not [System.IO.File]::Exists($bp21f.ActiveJournalPath)) '21f active_save_journal.json must be absent when Stop returns'
        Assert-True (-not [System.IO.File]::Exists($bp21f.ManagedGamePath)) '21f managed_game.json must be absent when Stop returns'
        Assert-True ($srvProc21f.WaitForExit(1000)) '21f mock warm server must already be exited'

        $rNext21f = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt21f, '-BrokerRoot', $bRoot21f, '-GameDir', $gd21f, '-SavedGamesDir', $sd21f, '-GameProcessName', $MockProcName, '-CooldownSeconds', '30', '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'POST_STOPWARM_OK')
        Assert-Equal $rNext21f.ExitCode 0 "21f immediately-chained cp_lock run must exit 0 (stderr=$($rNext21f.Stderr))"
        Assert-True (-not [System.IO.File]::Exists($bp21f.HumanActivityPath)) '21f human_activity.json must NOT be stamped after StopWarm'

        # 21g. Stop-CpManagedCyberpunkProcess preserves managed_game.json if process remains alive,
        #      and Send-CpWarmRequest -Action 'stop' fails closed (exit 23) if owned journal is orphaned
        $mgAlive21g = Assert-InSandbox (Join-Path $bRoot21f 'state\managed_game_alive_21g.json')
        $lmeAlive21g = Assert-InSandbox (Join-Path $bRoot21f 'state\last_managed_exit_21g.json')
        $selfTicks21g = Get-CpProcessCreationTicks -TargetPid $PID
        Write-CpManagedGameRecord -RecordPath $mgAlive21g -GamePid $PID -StartFileTimeTicks $selfTicks21g -ExePath 'powershell.exe' -RunId 't21g_alive'
        $stopAliveRes = Stop-CpManagedCyberpunkProcess -ExpectedPid $PID -ExpectedFileTimeTicks $selfTicks21g -RecordPath $mgAlive21g -LastManagedExitPath $lmeAlive21g -RunId 't21g_alive' 3>$null
        Assert-Equal $stopAliveRes $false '21g Stop-CpManagedCyberpunkProcess must return false when process stays alive'
        Assert-True ([System.IO.File]::Exists($mgAlive21g)) '21g managed_game.json must be preserved when process stays alive'
        Assert-True (-not [System.IO.File]::Exists($lmeAlive21g)) '21g last_managed_exit.json must NOT be written while process stays alive'

        $bRoot21g = Assert-InSandbox (Join-Path $SandboxRoot 't21g_broker')
        $sd21g    = Assert-InSandbox (Join-Path $SandboxRoot 't21g_saves')
        [System.IO.Directory]::CreateDirectory($bRoot21g) | Out-Null
        [System.IO.Directory]::CreateDirectory($sd21g) | Out-Null
        $bp21g = Resolve-CpBrokerPaths -BrokerRoot $bRoot21g
        $mockSrv21g = Assert-InSandbox (Join-Path $SandboxRoot 't21g_orphan_srv.ps1')
        $bRoot21gEsc = $bRoot21g.Replace("'", "''")
        $sd21gEsc    = $sd21g.Replace("'", "''")
        $srvBody21g = @"
Import-Module '$modPathEsc' -Force
`$bp = Resolve-CpBrokerPaths -BrokerRoot '$bRoot21gEsc'
`$myTicks = Get-CpProcessCreationTicks -TargetPid `$PID
`$runId = 't21g_orphan_run'
`$startTicks = [int64][DateTime]::UtcNow.Ticks
Write-CpJsonAtomic -Path `$bp.ActiveJournalPath -Object ([ordered]@{
    schemaVersion            = 1
    runId                    = `$runId
    savedGamesDir            = '$sd21gEsc'
    stagedSlotName           = 'ManualSave-902'
    stagedSlotDir            = (Join-Path '$sd21gEsc' 'ManualSave-902')
    preExistingVolatileSaves = @()
    backupZipPath            = ''
    runStartUtcTicks         = `$startTicks
    runMaxEndUtcTicks        = (`$startTicks + 6000000000L)
}) -Depth 6
Write-CpWarmSessionRecord -BrokerRoot '$bRoot21gEsc' -SessionData @{
    sessionId           = `$runId
    journalRunId        = `$runId
    repoName            = 'cb2079'
    cetModName          = 'Edgerunners2079Dev'
    savedGamesDir       = '$sd21gEsc'
    serverPid           = `$PID
    serverStartUtcTicks = `$myTicks
    gamePid             = `$PID
    gameStartUtcTicks   = `$myTicks
}
`$sw = [System.Diagnostics.Stopwatch]::StartNew()
while (`$sw.Elapsed.TotalSeconds -lt 10) {
    `$req = Read-CpNextWarmRequest -BrokerRoot '$bRoot21gEsc'
    if (`$null -ne `$req -and `$req.action -eq 'stop') {
        Write-CpWarmResponse -BrokerRoot '$bRoot21gEsc' -RequestId `$req.reqId -ResponseObj @{ ok = `$true; exitCode = 0; stopped = `$true }
        break
    }
    Start-Sleep -Milliseconds 50
}
Remove-CpWarmSessionRecord -BrokerRoot '$bRoot21gEsc'
# Intentionally leave active_save_journal.json behind to prove fail-closed exit 23
"@
        [System.IO.File]::WriteAllText($mockSrv21g, $srvBody21g)
        $srvProc21g = Start-TrackedPs -ArgList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $mockSrv21g)
        $ready21g = $false
        $wSw21g = [System.Diagnostics.Stopwatch]::StartNew()
        while ($wSw21g.Elapsed.TotalSeconds -lt 10) {
            $ws21g = Get-CpWarmSessionStatus -BrokerRoot $bRoot21g -RepoName 'cb2079'
            if ($ws21g.isLive -and $ws21g.repoMatches) { $ready21g = $true; break }
            Start-Sleep -Milliseconds 80
        }
        Assert-True $ready21g '21g orphan-journal mock server must become live'
        $rStop21g = Send-CpWarmRequest -BrokerRoot $bRoot21g -RepoName 'cb2079' -Action 'stop' -WaitTimeoutSec 10
        Assert-Equal $rStop21g.ExitCode 23 "21g orphaned journal on StopWarm must fail closed exit 23 (err=$($rStop21g.Error))"
        Assert-True ($srvProc21g.WaitForExit(2000)) '21g orphan-journal mock server exited'
    }

    # -----------------------------------------------------------------------
    # Test 22: Option-1 Dying-Process TOCTOU & last_managed_exit.json Attribution
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 22: Option-1 Dying-Process TOCTOU & last_managed_exit.json Guard' {
        Import-Module (Join-Path $ToolsDir 'CpGitlCommon.psm1') -DisableNameChecking -Force

        $b22  = Assert-InSandbox (Join-Path $SandboxRoot 't22_broker')
        $st22 = Assert-InSandbox (Join-Path $b22 'state')
        $gd22 = Assert-InSandbox (Join-Path $SandboxRoot 't22_gamedir')
        $sd22 = Assert-InSandbox (Join-Path $SandboxRoot 't22_saves')
        $sr22 = Assert-InSandbox (Join-Path $SandboxRoot 't22_src')
        foreach ($d in @($b22, $st22, $gd22, $sd22, $sr22)) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }
        $ha22  = Join-Path $st22 'human_activity.json'
        $mg22  = Join-Path $st22 'managed_game.json'
        $lme22 = Join-Path $st22 'last_managed_exit.json'

        # 22a. Process matching last_managed_exit.json (after managed_game.json deleted) must NOT stamp human_activity.json
        $mp22a = Start-Process -FilePath $MockExePath -ArgumentList '15000' -PassThru -WindowStyle Hidden
        [void]$TrackedProcs.Add($mp22a)
        Start-Sleep -Milliseconds 150
        try {
            $ticks22a = Get-CpProcessCreationTicks -TargetPid $mp22a.Id
            Assert-True ($ticks22a -gt 0) '22a creation ticks must be > 0'
            $now22 = [DateTime]::UtcNow.Ticks
            Write-CpLastManagedExit -RecordPath $lme22 -GamePid $mp22a.Id -StartFileTimeTicks $ticks22a -RunId 't22_run' -ExitUtcTicks $now22 -SavesSettledUtcTicks $now22
            if ([System.IO.File]::Exists($mg22)) { [System.IO.File]::Delete($mg22) }
            if ([System.IO.File]::Exists($ha22)) { [System.IO.File]::Delete($ha22) }

            $stRes22a = Invoke-PsSync -ScriptPath $CpLockPs1 -ArgList @('status', '-Json', '-BrokerRoot', $b22, '-GameProcessName', $MockProcName, '-SavedGamesDir', $sd22, '-CooldownSeconds', '30')
            Assert-Equal $stRes22a.ExitCode 0 "22a cp_lock status failed: $($stRes22a.Stderr)"
            $stObj22a = $stRes22a.Stdout | ConvertFrom-Json
            Assert-Equal $stObj22a.unmanaged_game_running $false '22a last_managed_exit match must not be flagged unmanaged in cp_lock'
            Assert-True (-not [System.IO.File]::Exists($ha22)) '22a cp_lock must not write human_activity.json for last_managed_exit match'

            $wHa22a = Write-CpHumanActivityIfUnmanaged -StateDir $st22 -GameProcessName $MockProcName -CooldownSeconds 30
            Assert-Equal $wHa22a $false '22a Write-CpHumanActivityIfUnmanaged must return false for last_managed_exit match'
            Assert-True (-not [System.IO.File]::Exists($ha22)) '22a CpGitlCommon must not write human_activity.json for last_managed_exit match'

            $dep22a = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $sr22, '-GameDir', $gd22, '-ModFolderName', 'TestMod', '-DryRun', '-GameProcessName', $MockProcName, '-BrokerRoot', $b22, '-SavedGamesDir', $sd22, '-CooldownSeconds', '30')
            Assert-Equal $dep22a.ExitCode 21 '22a deploy must still refuse while managed process is exiting'
            Assert-True (-not [System.IO.File]::Exists($ha22)) '22a deploy_to_gamedir must not stamp human_activity.json for last_managed_exit match'
        } finally {
            if (-not $mp22a.HasExited) { $mp22a.Kill(); [void]$mp22a.WaitForExit(3000) }
        }

        # 22b. Rapidly exiting managed process race must NEVER stamp human_activity.json with start_ticks == 0
        if ([System.IO.File]::Exists($ha22)) { [System.IO.File]::Delete($ha22) }
        $mp22b = Start-Process -FilePath $MockExePath -ArgumentList '250' -PassThru -WindowStyle Hidden
        [void]$TrackedProcs.Add($mp22b)
        $ticks22b = Get-CpProcessCreationTicks -TargetPid $mp22b.Id
        if ($ticks22b -gt 0) {
            Write-CpManagedGameRecord -RecordPath $mg22 -GamePid $mp22b.Id -StartFileTimeTicks $ticks22b -ExePath $MockExePath -RunId 't22b_run'
            $now22b = [DateTime]::UtcNow.Ticks
            Write-CpLastManagedExit -RecordPath $lme22 -GamePid $mp22b.Id -StartFileTimeTicks $ticks22b -RunId 't22b_run' -ExitUtcTicks $now22b -SavesSettledUtcTicks $now22b
        }
        $sw22b = [System.Diagnostics.Stopwatch]::StartNew()
        while ($sw22b.ElapsedMilliseconds -lt 600) {
            $null = Write-CpHumanActivityIfUnmanaged -StateDir $st22 -GameProcessName $MockProcName -CooldownSeconds 30
            Start-Sleep -Milliseconds 30
        }
        [void]$mp22b.WaitForExit(3000)
        Assert-True (-not [System.IO.File]::Exists($ha22)) '22b dying managed process must never stamp human_activity.json'

        # 22c. Control: genuinely alive unmanaged process IS flagged and stamped with start_ticks > 0
        if ([System.IO.File]::Exists($mg22)) { [System.IO.File]::Delete($mg22) }
        if ([System.IO.File]::Exists($lme22)) { [System.IO.File]::Delete($lme22) }
        if ([System.IO.File]::Exists($ha22)) { [System.IO.File]::Delete($ha22) }
        $mp22c = Start-Process -FilePath $MockExePath -ArgumentList '15000' -PassThru -WindowStyle Hidden
        [void]$TrackedProcs.Add($mp22c)
        Start-Sleep -Milliseconds 150
        try {
            $wHa22c = Write-CpHumanActivityIfUnmanaged -StateDir $st22 -GameProcessName $MockProcName -CooldownSeconds 30
            Assert-Equal $wHa22c $true '22c genuinely alive unmanaged process must return true'
            Assert-True ([System.IO.File]::Exists($ha22)) '22c human_activity.json must be written for unmanaged process'
            $haObj22c = Get-Content -LiteralPath $ha22 -Raw -Encoding UTF8 | ConvertFrom-Json
            Assert-Equal ([int]$haObj22c.last_seen_unmanaged_pid) $mp22c.Id '22c stamped unmanaged PID must match'
            Assert-True ([int64]$haObj22c.last_seen_unmanaged_start_ticks -gt 0) '22c stamped unmanaged start_ticks must be > 0'
        } finally {
            if (-not $mp22c.HasExited) { $mp22c.Kill(); [void]$mp22c.WaitForExit(3000) }
        }
    }

    # -----------------------------------------------------------------------
    # Test 23: Concurrent File.Replace Storm & Fail-Closed Ownership Guards
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 23: Concurrent File.Replace Storm & Fail-Closed Ownership Guards' {
        $commonModulePath = Join-Path $ToolsDir 'CpGitlCommon.psm1'
        Import-Module $commonModulePath -DisableNameChecking -Force
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem

        if (-not ([System.Management.Automation.PSTypeName]'TestFileLockHelper').Type) {
            $lockHelperCs = @'
using System;
using System.IO;
using System.Threading;
public static class TestFileLockHelper {
    public static void ReleaseStreamAfterMs(FileStream fs, int delayMs) {
        Thread t = new Thread(delegate() {
            try {
                Thread.Sleep(delayMs);
            } finally {
                try { fs.Dispose(); } catch {}
            }
        });
        t.IsBackground = true;
        t.Start();
    }
}
'@
            Add-Type -TypeDefinition $lockHelperCs -Language CSharp
        }

        # -------------------------------------------------------------------
        # 23a. Concurrent File.Replace storm on live managed game
        # -------------------------------------------------------------------
        $b23a  = Assert-InSandbox (Join-Path $SandboxRoot 't23a_broker')
        $st23a = Assert-InSandbox (Join-Path $b23a 'state')
        $wt23a = Assert-InSandbox (Join-Path $SandboxRoot 't23a_wt')
        $gd23a = Assert-InSandbox (Join-Path $SandboxRoot 't23a_gd')
        $sd23a = Assert-InSandbox (Join-Path $SandboxRoot 't23a_saves')
        $sr23a = Assert-InSandbox (Join-Path $SandboxRoot 't23a_src')
        foreach ($d in @($b23a, $st23a, $wt23a, $gd23a, $sd23a, (Join-Path $sr23a 'r6\scripts\TestMod'))) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }
        [System.IO.File]::WriteAllText((Join-Path $sr23a 'r6\scripts\TestMod\Main.reds'), '// t23a')
        $mg23a  = Assert-InSandbox (Join-Path $st23a 'managed_game.json')
        $lme23a = Assert-InSandbox (Join-Path $st23a 'last_managed_exit.json')
        $ha23a  = Assert-InSandbox (Join-Path $st23a 'human_activity.json')

        $ready23a  = Assert-InSandbox (Join-Path $SandboxRoot 't23a_ready.flag')
        $stop23a   = Assert-InSandbox (Join-Path $SandboxRoot 't23a_stop.flag')
        $count23a  = Assert-InSandbox (Join-Path $SandboxRoot 't23a_count.txt')
        $worker23a = Assert-InSandbox (Join-Path $SandboxRoot 't23a_storm_worker.ps1')

        $mp23a = Start-Process -FilePath $MockExePath -ArgumentList '30000' -PassThru -WindowStyle Hidden
        [void]$TrackedProcs.Add($mp23a)
        Start-Sleep -Milliseconds 150
        $wProc23a = $null
        try {
            $ticks23a = Get-CpProcessCreationTicks -TargetPid $mp23a.Id
            Assert-True ($ticks23a -gt 0) '23a managed creation ticks must be > 0'
            Write-CpManagedGameRecord -RecordPath $mg23a -GamePid $mp23a.Id -StartFileTimeTicks $ticks23a -ExePath $MockExePath -RunId 't23a_storm'
            $now23a = [DateTime]::UtcNow.Ticks
            Write-CpLastManagedExit -RecordPath $lme23a -GamePid 999991 -StartFileTimeTicks 12345 -RunId 't23a_prev' -ExitUtcTicks $now23a -SavesSettledUtcTicks $now23a

            $worker23aCode = @'
param(
    [string]$ModulePath,
    [string]$MgPath,
    [string]$LmePath,
    [int]$GamePid,
    [int64]$GameTicks,
    [string]$ReadyFlag,
    [string]$StopFlag,
    [string]$CountFile
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module $ModulePath -DisableNameChecking -Force
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$iters = 0
while ((-not [System.IO.File]::Exists($StopFlag)) -and ($sw.Elapsed.TotalSeconds -lt 25)) {
    Update-CpManagedGameHeartbeat -RecordPath $MgPath -GamePid $GamePid -StartFileTimeTicks $GameTicks
    $t = [DateTime]::UtcNow.Ticks
    Write-CpJsonAtomic -Path $LmePath -Object ([ordered]@{
        schemaVersion           = 1
        pid                     = 999991
        start_time_utc_ticks    = 12345
        run_id                  = 't23a_prev'
        exit_utc_ticks          = $t
        saves_settled_utc_ticks = $t
    }) -Depth 4
    $iters++
    if ($iters -eq 1) {
        [System.IO.File]::WriteAllText($ReadyFlag, 'ready')
    }
}
[System.IO.File]::WriteAllText($CountFile, [string]$iters)
'@
            [System.IO.File]::WriteAllText($worker23a, $worker23aCode)
            $wProc23a = Start-TrackedPs -ArgList @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $worker23a,
                '-ModulePath', $commonModulePath,
                '-MgPath', $mg23a,
                '-LmePath', $lme23a,
                '-GamePid', ([string]$mp23a.Id),
                '-GameTicks', ([string]$ticks23a),
                '-ReadyFlag', $ready23a,
                '-StopFlag', $stop23a,
                '-CountFile', $count23a
            ) -RedirectStdout
            $wOut23a = $wProc23a.StandardOutput.ReadToEndAsync()
            $wErr23a = $wProc23a.StandardError.ReadToEndAsync()

            $waitReady23a = [System.Diagnostics.Stopwatch]::StartNew()
            while ((-not [System.IO.File]::Exists($ready23a)) -and ($waitReady23a.ElapsedMilliseconds -lt 10000)) {
                if ($wProc23a.HasExited) {
                    throw ("23a storm worker exited early (code={0}): {1}" -f $wProc23a.ExitCode, $wErr23a.GetAwaiter().GetResult())
                }
                Start-Sleep -Milliseconds 25
            }
            Assert-True ([System.IO.File]::Exists($ready23a)) '23a storm worker failed to reach ready state'

            # Concurrent Write-CpHumanActivityIfUnmanaged probes under storm
            for ($i = 0; $i -lt 25; $i++) {
                $wHa23a = Write-CpHumanActivityIfUnmanaged -StateDir $st23a -GameProcessName $MockProcName -CooldownSeconds 30
                Assert-Equal $wHa23a $false "23a Write-CpHumanActivityIfUnmanaged iter $i must return false under File.Replace storm"
                Assert-True (-not [System.IO.File]::Exists($ha23a)) "23a iter $i must not create human_activity.json"
            }

            # Concurrent cp_lock.ps1 status -Json under storm
            for ($s = 0; $s -lt 2; $s++) {
                $stRes23a = Invoke-CpLockSync -ArgList @('status', '-Json', '-BrokerRoot', $b23a, '-SavedGamesDir', $sd23a, '-GameProcessName', $MockProcName, '-CooldownSeconds', '30')
                Assert-Equal $stRes23a.ExitCode 0 "23a status iter $s failed: $($stRes23a.Stderr)"
                $stObj23a = $stRes23a.Stdout | ConvertFrom-Json
                Assert-Equal $stObj23a.unmanaged_game_running $false "23a status iter $s must report unmanaged_game_running=false"
                Assert-Equal $stObj23a.human_cooldown_active $false "23a status iter $s must report human_cooldown_active=false"
                Assert-True (-not [System.IO.File]::Exists($ha23a)) "23a status iter $s must not create human_activity.json"
            }

            # Concurrent cp_lock.ps1 run -LockProfile tts_gpu_gen under storm -> exit 0
            $rTts23a = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt23a, '-BrokerRoot', $b23a, '-SavedGamesDir', $sd23a, '-GameProcessName', $MockProcName, '-CooldownSeconds', '30', '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'T23A_TTS_OK')
            Assert-Equal $rTts23a.ExitCode 0 "23a tts_gpu_gen under storm must exit 0 (stderr=$($rTts23a.Stderr))"
            Assert-True ($rTts23a.Stdout -match 'T23A_TTS_OK') "23a tts_gpu_gen expected T23A_TTS_OK, got: $($rTts23a.Stdout)"
            Assert-True (-not [System.IO.File]::Exists($ha23a)) '23a tts_gpu_gen under storm must not create human_activity.json'

            # Concurrent deploy_to_gamedir.ps1 -DryRun under storm -> exit 21 (live game), 0 human_activity.json
            $rDep23a = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $sr23a, '-GameDir', $gd23a, '-ModFolderName', 'TestMod', '-DryRun', '-GameProcessName', $MockProcName, '-BrokerRoot', $b23a, '-SavedGamesDir', $sd23a, '-CooldownSeconds', '30')
            Assert-Equal $rDep23a.ExitCode 21 "23a deploy -DryRun while managed game runs must exit 21 (stderr=$($rDep23a.Stderr))"
            Assert-True (-not [System.IO.File]::Exists($ha23a)) '23a deploy -DryRun under storm must not create human_activity.json'

            # Stop storm worker cleanly and verify storm ran + intact exe_path/run_id
            [System.IO.File]::WriteAllText($stop23a, 'stop')
            Assert-True ($wProc23a.WaitForExit(10000)) '23a storm worker did not exit after stop sentinel'
            Assert-Equal $wProc23a.ExitCode 0 ("23a storm worker failed (err={0})" -f $wErr23a.GetAwaiter().GetResult())
            $null = $wOut23a.GetAwaiter().GetResult()
            $stormIters23a = [int](Get-Content -LiteralPath $count23a -Raw).Trim()
            Assert-True ($stormIters23a -ge 15) "23a expected >= 15 File.Replace storm iterations, got $stormIters23a"
            Assert-True (-not [System.IO.File]::Exists($ha23a)) '23a zero human_activity.json files expected after storm'

            $mgAfter23a = Read-CpJsonShared -Path $mg23a
            Assert-Equal $mgAfter23a.Status 'Ok' "23a managed_game.json read after storm failed: $($mgAfter23a.Error)"
            Assert-Equal ([string]$mgAfter23a.Value.exe_path) $MockExePath '23a managed_game.json exe_path must stay intact'
            Assert-Equal ([string]$mgAfter23a.Value.run_id) 't23a_storm' '23a managed_game.json run_id must stay intact'
            Assert-True (-not $mp23a.HasExited) '23a managed process must remain alive'
        } finally {
            try { [System.IO.File]::WriteAllText($stop23a, 'stop') } catch {}
            if ($null -ne $wProc23a -and -not $wProc23a.HasExited) {
                if (-not $wProc23a.WaitForExit(3000)) {
                    try { $wProc23a.Kill(); [void]$wProc23a.WaitForExit(2000) } catch {}
                }
            }
            if (-not $mp23a.HasExited) { $mp23a.Kill(); [void]$mp23a.WaitForExit(3000) }
        }

        # -------------------------------------------------------------------
        # 23b. Transient (~60ms) vs persistent FileShare.None lock on managed_game.json
        # -------------------------------------------------------------------
        $b23b  = Assert-InSandbox (Join-Path $SandboxRoot 't23b_broker')
        $st23b = Assert-InSandbox (Join-Path $b23b 'state')
        $wt23b = Assert-InSandbox (Join-Path $SandboxRoot 't23b_wt')
        $gd23b = Assert-InSandbox (Join-Path $SandboxRoot 't23b_gd')
        $sd23b = Assert-InSandbox (Join-Path $SandboxRoot 't23b_saves')
        $sr23b = Assert-InSandbox (Join-Path $SandboxRoot 't23b_src')
        foreach ($d in @($b23b, $st23b, $wt23b, $gd23b, $sd23b, (Join-Path $sr23b 'r6\scripts\TestMod'))) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }
        [System.IO.File]::WriteAllText((Join-Path $sr23b 'r6\scripts\TestMod\Main.reds'), '// t23b')
        $mg23b  = Assert-InSandbox (Join-Path $st23b 'managed_game.json')
        $ha23b  = Assert-InSandbox (Join-Path $st23b 'human_activity.json')

        $ready23b  = Assert-InSandbox (Join-Path $SandboxRoot 't23b_pulse_ready.flag')
        $stop23b   = Assert-InSandbox (Join-Path $SandboxRoot 't23b_pulse_stop.flag')
        $pulser23b = Assert-InSandbox (Join-Path $SandboxRoot 't23b_pulser.ps1')

        $mp23b = Start-Process -FilePath $MockExePath -ArgumentList '30000' -PassThru -WindowStyle Hidden
        [void]$TrackedProcs.Add($mp23b)
        Start-Sleep -Milliseconds 150
        $pProc23b = $null
        $fsT1 = $null
        $fsT2 = $null
        $fsPersist = $null
        try {
            $ticks23b = Get-CpProcessCreationTicks -TargetPid $mp23b.Id
            Assert-True ($ticks23b -gt 0) '23b managed creation ticks must be > 0'
            Write-CpManagedGameRecord -RecordPath $mg23b -GamePid $mp23b.Id -StartFileTimeTicks $ticks23b -ExePath $MockExePath -RunId 't23b_lock'

            # 23b-1a: Short FileShare.None hold (~60ms) released mid-retry resolves Ok in Read-CpJsonShared
            $fsT1 = [System.IO.File]::Open($mg23b, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            $swT1 = [System.Diagnostics.Stopwatch]::StartNew()
            [TestFileLockHelper]::ReleaseStreamAfterMs($fsT1, 60)
            $rT1 = Read-CpJsonShared -Path $mg23b
            $swT1.Stop()
            Assert-Equal $rT1.Status 'Ok' "23b-1a transient 60ms FileShare.None hold must resolve Ok (got $($rT1.Status): $($rT1.Error))"
            Assert-Equal ([string]$rT1.Value.run_id) 't23b_lock' '23b-1a parsed run_id matches'
            Assert-True ($swT1.ElapsedMilliseconds -ge 45 -and $swT1.ElapsedMilliseconds -lt 2000) "23b-1a unexpected retry duration: $($swT1.ElapsedMilliseconds)ms"

            # 23b-1b: Short FileShare.None hold (~60ms) released mid-retry resolves managed ownership in Write-CpHumanActivityIfUnmanaged
            $fsT2 = [System.IO.File]::Open($mg23b, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            $swT2 = [System.Diagnostics.Stopwatch]::StartNew()
            [TestFileLockHelper]::ReleaseStreamAfterMs($fsT2, 60)
            $wHa23b1 = Write-CpHumanActivityIfUnmanaged -StateDir $st23b -GameProcessName $MockProcName -CooldownSeconds 30
            $swT2.Stop()
            Assert-Equal $wHa23b1 $false '23b-1b transient 60ms lock must still resolve managed ownership (Blocked=false)'
            Assert-True ($swT2.ElapsedMilliseconds -ge 45 -and $swT2.ElapsedMilliseconds -lt 2000) "23b-1b unexpected retry duration: $($swT2.ElapsedMilliseconds)ms"
            Assert-True (-not [System.IO.File]::Exists($ha23b)) '23b-1b transient lock must create 0 human_activity.json'

            # 23b-1c: Out-of-process cp_lock.ps1 recovers under transient FileShare.None pulses (30ms hold / 75ms release)
            $pulserCode = @'
param(
    [string]$TargetPath,
    [string]$ReadyFlag,
    [string]$StopFlag
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$first = $true
while ((-not [System.IO.File]::Exists($StopFlag)) -and ($sw.Elapsed.TotalSeconds -lt 20)) {
    $fs = $null
    try {
        $fs = [System.IO.File]::Open($TargetPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        if ($first) {
            [System.IO.File]::WriteAllText($ReadyFlag, 'ready')
            $first = $false
        }
        Start-Sleep -Milliseconds 30
    } catch {
        Start-Sleep -Milliseconds 10
    } finally {
        if ($null -ne $fs) {
            try { $fs.Dispose() } catch {}
        }
    }
    Start-Sleep -Milliseconds 75
}
'@
            [System.IO.File]::WriteAllText($pulser23b, $pulserCode)
            $pProc23b = Start-TrackedPs -ArgList @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $pulser23b,
                '-TargetPath', $mg23b,
                '-ReadyFlag', $ready23b,
                '-StopFlag', $stop23b
            ) -RedirectStdout
            $pErr23b = $pProc23b.StandardError.ReadToEndAsync()
            $waitPulse = [System.Diagnostics.Stopwatch]::StartNew()
            while ((-not [System.IO.File]::Exists($ready23b)) -and ($waitPulse.ElapsedMilliseconds -lt 10000)) {
                if ($pProc23b.HasExited) {
                    throw ("23b-1c pulser exited early (code={0}): {1}" -f $pProc23b.ExitCode, $pErr23b.GetAwaiter().GetResult())
                }
                Start-Sleep -Milliseconds 20
            }
            Assert-True ([System.IO.File]::Exists($ready23b)) '23b-1c pulser failed to reach ready state'

            $rPulse23b = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt23b, '-BrokerRoot', $b23b, '-SavedGamesDir', $sd23b, '-GameProcessName', $MockProcName, '-CooldownSeconds', '30', '-AcquireTimeoutSeconds', '10', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'T23B_PULSE_OK')
            Assert-Equal $rPulse23b.ExitCode 0 "23b-1c cp_lock under transient FileShare.None pulses must exit 0 (stderr=$($rPulse23b.Stderr))"
            Assert-True ($rPulse23b.Stdout -match 'T23B_PULSE_OK') "23b-1c expected T23B_PULSE_OK, got: $($rPulse23b.Stdout)"
            Assert-True (-not [System.IO.File]::Exists($ha23b)) '23b-1c transient pulses must not create human_activity.json'

            [System.IO.File]::WriteAllText($stop23b, 'stop')
            Assert-True ($pProc23b.WaitForExit(5000)) '23b-1c pulser did not exit cleanly'

            # 23b-2: Persistent FileShare.None hold exceeding retry budget -> fail-closed exit 21 without stamping human_activity.json or killing process
            $fsPersist = [System.IO.File]::Open($mg23b, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            try {
                $swP1 = [System.Diagnostics.Stopwatch]::StartNew()
                $rReadP = Read-CpJsonShared -Path $mg23b
                $swP1.Stop()
                Assert-Equal $rReadP.Status 'IoError' "23b-2 persistent lock Read-CpJsonShared must return IoError (got $($rReadP.Status))"
                Assert-True ($swP1.ElapsedMilliseconds -lt 2000) "23b-2 Read-CpJsonShared took too long: $($swP1.ElapsedMilliseconds)ms"

                $swP2 = [System.Diagnostics.Stopwatch]::StartNew()
                $wHa23b2 = Write-CpHumanActivityIfUnmanaged -StateDir $st23b -GameProcessName $MockProcName -CooldownSeconds 30
                $swP2.Stop()
                Assert-Equal $wHa23b2 $false '23b-2 persistent lock Write-CpHumanActivityIfUnmanaged must return false'
                Assert-True ($swP2.ElapsedMilliseconds -lt 2000) "23b-2 Write-CpHumanActivityIfUnmanaged took too long: $($swP2.ElapsedMilliseconds)ms"
                Assert-True (-not [System.IO.File]::Exists($ha23b)) '23b-2 Write-CpHumanActivityIfUnmanaged must not create human_activity.json'

                $stRes23b = Invoke-CpLockSync -ArgList @('status', '-Json', '-BrokerRoot', $b23b, '-SavedGamesDir', $sd23b, '-GameProcessName', $MockProcName, '-CooldownSeconds', '30')
                Assert-Equal $stRes23b.ExitCode 0 "23b-2 status failed: $($stRes23b.Stderr)"
                $stObj23b = $stRes23b.Stdout | ConvertFrom-Json
                Assert-Equal $stObj23b.unmanaged_game_running $false '23b-2 status under persistent lock must report unmanaged_game_running=false'
                Assert-True (-not [System.IO.File]::Exists($ha23b)) '23b-2 status must not create human_activity.json'

                $swP3 = [System.Diagnostics.Stopwatch]::StartNew()
                $rTtsP = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt23b, '-BrokerRoot', $b23b, '-SavedGamesDir', $sd23b, '-GameProcessName', $MockProcName, '-CooldownSeconds', '30', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
                $swP3.Stop()
                Assert-Equal $rTtsP.ExitCode 21 "23b-2 cp_lock tts_gpu_gen under persistent lock must fail closed exit 21 (stderr=$($rTtsP.Stderr))"
                Assert-True ($swP3.ElapsedMilliseconds -lt 10000) "23b-2 cp_lock tts_gpu_gen hung: $($swP3.ElapsedMilliseconds)ms"
                Assert-True (-not [System.IO.File]::Exists($ha23b)) '23b-2 cp_lock tts_gpu_gen must not stamp human_activity.json'
                Assert-True (-not $mp23b.HasExited) '23b-2 cp_lock tts_gpu_gen must not kill live process'

                $swP4 = [System.Diagnostics.Stopwatch]::StartNew()
                $rGitlP = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt23b, '-BrokerRoot', $b23b, '-GameDir', $gd23b, '-SavedGamesDir', $sd23b, '-GameProcessName', $MockProcName, '-CooldownSeconds', '30', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
                $swP4.Stop()
                Assert-Equal $rGitlP.ExitCode 21 "23b-2 cp_lock gitl_live_test under persistent lock must fail closed exit 21 (stderr=$($rGitlP.Stderr))"
                Assert-True ($swP4.ElapsedMilliseconds -lt 10000) "23b-2 cp_lock gitl_live_test hung: $($swP4.ElapsedMilliseconds)ms"
                Assert-True (-not [System.IO.File]::Exists($ha23b)) '23b-2 cp_lock gitl_live_test must not stamp human_activity.json'
                Assert-True (-not $mp23b.HasExited) '23b-2 cp_lock gitl_live_test must not kill live process'

                $swP5 = [System.Diagnostics.Stopwatch]::StartNew()
                $rDepP = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $sr23b, '-GameDir', $gd23b, '-ModFolderName', 'TestMod', '-DryRun', '-GameProcessName', $MockProcName, '-BrokerRoot', $b23b, '-SavedGamesDir', $sd23b, '-CooldownSeconds', '30')
                $swP5.Stop()
                Assert-Equal $rDepP.ExitCode 21 "23b-2 deploy -DryRun under persistent lock must fail closed exit 21 (stderr=$($rDepP.Stderr))"
                Assert-True ($swP5.ElapsedMilliseconds -lt 10000) "23b-2 deploy -DryRun hung: $($swP5.ElapsedMilliseconds)ms"
                Assert-True (-not [System.IO.File]::Exists($ha23b)) '23b-2 deploy -DryRun must not stamp human_activity.json'
                Assert-True (-not $mp23b.HasExited) '23b-2 deploy -DryRun must not kill live process'
            } finally {
                if ($null -ne $fsPersist) {
                    try { $fsPersist.Dispose() } catch {}
                    $fsPersist = $null
                }
            }
        } finally {
            try { [System.IO.File]::WriteAllText($stop23b, 'stop') } catch {}
            if ($null -ne $fsT1) { try { $fsT1.Dispose() } catch {} }
            if ($null -ne $fsT2) { try { $fsT2.Dispose() } catch {} }
            if ($null -ne $fsPersist) { try { $fsPersist.Dispose() } catch {} }
            if ($null -ne $pProc23b -and -not $pProc23b.HasExited) {
                if (-not $pProc23b.WaitForExit(3000)) {
                    try { $pProc23b.Kill(); [void]$pProc23b.WaitForExit(2000) } catch {}
                }
            }
            if (-not $mp23b.HasExited) { $mp23b.Kill(); [void]$mp23b.WaitForExit(3000) }
        }

        # -------------------------------------------------------------------
        # 23c. Fail-closed unmanaged (corrupt/missing managed_game.json) & HUMAN_SAVE_GUARD
        # -------------------------------------------------------------------
        $b23c   = Assert-InSandbox (Join-Path $SandboxRoot 't23c_broker')
        $st23c  = Assert-InSandbox (Join-Path $b23c 'state')
        $jDir23c = Assert-InSandbox (Join-Path $b23c 'saves')
        $wt23c  = Assert-InSandbox (Join-Path $SandboxRoot 't23c_wt')
        $gd23c  = Assert-InSandbox (Join-Path $SandboxRoot 't23c_gd')
        $sd23c  = Assert-InSandbox (Join-Path $SandboxRoot 't23c_saves')
        $sr23c  = Assert-InSandbox (Join-Path $SandboxRoot 't23c_src')
        $auto0c = Assert-InSandbox (Join-Path $sd23c 'AutoSave-0')
        $man901c = Assert-InSandbox (Join-Path $sd23c 'ManualSave-901')
        foreach ($d in @($b23c, $st23c, $jDir23c, $wt23c, $gd23c, $sd23c, $auto0c, $man901c, (Join-Path $sr23c 'r6\scripts\TestMod'))) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }
        [System.IO.File]::WriteAllText((Join-Path $sr23c 'r6\scripts\TestMod\Main.reds'), '// t23c')

        $mg23c  = Assert-InSandbox (Join-Path $st23c 'managed_game.json')
        $lme23c = Assert-InSandbox (Join-Path $st23c 'last_managed_exit.json')
        $ha23c  = Assert-InSandbox (Join-Path $st23c 'human_activity.json')

        # Seed orphaned active_save_journal.json + backup.zip + human save
        $bakZip23c = Assert-InSandbox (Join-Path $jDir23c 'backup.zip')
        $za23c = [System.IO.Compression.ZipFile]::Open($bakZip23c, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $ent23c = $za23c.CreateEntry('AutoSave-0/sav.dat')
            $swEnt23c = New-Object System.IO.StreamWriter($ent23c.Open())
            $swEnt23c.Write('OLD_BACKUP_23C')
            $swEnt23c.Dispose()
        } finally { $za23c.Dispose() }

        $tRunStart23c  = [DateTime]::UtcNow.AddMinutes(-20)
        $tRunMaxEnd23c = [DateTime]::UtcNow.AddMinutes(-10)
        $humanSave23c  = 'HUMAN_AUTOSAVE_23C'
        [System.IO.File]::WriteAllText((Join-Path $auto0c 'sav.dat'), $humanSave23c)
        [System.IO.File]::WriteAllText((Join-Path $man901c 'sav.dat'), 'STAGED_23C')
        [System.IO.File]::SetLastWriteTimeUtc((Join-Path $auto0c 'sav.dat'), $tRunStart23c.AddMinutes(1))
        [System.IO.Directory]::SetLastWriteTimeUtc($auto0c, $tRunStart23c.AddMinutes(1))

        $jPath23c = Assert-InSandbox (Join-Path $jDir23c 'active_save_journal.json')
        $jJson23c = ([ordered]@{
            schemaVersion            = 1
            runId                    = 'orphan_t23c'
            savedGamesDir            = $sd23c
            stagedSlotName           = 'ManualSave-901'
            stagedSlotDir            = $man901c
            preExistingVolatileSaves = @('AutoSave-0')
            backupZipPath            = $bakZip23c
            runStartUtcTicks         = $tRunStart23c.Ticks
            runMaxEndUtcTicks        = $tRunMaxEnd23c.Ticks
        } | ConvertTo-Json)
        [System.IO.File]::WriteAllText($jPath23c, $jJson23c)

        $ready23c1 = Assert-InSandbox (Join-Path $SandboxRoot 't23c1_ready.flag')
        $stop23c1  = Assert-InSandbox (Join-Path $SandboxRoot 't23c1_stop.flag')
        $count23c1 = Assert-InSandbox (Join-Path $SandboxRoot 't23c1_count.txt')
        $ready23c2 = Assert-InSandbox (Join-Path $SandboxRoot 't23c2_ready.flag')
        $stop23c2  = Assert-InSandbox (Join-Path $SandboxRoot 't23c2_stop.flag')
        $count23c2 = Assert-InSandbox (Join-Path $SandboxRoot 't23c2_count.txt')
        $worker23c = Assert-InSandbox (Join-Path $SandboxRoot 't23c_churn_worker.ps1')

        $worker23cCode = @'
param(
    [string]$ModulePath,
    [string]$StateDir,
    [string]$LmePath,
    [string]$ProcName,
    [int]$ChurnHa,
    [string]$ReadyFlag,
    [string]$StopFlag,
    [string]$CountFile
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module $ModulePath -DisableNameChecking -Force
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$iters = 0
while ((-not [System.IO.File]::Exists($StopFlag)) -and ($sw.Elapsed.TotalSeconds -lt 25)) {
    $t = [DateTime]::UtcNow.Ticks
    Write-CpJsonAtomic -Path $LmePath -Object ([ordered]@{
        schemaVersion           = 1
        pid                     = 999992
        start_time_utc_ticks    = 54321
        run_id                  = 't23c_churn'
        exit_utc_ticks          = $t
        saves_settled_utc_ticks = $t
    }) -Depth 4
    if ($ChurnHa -ne 0) {
        $null = Write-CpHumanActivityIfUnmanaged -StateDir $StateDir -GameProcessName $ProcName -CooldownSeconds 30
    }
    $iters++
    if ($iters -eq 1) {
        [System.IO.File]::WriteAllText($ReadyFlag, 'ready')
    }
}
[System.IO.File]::WriteAllText($CountFile, [string]$iters)
'@
        [System.IO.File]::WriteAllText($worker23c, $worker23cCode)

        $mp23c = Start-Process -FilePath $MockExePath -ArgumentList '30000' -PassThru -WindowStyle Hidden
        [void]$TrackedProcs.Add($mp23c)
        Start-Sleep -Milliseconds 150
        $wProc23c1 = $null
        $wProc23c2 = $null
        try {
            # 23c-1: Corrupt managed_game.json + live unmanaged process during last_managed_exit.json churn -> exit 21 + fresh human_activity.json
            [System.IO.File]::WriteAllText($mg23c, '{corrupt_managed_json')
            if ([System.IO.File]::Exists($ha23c)) { [System.IO.File]::Delete($ha23c) }

            $wProc23c1 = Start-TrackedPs -ArgList @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $worker23c,
                '-ModulePath', $commonModulePath,
                '-StateDir', $st23c,
                '-LmePath', $lme23c,
                '-ProcName', $MockProcName,
                '-ChurnHa', '0',
                '-ReadyFlag', $ready23c1,
                '-StopFlag', $stop23c1,
                '-CountFile', $count23c1
            ) -RedirectStdout
            $wErr23c1 = $wProc23c1.StandardError.ReadToEndAsync()
            $wait23c1 = [System.Diagnostics.Stopwatch]::StartNew()
            while ((-not [System.IO.File]::Exists($ready23c1)) -and ($wait23c1.ElapsedMilliseconds -lt 10000)) {
                if ($wProc23c1.HasExited) {
                    throw ("23c-1 churn worker exited early (code={0}): {1}" -f $wProc23c1.ExitCode, $wErr23c1.GetAwaiter().GetResult())
                }
                Start-Sleep -Milliseconds 25
            }
            Assert-True ([System.IO.File]::Exists($ready23c1)) '23c-1 churn worker failed to reach ready state'

            $r23c1Lock = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt23c, '-BrokerRoot', $b23c, '-SavedGamesDir', $sd23c, '-GameProcessName', $MockProcName, '-CooldownSeconds', '30', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
            Assert-Equal $r23c1Lock.ExitCode 21 "23c-1 corrupt managed_game.json must fail closed exit 21 (stderr=$($r23c1Lock.Stderr))"

            $r23c1Dep = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $sr23c, '-GameDir', $gd23c, '-ModFolderName', 'TestMod', '-DryRun', '-GameProcessName', $MockProcName, '-BrokerRoot', $b23c, '-SavedGamesDir', $sd23c, '-CooldownSeconds', '30')
            Assert-Equal $r23c1Dep.ExitCode 21 "23c-1 deploy with corrupt managed_game.json must fail closed exit 21 (stderr=$($r23c1Dep.Stderr))"

            [System.IO.File]::WriteAllText($stop23c1, 'stop')
            Assert-True ($wProc23c1.WaitForExit(10000)) '23c-1 churn worker did not exit cleanly'
            Assert-Equal $wProc23c1.ExitCode 0 ("23c-1 churn worker failed: {0}" -f $wErr23c1.GetAwaiter().GetResult())

            Assert-True ([System.IO.File]::Exists($ha23c)) '23c-1 corrupt managed_game.json must stamp human_activity.json'
            $haRes23c1 = Read-CpJsonShared -Path $ha23c
            Assert-Equal $haRes23c1.Status 'Ok' "23c-1 human_activity.json read failed: $($haRes23c1.Error)"
            Assert-Equal ([int]$haRes23c1.Value.last_seen_unmanaged_pid) $mp23c.Id '23c-1 stamped PID must match unmanaged process'
            Assert-True ([int64]$haRes23c1.Value.last_seen_unmanaged_start_ticks -gt 0) '23c-1 stamped start_ticks must be > 0'
            Assert-True ([int64]$haRes23c1.Value.cooldown_until_utc_ticks -gt [DateTime]::UtcNow.Ticks) '23c-1 cooldown_until_utc_ticks must be in the future'

            # 23c-2: Missing managed_game.json during concurrent last_managed_exit.json + human_activity.json churn preserves monotonic cooldown_until_utc_ticks
            [System.IO.File]::Delete($mg23c)
            $floorCooldownTicks = [DateTime]::UtcNow.AddSeconds(120).Ticks
            $haSeed23c2 = [ordered]@{
                schemaVersion                   = 1
                last_seen_unmanaged_pid         = [int]$haRes23c1.Value.last_seen_unmanaged_pid
                last_seen_unmanaged_start_ticks = [int64]$haRes23c1.Value.last_seen_unmanaged_start_ticks
                last_seen_unmanaged_utc_ticks   = [int64]$haRes23c1.Value.last_seen_unmanaged_utc_ticks
                last_seen_unmanaged_utc         = [string]$haRes23c1.Value.last_seen_unmanaged_utc
                cooldown_until_utc_ticks        = $floorCooldownTicks
                last_source                     = 'process'
            }
            Write-CpJsonAtomic -Path $ha23c -Object $haSeed23c2 -Depth 4

            $wProc23c2 = Start-TrackedPs -ArgList @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $worker23c,
                '-ModulePath', $commonModulePath,
                '-StateDir', $st23c,
                '-LmePath', $lme23c,
                '-ProcName', $MockProcName,
                '-ChurnHa', '1',
                '-ReadyFlag', $ready23c2,
                '-StopFlag', $stop23c2,
                '-CountFile', $count23c2
            ) -RedirectStdout
            $wErr23c2 = $wProc23c2.StandardError.ReadToEndAsync()
            $wait23c2 = [System.Diagnostics.Stopwatch]::StartNew()
            while ((-not [System.IO.File]::Exists($ready23c2)) -and ($wait23c2.ElapsedMilliseconds -lt 10000)) {
                if ($wProc23c2.HasExited) {
                    throw ("23c-2 churn worker exited early (code={0}): {1}" -f $wProc23c2.ExitCode, $wErr23c2.GetAwaiter().GetResult())
                }
                Start-Sleep -Milliseconds 25
            }
            Assert-True ([System.IO.File]::Exists($ready23c2)) '23c-2 churn worker failed to reach ready state'

            $r23c2Lock = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'tts_gpu_gen', '-Worktree', $wt23c, '-BrokerRoot', $b23c, '-SavedGamesDir', $sd23c, '-GameProcessName', $MockProcName, '-CooldownSeconds', '30', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
            Assert-Equal $r23c2Lock.ExitCode 21 "23c-2 missing managed_game.json must fail closed exit 21 (stderr=$($r23c2Lock.Stderr))"

            $r23c2Dep = Invoke-PsSync -ScriptPath $DeployPs1 -ArgList @('-SourceDir', $sr23c, '-GameDir', $gd23c, '-ModFolderName', 'TestMod', '-DryRun', '-GameProcessName', $MockProcName, '-BrokerRoot', $b23c, '-SavedGamesDir', $sd23c, '-CooldownSeconds', '30')
            Assert-Equal $r23c2Dep.ExitCode 21 "23c-2 deploy with missing managed_game.json must fail closed exit 21 (stderr=$($r23c2Dep.Stderr))"

            [System.IO.File]::WriteAllText($stop23c2, 'stop')
            Assert-True ($wProc23c2.WaitForExit(10000)) '23c-2 churn worker did not exit cleanly'
            Assert-Equal $wProc23c2.ExitCode 0 ("23c-2 churn worker failed: {0}" -f $wErr23c2.GetAwaiter().GetResult())
            $churnIters23c2 = [int](Get-Content -LiteralPath $count23c2 -Raw).Trim()
            Assert-True ($churnIters23c2 -ge 10) "23c-2 expected >= 10 concurrent churn iterations, got $churnIters23c2"

            $haRes23c2 = Read-CpJsonShared -Path $ha23c
            Assert-Equal $haRes23c2.Status 'Ok' "23c-2 human_activity.json read failed: $($haRes23c2.Error)"
            Assert-Equal ([int]$haRes23c2.Value.last_seen_unmanaged_pid) $mp23c.Id '23c-2 stamped PID must match unmanaged process'
            Assert-True ([int64]$haRes23c2.Value.last_seen_unmanaged_start_ticks -gt 0) '23c-2 stamped start_ticks must be > 0'
            Assert-True ([int64]$haRes23c2.Value.cooldown_until_utc_ticks -ge $floorCooldownTicks) "23c-2 cooldown_until_utc_ticks must remain monotonic (>= $floorCooldownTicks, got $($haRes23c2.Value.cooldown_until_utc_ticks))"
            Assert-True ([int64]$haRes23c2.Value.last_seen_unmanaged_utc_ticks -ge $tRunStart23c.Ticks) '23c-2 last_seen_unmanaged_utc_ticks must be >= journal runStartUtcTicks'

            # 23c-3: After unmanaged process exits and cooldown elapses, orphaned active_save_journal.json replay fails closed with HUMAN_SAVE_GUARD (exit 23)
            $mp23c.Kill()
            [void]$mp23c.WaitForExit(3000)

            $expiredCooldownTicks = [DateTime]::UtcNow.AddSeconds(-60).Ticks
            $haReplay23c3 = [ordered]@{
                schemaVersion                   = 1
                last_seen_unmanaged_pid         = [int]$haRes23c2.Value.last_seen_unmanaged_pid
                last_seen_unmanaged_start_ticks = [int64]$haRes23c2.Value.last_seen_unmanaged_start_ticks
                last_seen_unmanaged_utc_ticks   = [int64]$haRes23c2.Value.last_seen_unmanaged_utc_ticks
                last_seen_unmanaged_utc         = [string]$haRes23c2.Value.last_seen_unmanaged_utc
                cooldown_until_utc_ticks        = $expiredCooldownTicks
                last_source                     = 'process'
            }
            Write-CpJsonAtomic -Path $ha23c -Object $haReplay23c3 -Depth 4

            $r23c3 = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt23c, '-BrokerRoot', $b23c, '-GameDir', $gd23c, '-SavedGamesDir', $sd23c, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
            Assert-Equal $r23c3.ExitCode 23 "23c-3 orphaned journal with intervening human_activity.json must fail closed exit 23 (stderr=$($r23c3.Stderr))"
            Assert-True ($r23c3.Stderr -match 'HUMAN_SAVE_GUARD') "23c-3 expected HUMAN_SAVE_GUARD diagnostic, got: $($r23c3.Stderr)"
            Assert-Equal (Get-Content -LiteralPath (Join-Path $auto0c 'sav.dat') -Raw) $humanSave23c '23c-3 AutoSave-0 must be preserved'
            Assert-True ([System.IO.File]::Exists($jPath23c)) '23c-3 active_save_journal.json must be preserved'
            Assert-True ([System.IO.File]::Exists($bakZip23c)) '23c-3 backupZip must be preserved'

            # 23c-4: Corrupt human_activity.json on orphaned journal replay also fails closed with HUMAN_SAVE_GUARD (exit 23)
            [System.IO.File]::WriteAllText($ha23c, '{corrupt_human_activity')
            $r23c4 = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt23c, '-BrokerRoot', $b23c, '-GameDir', $gd23c, '-SavedGamesDir', $sd23c, '-GameProcessName', $MockProcName, '-CooldownSeconds', '2', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NO')
            Assert-Equal $r23c4.ExitCode 23 "23c-4 corrupt human_activity.json on journal replay must fail closed exit 23 (stderr=$($r23c4.Stderr))"
            Assert-True ($r23c4.Stderr -match 'HUMAN_SAVE_GUARD') "23c-4 expected HUMAN_SAVE_GUARD diagnostic, got: $($r23c4.Stderr)"
            Assert-Equal (Get-Content -LiteralPath (Join-Path $auto0c 'sav.dat') -Raw) $humanSave23c '23c-4 AutoSave-0 must be preserved'
            Assert-True ([System.IO.File]::Exists($jPath23c)) '23c-4 active_save_journal.json must be preserved'
        } finally {
            try { [System.IO.File]::WriteAllText($stop23c1, 'stop') } catch {}
            try { [System.IO.File]::WriteAllText($stop23c2, 'stop') } catch {}
            if ($null -ne $wProc23c1 -and -not $wProc23c1.HasExited) {
                if (-not $wProc23c1.WaitForExit(3000)) {
                    try { $wProc23c1.Kill(); [void]$wProc23c1.WaitForExit(2000) } catch {}
                }
            }
            if ($null -ne $wProc23c2 -and -not $wProc23c2.HasExited) {
                if (-not $wProc23c2.WaitForExit(3000)) {
                    try { $wProc23c2.Kill(); [void]$wProc23c2.WaitForExit(2000) } catch {}
                }
            }
            if (-not $mp23c.HasExited) { $mp23c.Kill(); [void]$mp23c.WaitForExit(3000) }
        }
    }

    # -----------------------------------------------------------------------
    # Test 24: Pre-Launch UIPI Elevated-Foreground Gate & Transient Retry
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 24: UIPI Pre-Launch Gate & Foreground Retry' {
        Import-Module (Join-Path $ToolsDir 'CpGitlCommon.psm1') -DisableNameChecking -Force

        # 24a. Pure UIPI classification matrix via Test-CpForegroundUipiBlocked + ClassifyForegroundUipi
        $snapNormal = [ordered]@{
            Hwnd               = 0x11111
            WindowTitle        = 'File Explorer'
            ClassName          = 'CabinetWClass'
            Pid                = 4242
            ProcessName        = 'explorer'
            SelfPid            = 1000
            IsElevated         = $false
            IntegrityRid       = 0x2000
            CallerIsElevated   = $false
            CallerIntegrityRid = 0x2000
            Win32Error         = 0
        }
        $snapElevatedVm = [ordered]@{
            Hwnd               = 0x22222
            WindowTitle        = 'Hyper-V Virtual Machine Connection'
            ClassName          = 'WindowsForms10.Window.8.app'
            Pid                = 9876
            ProcessName        = 'vmconnect'
            SelfPid            = 1000
            IsElevated         = $true
            IntegrityRid       = 0x3000
            CallerIsElevated   = $false
            CallerIntegrityRid = 0x2000
            Win32Error         = 0
        }
        $snapAccessDenied = [ordered]@{
            Hwnd               = 0x33333
            WindowTitle        = 'Administrator: Terminal'
            ClassName          = 'CASCADIA_HOSTING_WINDOW_CLASS'
            Pid                = 9877
            ProcessName        = 'WindowsTerminal'
            SelfPid            = 1000
            IsElevated         = $false
            IntegrityRid       = -1
            CallerIsElevated   = $false
            CallerIntegrityRid = 0x2000
            Win32Error         = 5
        }
        $snapGone = [ordered]@{
            Hwnd               = 0x44444
            WindowTitle        = 'ClosingWindow'
            ClassName          = 'TempClass'
            Pid                = 9878
            ProcessName        = ''
            SelfPid            = 1000
            IsElevated         = $false
            IntegrityRid       = -1
            CallerIsElevated   = $false
            CallerIntegrityRid = 0x2000
            Win32Error         = 87
        }
        $snapBothElevated = [ordered]@{
            Hwnd               = 0x55555
            WindowTitle        = 'Elevated Window'
            ClassName          = 'ElevClass'
            Pid                = 9879
            ProcessName        = 'vmconnect'
            SelfPid            = 1000
            IsElevated         = $true
            IntegrityRid       = 0x3000
            CallerIsElevated   = $true
            CallerIntegrityRid = 0x3000
            Win32Error         = 0
        }
        $snapSystemAboveHigh = [ordered]@{
            Hwnd               = 0x66666
            WindowTitle        = 'System Dialog'
            ClassName          = 'SysClass'
            Pid                = 9880
            ProcessName        = 'consent'
            SelfPid            = 1000
            IsElevated         = $true
            IntegrityRid       = 0x4000
            CallerIsElevated   = $true
            CallerIntegrityRid = 0x3000
            Win32Error         = 0
        }

        $uNormal = Test-CpForegroundUipiBlocked -ProbeScript { $snapNormal }
        Assert-Equal $uNormal.IsBlocked $false '24a normal non-elevated foreground must not be blocked'
        Assert-Equal $uNormal.ProcessName 'explorer' '24a normal ProcessName preserved'

        $uElev = Test-CpForegroundUipiBlocked -ProbeScript { $snapElevatedVm }
        Assert-Equal $uElev.IsBlocked $true '24a elevated vmconnect foreground must be blocked'
        Assert-Equal $uElev.Pid 9876 '24a elevated Pid preserved'
        Assert-Equal $uElev.ProcessName 'vmconnect' '24a elevated ProcessName preserved'
        Assert-Equal $uElev.WindowTitle 'Hyper-V Virtual Machine Connection' '24a elevated WindowTitle preserved'
        Assert-Equal $uElev.ClassName 'WindowsForms10.Window.8.app' '24a elevated ClassName preserved'
        Assert-Equal $uElev.IntegrityRid 0x3000 '24a elevated IntegrityRid preserved'
        Assert-True ($uElev.Error -match 'UIPI_FOREGROUND_BLOCKED') "24a expected UIPI_FOREGROUND_BLOCKED in Error, got: $($uElev.Error)"

        $uDenied = Test-CpForegroundUipiBlocked -ProbeScript { $snapAccessDenied }
        Assert-Equal $uDenied.IsBlocked $true '24a ERROR_ACCESS_DENIED while non-elevated must fail closed as blocked'
        Assert-Equal $uDenied.IsElevated $true '24a ERROR_ACCESS_DENIED sets IsElevated=true'
        Assert-Equal $uDenied.Win32Error 5 '24a Win32Error=5 preserved'

        $uGone = Test-CpForegroundUipiBlocked -ProbeScript { $snapGone }
        Assert-Equal $uGone.IsBlocked $false '24a ERROR_INVALID_PARAMETER (87) must not be classified as UIPI-blocked'

        $uBothElev = Test-CpForegroundUipiBlocked -ProbeScript { $snapBothElevated }
        Assert-Equal $uBothElev.IsBlocked $false '24a same-IL elevated caller vs elevated foreground must not be blocked'

        $uSys = Test-CpForegroundUipiBlocked -ProbeScript { $snapSystemAboveHigh }
        Assert-Equal $uSys.IsBlocked $true '24a System IL (0x4000) above High IL (0x3000) caller must be blocked'

        $uZero = Test-CpForegroundUipiBlocked -ProbeScript { [ordered]@{ Hwnd = [IntPtr]::Zero; Pid = 9876; IsElevated = $true; IntegrityRid = 0x3000; CallerIntegrityRid = 0x2000 } }
        Assert-Equal $uZero.IsBlocked $false '24a IntPtr.Zero foreground must not be blocked'

        $uSelf = Test-CpForegroundUipiBlocked -ProbeScript { [ordered]@{ Hwnd = 0x22222; Pid = 1000; SelfPid = 1000; IsElevated = $true; IntegrityRid = 0x3000; CallerIntegrityRid = 0x2000 } }
        Assert-Equal $uSelf.IsBlocked $false '24a same-PID foreground must not be blocked'

        $uIgnored = Test-CpForegroundUipiBlocked -IgnorePid 9876 -ProbeScript { $snapElevatedVm }
        Assert-Equal $uIgnored.IsBlocked $false '24a ignored-PID foreground must not be blocked'

        # Confirm re-probe behavior with injectable zero-sleep callback
        $confirmCalls = [ref]0
        $recordedSleeps = New-Object System.Collections.ArrayList
        $uTransient = Test-CpForegroundUipiBlocked -ConfirmRetryMs 100 -ProbeScript {
            $confirmCalls.Value++
            if ($confirmCalls.Value -eq 1) { return $snapElevatedVm }
            return $snapNormal
        } -SleepScript { param($ms) [void]$recordedSleeps.Add($ms) }
        Assert-Equal $uTransient.IsBlocked $false '24a transient elevated flash clearing on confirm re-probe must not block'
        Assert-Equal $confirmCalls.Value 2 '24a transient confirm must probe exactly twice'
        Assert-Equal $recordedSleeps.Count 1 '24a transient confirm must sleep once'
        Assert-Equal ([int]$recordedSleeps[0]) 100 '24a transient confirm sleep must be 100ms'

        $persistCalls = [ref]0
        $persistSleeps = New-Object System.Collections.ArrayList
        $uPersist = Test-CpForegroundUipiBlocked -ConfirmRetryMs 100 -ProbeScript {
            $persistCalls.Value++
            return $snapElevatedVm
        } -SleepScript { param($ms) [void]$persistSleeps.Add($ms) }
        Assert-Equal $uPersist.IsBlocked $true '24a persistent elevated blocker must remain blocked after confirm'
        Assert-Equal $persistCalls.Value 2 '24a persistent confirm must probe exactly twice'
        Assert-Equal $persistSleeps.Count 1 '24a persistent confirm must sleep once'

        $fastCalls = [ref]0
        $fastSleeps = New-Object System.Collections.ArrayList
        $uFastClear = Test-CpForegroundUipiBlocked -ConfirmRetryMs 100 -ProbeScript {
            $fastCalls.Value++
            return $snapNormal
        } -SleepScript { param($ms) [void]$fastSleeps.Add($ms) }
        Assert-Equal $uFastClear.IsBlocked $false '24a non-elevated foreground returns false immediately'
        Assert-Equal $fastCalls.Value 1 '24a non-elevated foreground must not re-probe'
        Assert-Equal $fastSleeps.Count 0 '24a non-elevated foreground must perform 0 sleeps'

        # 24b. Read-only native Get-CpForegroundWindowInfo structured schema smoke check
        $swLiveUipi = [System.Diagnostics.Stopwatch]::StartNew()
        $liveInfo = Get-CpForegroundWindowInfo
        $swLiveUipi.Stop()
        Assert-True ($null -ne $liveInfo) '24b Get-CpForegroundWindowInfo must return non-null object'
        foreach ($propName in @('IsBlocked','Hwnd','WindowTitle','ClassName','Pid','ProcessName','IsElevated','IntegrityRid','CallerIsElevated','CallerIntegrityRid','Win32Error','Error')) {
            Assert-True ($null -ne $liveInfo.PSObject.Properties[$propName]) "24b missing property $propName"
        }
        Assert-True ($swLiveUipi.ElapsedMilliseconds -lt 500) "24b Get-CpForegroundWindowInfo took $($swLiveUipi.ElapsedMilliseconds)ms (expected < 500ms)"

        # 24c. Direct native fast-return contracts (cb2079 ST8.1c..ST8.3 parity) + injectable retry state machine
        $swFast = [System.Diagnostics.Stopwatch]::StartNew()
        Assert-Equal ([CpGitlNativeV1]::ForceForegroundWindow([IntPtr]::Zero)) $false '24c ForceForegroundWindow(Zero) == false'
        Assert-Equal ([CpGitlNativeV1]::ForceForegroundWindow((New-Object System.IntPtr 0x12345))) $false '24c ForceForegroundWindow(0x12345) == false'
        Assert-Equal ([CpGitlNativeV1]::SendSpacePulse([IntPtr]::Zero, $false)) $false '24c SendSpacePulse(Zero, false) == false'
        Assert-Equal ([CpGitlNativeV1]::SendSpacePulse((New-Object System.IntPtr 0x12345), $false)) $false '24c SendSpacePulse(0x12345, false) == false'
        Assert-Equal ([CpGitlNativeV1]::SendSpacePulse((New-Object System.IntPtr 0x12345), $true)) $false '24c SendSpacePulse(0x12345, true) == false'
        Assert-Equal (Invoke-CpForceForegroundWindow -Hwnd ([IntPtr]::Zero)) $false '24c Invoke-CpForceForegroundWindow(Zero) == false'
        $swFast.Stop()
        Assert-True ($swFast.ElapsedMilliseconds -lt 150) "24c native fast-return calls took $($swFast.ElapsedMilliseconds)ms (expected < 150ms)"

        $fakeHwnd = New-Object System.IntPtr 0x22222
        $noSleep = { param($ms) }

        # Fast-return on Zero HWND
        $rZero = Invoke-CpForceForegroundWindow -Hwnd ([IntPtr]::Zero) -Detailed -IsValidWindowScript { param($w) $true } -SleepScript $noSleep
        Assert-Equal $rZero.Succeeded $false '24c zero_hwnd Succeeded=false'
        Assert-Equal $rZero.Attempts 0 '24c zero_hwnd Attempts=0'
        Assert-Equal $rZero.RetrySleeps 0 '24c zero_hwnd RetrySleeps=0'
        Assert-Equal $rZero.Reason 'zero_hwnd' '24c zero_hwnd Reason'

        # Fast-return on invalid HWND
        $rInv = Invoke-CpForceForegroundWindow -Hwnd $fakeHwnd -Detailed -IsValidWindowScript { param($w) $false } -IsForegroundScript { param($w) $false } -IsResponsiveScript { param($w) $true } -UipiProbeScript { param($w) $snapNormal } -TryActivateScript { param($w) $true } -SleepScript $noSleep
        Assert-Equal $rInv.Succeeded $false '24c invalid_hwnd Succeeded=false'
        Assert-Equal $rInv.Attempts 0 '24c invalid_hwnd Attempts=0'
        Assert-Equal $rInv.RetrySleeps 0 '24c invalid_hwnd RetrySleeps=0'
        Assert-Equal $rInv.Reason 'invalid_hwnd' '24c invalid_hwnd Reason'

        # Fast-return on already foreground
        $rAlready = Invoke-CpForceForegroundWindow -Hwnd $fakeHwnd -Detailed -IsValidWindowScript { param($w) $true } -IsForegroundScript { param($w) $true } -IsResponsiveScript { param($w) $true } -UipiProbeScript { param($w) $snapNormal } -TryActivateScript { param($w) $false } -SleepScript $noSleep
        Assert-Equal $rAlready.Succeeded $true '24c already_foreground Succeeded=true'
        Assert-Equal $rAlready.Attempts 0 '24c already_foreground Attempts=0'
        Assert-Equal $rAlready.RetrySleeps 0 '24c already_foreground RetrySleeps=0'
        Assert-Equal $rAlready.Reason 'already_foreground' '24c already_foreground Reason'

        # Fast-return on unresponsive target HWND
        $rHung = Invoke-CpForceForegroundWindow -Hwnd $fakeHwnd -Detailed -IsValidWindowScript { param($w) $true } -IsForegroundScript { param($w) $false } -IsResponsiveScript { param($w) $false } -UipiProbeScript { param($w) $snapNormal } -TryActivateScript { param($w) $true } -SleepScript $noSleep
        Assert-Equal $rHung.Succeeded $false '24c unresponsive Succeeded=false'
        Assert-Equal $rHung.Attempts 0 '24c unresponsive Attempts=0'
        Assert-Equal $rHung.RetrySleeps 0 '24c unresponsive RetrySleeps=0'
        Assert-Equal $rHung.Reason 'unresponsive' '24c unresponsive Reason'

        # Fast-return on UIPI-elevated foreground blocker (0 attempts, 0 retry sleeps)
        $rUipiBlock = Invoke-CpForceForegroundWindow -Hwnd $fakeHwnd -Detailed -IsValidWindowScript { param($w) $true } -IsForegroundScript { param($w) $false } -IsResponsiveScript { param($w) $true } -UipiProbeScript { param($w) $snapElevatedVm } -TryActivateScript { param($w) $true } -SleepScript $noSleep
        Assert-Equal $rUipiBlock.Succeeded $false '24c uipi_blocked Succeeded=false'
        Assert-Equal $rUipiBlock.Attempts 0 '24c uipi_blocked Attempts=0'
        Assert-Equal $rUipiBlock.RetrySleeps 0 '24c uipi_blocked RetrySleeps=0'
        Assert-Equal $rUipiBlock.Reason 'uipi_blocked' '24c uipi_blocked Reason'
        Assert-Equal $rUipiBlock.UipiInfo.ProcessName 'vmconnect' '24c uipi_blocked UipiInfo populated'

        # Transient non-elevated thief (ShellExperienceHost): fails attempt 1, succeeds attempt 2
        $snapShellToast = [ordered]@{
            Hwnd               = 0x77777
            WindowTitle        = 'New notification'
            ClassName          = 'Windows.UI.Core.CoreWindow'
            Pid                = 5555
            ProcessName        = 'ShellExperienceHost'
            SelfPid            = 1000
            IsElevated         = $false
            IntegrityRid       = 0x2000
            CallerIsElevated   = $false
            CallerIntegrityRid = 0x2000
            Win32Error         = 0
        }
        $actCount = [ref]0
        $fgNow = [ref]$false
        $retrySleepsLog = New-Object System.Collections.ArrayList
        $rTransOk = Invoke-CpForceForegroundWindow -Hwnd $fakeHwnd -MaxAttempts 3 -RetryDelayMs 400 -Detailed `
            -IsValidWindowScript { param($w) $true } `
            -IsForegroundScript { param($w) $fgNow.Value } `
            -IsResponsiveScript { param($w) $true } `
            -UipiProbeScript { param($w) $snapShellToast } `
            -TryActivateScript {
                param($w)
                $actCount.Value++
                if ($actCount.Value -ge 2) {
                    $fgNow.Value = $true
                    return $true
                }
                return $false
            } `
            -SleepScript { param($ms) [void]$retrySleepsLog.Add($ms) }
        Assert-Equal $rTransOk.Succeeded $true '24c transient ShellExperienceHost recovery Succeeded=true'
        Assert-Equal $rTransOk.Attempts 2 '24c transient recovery Attempts=2'
        Assert-Equal $rTransOk.RetrySleeps 1 '24c transient recovery RetrySleeps=1'
        Assert-Equal $rTransOk.Reason 'activated' '24c transient recovery Reason=activated'
        Assert-Equal $retrySleepsLog.Count 1 '24c transient recovery slept once'
        Assert-Equal ([int]$retrySleepsLog[0]) 400 '24c transient recovery sleep=400ms'

        # Non-detailed backwards-compatible bool return on transient recovery
        $actCountBool = [ref]0
        $fgNowBool = [ref]$false
        $rTransBool = Invoke-CpForceForegroundWindow -Hwnd $fakeHwnd -MaxAttempts 3 -RetryDelayMs 400 `
            -IsValidWindowScript { param($w) $true } `
            -IsForegroundScript { param($w) $fgNowBool.Value } `
            -IsResponsiveScript { param($w) $true } `
            -UipiProbeScript { param($w) $snapShellToast } `
            -TryActivateScript {
                param($w)
                $actCountBool.Value++
                if ($actCountBool.Value -ge 2) { $fgNowBool.Value = $true; return $true }
                return $false
            } `
            -SleepScript $noSleep
        Assert-Equal $rTransBool $true '24c non-Detailed bool return on transient recovery'

        # Persistent non-elevated focus thief exhausts all 3 attempts with 2 retry sleeps
        $exhaustSleeps = New-Object System.Collections.ArrayList
        $rExhaust = Invoke-CpForceForegroundWindow -Hwnd $fakeHwnd -MaxAttempts 3 -RetryDelayMs 400 -Detailed `
            -IsValidWindowScript { param($w) $true } `
            -IsForegroundScript { param($w) $false } `
            -IsResponsiveScript { param($w) $true } `
            -UipiProbeScript { param($w) $snapShellToast } `
            -TryActivateScript { param($w) $false } `
            -SleepScript { param($ms) [void]$exhaustSleeps.Add($ms) }
        Assert-Equal $rExhaust.Succeeded $false '24c persistent non-elevated thief Succeeded=false'
        Assert-Equal $rExhaust.Attempts 3 '24c persistent thief Attempts=3'
        Assert-Equal $rExhaust.RetrySleeps 2 '24c persistent thief RetrySleeps=2'
        Assert-Equal $rExhaust.Reason 'retries_exhausted' '24c persistent thief Reason=retries_exhausted'
        Assert-Equal $exhaustSleeps.Count 2 '24c persistent thief slept twice'

        # Mid-retry UIPI elevation aborts immediately before sleeping
        $uipiCallsMid = [ref]0
        $midSleeps = New-Object System.Collections.ArrayList
        $rMidUipi = Invoke-CpForceForegroundWindow -Hwnd $fakeHwnd -MaxAttempts 3 -RetryDelayMs 400 -Detailed `
            -IsValidWindowScript { param($w) $true } `
            -IsForegroundScript { param($w) $false } `
            -IsResponsiveScript { param($w) $true } `
            -UipiProbeScript {
                param($w)
                $uipiCallsMid.Value++
                if ($uipiCallsMid.Value -eq 1) { return $snapShellToast }
                return $snapElevatedVm
            } `
            -TryActivateScript { param($w) $false } `
            -SleepScript { param($ms) [void]$midSleeps.Add($ms) }
        Assert-Equal $rMidUipi.Succeeded $false '24c mid-retry UIPI elevation Succeeded=false'
        Assert-Equal $rMidUipi.Attempts 1 '24c mid-retry UIPI elevation Attempts=1'
        Assert-Equal $rMidUipi.RetrySleeps 0 '24c mid-retry UIPI elevation RetrySleeps=0 (aborts before sleep)'
        Assert-Equal $rMidUipi.Reason 'uipi_blocked' '24c mid-retry UIPI elevation Reason=uipi_blocked'
        Assert-Equal $midSleeps.Count 0 '24c mid-retry UIPI elevation must not sleep'

        # 24d. cp_lock.ps1 pre-launch UIPI gate subprocess verification (isolated per-child env override)
        $b24  = Assert-InSandbox (Join-Path $SandboxRoot 't24_broker')
        $wt24 = Assert-InSandbox (Join-Path $SandboxRoot 't24_wt')
        $gd24 = Assert-InSandbox (Join-Path $SandboxRoot 't24_gd')
        $sd24 = Assert-InSandbox (Join-Path $SandboxRoot 't24_saves')
        foreach ($d in @($b24, $wt24, $gd24, $sd24)) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }

        $elevJson = ($snapElevatedVm | ConvertTo-Json -Compress)
        $normJson = ($snapNormal | ConvertTo-Json -Compress)
        $transArrJson = (@($snapElevatedVm, $snapNormal) | ConvertTo-Json -Compress)

        # 24d-1: gitl_live_test without -Skip Desktop + elevated foreground -> fails fast exit 23 with UIPI_FOREGROUND_BLOCKED
        $r24Block = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt24, '-BrokerRoot', $b24, '-GameDir', $gd24, '-SavedGamesDir', $sd24, '-GameProcessName', $MockProcName, '-CooldownSeconds', '0', '-AcquireTimeoutSeconds', '5', '-Skip', 'Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'SHOULD_NOT_RUN') -Environment @{ CP_LOCK_TEST_UIPI_FG_JSON = $elevJson }
        Assert-Equal $r24Block.ExitCode 23 "24d-1 gitl_live_test elevated foreground must exit 23 (stderr=$($r24Block.Stderr))"
        Assert-True ($r24Block.Stderr -match 'UIPI_FOREGROUND_BLOCKED') "24d-1 expected UIPI_FOREGROUND_BLOCKED diagnostic, got: $($r24Block.Stderr)"
        Assert-True ($r24Block.Stderr -match 'vmconnect') "24d-1 expected vmconnect process name in diagnostic, got: $($r24Block.Stderr)"
        Assert-True ($r24Block.Stdout -notmatch 'SHOULD_NOT_RUN') '24d-1 payload must not execute when UIPI-blocked'

        # 24d-2: gitl_live_test WITH -Skip Desktop + elevated foreground -> bypasses UIPI gate and exits 0
        $r24Skip = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt24, '-BrokerRoot', $b24, '-GameDir', $gd24, '-SavedGamesDir', $sd24, '-GameProcessName', $MockProcName, '-CooldownSeconds', '0', '-AcquireTimeoutSeconds', '5', '-Skip', 'Desktop,Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'SKIP_DESKTOP_OK') -Environment @{ CP_LOCK_TEST_UIPI_FG_JSON = $elevJson }
        Assert-Equal $r24Skip.ExitCode 0 "24d-2 -Skip Desktop must bypass UIPI gate (stderr=$($r24Skip.Stderr))"
        Assert-True ($r24Skip.Stdout -match 'SKIP_DESKTOP_OK') '24d-2 expected SKIP_DESKTOP_OK'

        # 24d-3: blender_mcp_session without -Skip Desktop + elevated foreground -> NEVER triggers UIPI gate
        $r24Blender = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'blender_mcp_session', '-Worktree', $wt24, '-BrokerRoot', $b24, '-GameProcessName', $MockProcName, '-CooldownSeconds', '0', '-AcquireTimeoutSeconds', '5', '-Skip', 'Vram', '-Command', 'cmd.exe', '/c', 'echo', 'BLENDER_NO_UIPI_OK') -Environment @{ CP_LOCK_TEST_UIPI_FG_JSON = $elevJson }
        Assert-True ($r24Blender.Stderr -notmatch 'UIPI_FOREGROUND_BLOCKED') "24d-3 blender_mcp_session must never trigger UIPI gate (stderr=$($r24Blender.Stderr))"
        if ($r24Blender.ExitCode -eq 0) {
            Assert-True ($r24Blender.Stdout -match 'BLENDER_NO_UIPI_OK') '24d-3 expected BLENDER_NO_UIPI_OK when desktop probe passes'
        } else {
            Assert-True ($r24Blender.Stderr -match 'Desktop probe failed') "24d-3 blender_mcp_session unexpected failure exit=$($r24Blender.ExitCode) stderr=$($r24Blender.Stderr)"
        }

        # 24d-4: gitl_live_test without -Skip Desktop + normal non-elevated foreground -> NEVER triggers UIPI gate
        $r24Norm = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt24, '-BrokerRoot', $b24, '-GameDir', $gd24, '-SavedGamesDir', $sd24, '-GameProcessName', $MockProcName, '-CooldownSeconds', '0', '-AcquireTimeoutSeconds', '5', '-Skip', 'Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'NORMAL_FG_OK') -Environment @{ CP_LOCK_TEST_UIPI_FG_JSON = $normJson }
        Assert-True ($r24Norm.Stderr -notmatch 'UIPI_FOREGROUND_BLOCKED') "24d-4 normal non-elevated foreground must never trigger UIPI gate (stderr=$($r24Norm.Stderr))"
        if ($r24Norm.ExitCode -eq 0) {
            Assert-True ($r24Norm.Stdout -match 'NORMAL_FG_OK') '24d-4 expected NORMAL_FG_OK when desktop probe passes'
        } else {
            Assert-True ($r24Norm.Stderr -match 'Desktop probe failed') "24d-4 normal foreground unexpected failure exit=$($r24Norm.ExitCode) stderr=$($r24Norm.Stderr)"
        }

        # 24d-5: gitl_live_test without -Skip Desktop + transient elevated flash clearing on 100ms confirm -> does not block
        $r24Trans = Invoke-CpLockSync -ArgList @('run', '-LockProfile', 'gitl_live_test', '-Worktree', $wt24, '-BrokerRoot', $b24, '-GameDir', $gd24, '-SavedGamesDir', $sd24, '-GameProcessName', $MockProcName, '-CooldownSeconds', '0', '-AcquireTimeoutSeconds', '5', '-Skip', 'Vram,Version,SteamDialog', '-Command', 'cmd.exe', '/c', 'echo', 'TRANSIENT_CLEAR_OK') -Environment @{ CP_LOCK_TEST_UIPI_FG_JSON = $transArrJson }
        Assert-True ($r24Trans.Stderr -notmatch 'UIPI_FOREGROUND_BLOCKED') "24d-5 transient elevated flash clearing on confirm must not trigger UIPI gate (stderr=$($r24Trans.Stderr))"
        if ($r24Trans.ExitCode -eq 0) {
            Assert-True ($r24Trans.Stdout -match 'TRANSIENT_CLEAR_OK') '24d-5 expected TRANSIENT_CLEAR_OK when desktop probe passes'
        } else {
            Assert-True ($r24Trans.Stderr -match 'Desktop probe failed') "24d-5 transient clear unexpected failure exit=$($r24Trans.ExitCode) stderr=$($r24Trans.Stderr)"
        }
    }

    # -----------------------------------------------------------------------
    # Test 25: Shared Invoke-CpAutoSkipSpaceIfNeeded Gating Matrix
    # -----------------------------------------------------------------------
    Run-TestCase 'Test 25: Invoke-CpAutoSkipSpaceIfNeeded Gating Matrix' {
        Import-Module (Join-Path $ToolsDir 'CpGitlCommon.psm1') -DisableNameChecking -Force

        $t25Dir = Assert-InSandbox (Join-Path $SandboxRoot 't25_autoskip')
        [System.IO.Directory]::CreateDirectory($t25Dir) | Out-Null
        $readyPath = Assert-InSandbox (Join-Path $t25Dir 'gitl_ready.json')
        $fakeHwnd = New-Object System.IntPtr 0x54321
        $baseUtc = [DateTime]::SpecifyKind([DateTime]::new(2027, 1, 2, 12, 0, 0), [DateTimeKind]::Utc)
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)

        $writeReady = {
            param([hashtable]$Payload)
            $json = $Payload | ConvertTo-Json -Compress
            [System.IO.File]::WriteAllText($readyPath, $json, $utf8NoBom)
        }

        $pulseLog = New-Object System.Collections.ArrayList
        $mockSendOk = {
            param([IntPtr]$w, [bool]$tryAct)
            [void]$pulseLog.Add([pscustomobject]@{ Hwnd = $w; TryActivate = $tryAct })
            return $true
        }

        # 25a. Critical inMenu=true regression: MUST STILL FIRE when simAdvancing=false && onMainMenu=false
        & $writeReady @{
            simAdvancing     = $false
            onMainMenu       = $false
            inMenu           = $true
            isPreGame        = $false
            inEngagement     = $false
            inInitUser       = $false
            loadingSkipReady = $true
            inInitialLoading = $false
        }
        $pulseLog.Clear()
        $stInMenu = @{}
        $rInMenu = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -NowUtc $baseUtc -State $stInMenu -SendPulseScript $mockSendOk
        Assert-Equal $rInMenu.NeedsSpace $true '25a inMenu=true with loadingSkipReady must set NeedsSpace=true'
        Assert-Equal $rInMenu.Attempted $true '25a inMenu=true with loadingSkipReady must set Attempted=true'
        Assert-Equal $rInMenu.Sent $true '25a inMenu=true with loadingSkipReady must send Space pulse'
        Assert-Equal $rInMenu.Reason 'loading_skip_ready' '25a inMenu=true reason'
        Assert-Equal $pulseLog.Count 1 '25a inMenu=true must invoke SendPulseScript once'
        Assert-Equal $pulseLog[0].Hwnd $fakeHwnd '25a explicit -Hwnd must be forwarded'

        # 25a-2. Patch 2.51 save-load briefing screen: inMenu=true, isPreGame=false, all screen flags false, AllowLoadingSkipPulse=true
        & $writeReady @{
            simAdvancing     = $false
            onMainMenu       = $false
            inMenu           = $true
            isPreGame        = $false
            inEngagement     = $false
            inInitUser       = $false
            loadingSkipReady = $false
            inInitialLoading = $false
        }
        $pulseLog.Clear()
        $stBrief = @{}
        $rBrief = Invoke-CpAutoSkipSpaceIfNeeded -ModDir $t25Dir -Hwnd $fakeHwnd -AllowLoadingSkipPulse $true -NowUtc $baseUtc -State $stBrief -SendPulseScript $mockSendOk
        Assert-Equal $rBrief.NeedsSpace $true '25a-2 briefing inMenu=true + AllowLoadingSkipPulse && !isPreGame NeedsSpace=true'
        Assert-Equal $rBrief.Attempted $true '25a-2 briefing Attempted=true'
        Assert-Equal $rBrief.Sent $true '25a-2 briefing Sent=true'
        Assert-Equal $rBrief.Reason 'allow_loading_skip_post_pregame' '25a-2 briefing Reason'
        Assert-Equal $pulseLog.Count 1 '25a-2 -ModDir resolution must pulse once'

        # 25b. simAdvancing=true suppression (even when every trigger flag + inMenu + AllowLoadingSkipPulse are true)
        & $writeReady @{
            simAdvancing     = $true
            onMainMenu       = $false
            inMenu           = $true
            isPreGame        = $false
            inEngagement     = $true
            inInitUser       = $true
            loadingSkipReady = $true
            inInitialLoading = $true
        }
        $pulseLog.Clear()
        $stSimAdv = @{ SimStalledSinceUtc = $baseUtc.AddSeconds(-10) }
        $rSimAdv = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $true -BootStartUtc ($baseUtc.AddSeconds(-20)) -NowUtc $baseUtc -State $stSimAdv -SendPulseScript $mockSendOk
        Assert-Equal $rSimAdv.NeedsSpace $false '25b simAdvancing=true must suppress NeedsSpace'
        Assert-Equal $rSimAdv.Attempted $false '25b simAdvancing=true must not attempt'
        Assert-Equal $rSimAdv.Sent $false '25b simAdvancing=true must not send'
        Assert-Equal $rSimAdv.Reason 'sim_advancing' '25b simAdvancing=true reason'
        Assert-Equal $stSimAdv['SimStalledSinceUtc'] ([DateTime]::MinValue) '25b simAdvancing=true must reset SimStalledSinceUtc'
        Assert-Equal $pulseLog.Count 0 '25b simAdvancing=true must emit 0 pulses'

        # 25c. onMainMenu=true suppression (even when every trigger flag + AllowLoadingSkipPulse are true)
        & $writeReady @{
            simAdvancing     = $false
            onMainMenu       = $true
            inMenu           = $true
            isPreGame        = $false
            inEngagement     = $true
            inInitUser       = $true
            loadingSkipReady = $true
            inInitialLoading = $true
        }
        $pulseLog.Clear()
        $stMainMenu = @{ SimStalledSinceUtc = $baseUtc.AddSeconds(-10) }
        $rMainMenu = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $true -BootStartUtc ($baseUtc.AddSeconds(-20)) -NowUtc $baseUtc -State $stMainMenu -SendPulseScript $mockSendOk
        Assert-Equal $rMainMenu.NeedsSpace $false '25c onMainMenu=true must suppress NeedsSpace'
        Assert-Equal $rMainMenu.Attempted $false '25c onMainMenu=true must not attempt'
        Assert-Equal $rMainMenu.Sent $false '25c onMainMenu=true must not send'
        Assert-Equal $rMainMenu.Reason 'on_main_menu' '25c onMainMenu=true reason'
        Assert-Equal $stMainMenu['SimStalledSinceUtc'] ([DateTime]::MinValue) '25c onMainMenu=true must reset SimStalledSinceUtc'
        Assert-Equal $pulseLog.Count 0 '25c onMainMenu=true must emit 0 pulses'

        # 25d. Individual screen triggers (isPreGame=true, AllowLoadingSkipPulse=false so only the specific flag fires)
        $triggerCases = @(
            @{ Flag = 'inEngagement';     ExpectedReason = 'in_engagement' },
            @{ Flag = 'inInitUser';       ExpectedReason = 'in_init_user' },
            @{ Flag = 'loadingSkipReady'; ExpectedReason = 'loading_skip_ready' },
            @{ Flag = 'inInitialLoading'; ExpectedReason = 'in_initial_loading' }
        )
        foreach ($tc in $triggerCases) {
            $payload = @{
                simAdvancing     = $false
                onMainMenu       = $false
                inMenu           = $true
                isPreGame        = $true
                inEngagement     = $false
                inInitUser       = $false
                loadingSkipReady = $false
                inInitialLoading = $false
            }
            $payload[$tc.Flag] = $true
            & $writeReady $payload
            $pulseLog.Clear()
            $rTrig = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $false -NowUtc $baseUtc -State @{} -SendPulseScript $mockSendOk
            Assert-Equal $rTrig.NeedsSpace $true "25d $($tc.Flag) NeedsSpace=true"
            Assert-Equal $rTrig.Attempted $true "25d $($tc.Flag) Attempted=true"
            Assert-Equal $rTrig.Sent $true "25d $($tc.Flag) Sent=true"
            Assert-Equal $rTrig.Reason $tc.ExpectedReason "25d $($tc.Flag) Reason"
            Assert-Equal $pulseLog.Count 1 "25d $($tc.Flag) pulses once"
        }

        # Negative control: isPreGame=true, all screen flags false, AllowLoadingSkipPulse=true, no BootStartUtc -> no trigger
        & $writeReady @{
            simAdvancing     = $false
            onMainMenu       = $false
            inMenu           = $true
            isPreGame        = $true
            inEngagement     = $false
            inInitUser       = $false
            loadingSkipReady = $false
            inInitialLoading = $false
        }
        $pulseLog.Clear()
        $rNoTrig = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $true -NowUtc $baseUtc -State @{} -SendPulseScript $mockSendOk
        Assert-Equal $rNoTrig.NeedsSpace $false '25d pregame with no flags and no BootStartUtc must not pulse'
        Assert-Equal $rNoTrig.Reason 'no_trigger' '25d negative control reason'
        Assert-Equal $pulseLog.Count 0 '25d negative control 0 pulses'

        # 25e. >= 3.0s post-pregame sim-stall fallback + reset on simAdvancing, onMainMenu, and isPreGame
        $stallPayload = @{
            simAdvancing     = $false
            onMainMenu       = $false
            inMenu           = $true
            isPreGame        = $false
            inEngagement     = $false
            inInitUser       = $false
            loadingSkipReady = $false
            inInitialLoading = $false
        }
        & $writeReady $stallPayload
        $pulseLog.Clear()
        $stStall = @{}
        $rSt0 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $false -NowUtc $baseUtc -State $stStall -SendPulseScript $mockSendOk
        Assert-Equal $rSt0.NeedsSpace $false '25e t=0.0s must not fire yet'
        Assert-Equal $stStall['SimStalledSinceUtc'] $baseUtc '25e t=0.0s records SimStalledSinceUtc'

        $rSt29 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $false -NowUtc ($baseUtc.AddSeconds(2.9)) -State $stStall -SendPulseScript $mockSendOk
        Assert-Equal $rSt29.NeedsSpace $false '25e t=2.9s (< 3.0s) must not fire'

        $rSt30 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $false -NowUtc ($baseUtc.AddSeconds(3.0)) -State $stStall -SendPulseScript $mockSendOk
        Assert-Equal $rSt30.NeedsSpace $true '25e t=3.0s (>= 3.0s) must set NeedsSpace=true'
        Assert-Equal $rSt30.Attempted $true '25e t=3.0s Attempted=true'
        Assert-Equal $rSt30.Sent $true '25e t=3.0s Sent=true'
        Assert-Equal $rSt30.Reason 'sim_stalled' '25e t=3.0s Reason=sim_stalled'
        Assert-Equal $pulseLog.Count 1 '25e t=3.0s emitted 1 pulse'

        # Reset via simAdvancing=true (even inside 1.5s throttle window!) -> requires fresh 3.0s stall
        & $writeReady @{ simAdvancing = $true; onMainMenu = $false; isPreGame = $false }
        $rReset1 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $false -NowUtc ($baseUtc.AddSeconds(3.5)) -State $stStall -SendPulseScript $mockSendOk
        Assert-Equal $rReset1.Reason 'sim_advancing' '25e simAdvancing inside throttle window still resets stall'
        Assert-Equal $stStall['SimStalledSinceUtc'] ([DateTime]::MinValue) '25e SimStalledSinceUtc reset by simAdvancing'

        & $writeReady $stallPayload
        $rAfter1 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $false -NowUtc ($baseUtc.AddSeconds(5.0)) -State $stStall -SendPulseScript $mockSendOk
        Assert-Equal $rAfter1.NeedsSpace $false '25e fresh stall starts at t=5.0s'
        $rAfter2 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $false -NowUtc ($baseUtc.AddSeconds(7.9)) -State $stStall -SendPulseScript $mockSendOk
        Assert-Equal $rAfter2.NeedsSpace $false '25e t=7.9s (2.9s after reset) must not fire'

        # Reset via onMainMenu=true -> requires fresh 3.0s stall
        & $writeReady @{ simAdvancing = $false; onMainMenu = $true; isPreGame = $false }
        $rReset2 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $false -NowUtc ($baseUtc.AddSeconds(8.0)) -State $stStall -SendPulseScript $mockSendOk
        Assert-Equal $rReset2.Reason 'on_main_menu' '25e onMainMenu resets stall'
        Assert-Equal $stStall['SimStalledSinceUtc'] ([DateTime]::MinValue) '25e SimStalledSinceUtc reset by onMainMenu'

        & $writeReady $stallPayload
        $rAfter3 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $false -NowUtc ($baseUtc.AddSeconds(9.0)) -State $stStall -SendPulseScript $mockSendOk
        Assert-Equal $rAfter3.NeedsSpace $false '25e fresh stall starts at t=9.0s'
        $rAfter4 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $false -NowUtc ($baseUtc.AddSeconds(12.0)) -State $stStall -SendPulseScript $mockSendOk
        Assert-Equal $rAfter4.NeedsSpace $true '25e t=12.0s (3.0s after second reset) fires'
        Assert-Equal $rAfter4.Sent $true '25e t=12.0s Sent=true'
        Assert-Equal $rAfter4.Reason 'sim_stalled' '25e t=12.0s Reason=sim_stalled'

        # Reset via isPreGame=true
        & $writeReady @{ simAdvancing = $false; onMainMenu = $false; isPreGame = $true }
        $rReset3 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $false -NowUtc ($baseUtc.AddSeconds(13.0)) -State $stStall -SendPulseScript $mockSendOk
        Assert-Equal $rReset3.NeedsSpace $false '25e isPreGame=true does not fire'
        Assert-Equal $stStall['SimStalledSinceUtc'] ([DateTime]::MinValue) '25e SimStalledSinceUtc reset by isPreGame'

        # 25f. >= 8.0s BootStartUtc fallback (both missing gitl_ready.json and pregame gitl_ready.json)
        $missingReadyPath = Assert-InSandbox (Join-Path $t25Dir 'missing_ready.json')
        if ([System.IO.File]::Exists($missingReadyPath)) { [System.IO.File]::Delete($missingReadyPath) }
        $pulseLog.Clear()
        $stBootMiss = @{}
        $rBm79 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $missingReadyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $true -BootStartUtc $baseUtc -NowUtc ($baseUtc.AddSeconds(7.9)) -State $stBootMiss -SendPulseScript $mockSendOk
        Assert-Equal $rBm79.NeedsSpace $false '25f missing ready at 7.9s must not pulse'
        Assert-Equal $rBm79.Reason 'ready_missing' '25f missing ready at 7.9s reason'

        $rBm80 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $missingReadyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $true -BootStartUtc $baseUtc -NowUtc ($baseUtc.AddSeconds(8.0)) -State $stBootMiss -SendPulseScript $mockSendOk
        Assert-Equal $rBm80.NeedsSpace $true '25f missing ready at 8.0s must set NeedsSpace=true'
        Assert-Equal $rBm80.Attempted $true '25f missing ready at 8.0s Attempted=true'
        Assert-Equal $rBm80.Sent $true '25f missing ready at 8.0s Sent=true'
        Assert-Equal $rBm80.Reason 'boot_fallback_missing_ready' '25f missing ready at 8.0s reason'

        $rBmDis = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $missingReadyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $false -BootStartUtc $baseUtc -NowUtc ($baseUtc.AddSeconds(20.0)) -State @{} -SendPulseScript $mockSendOk
        Assert-Equal $rBmDis.NeedsSpace $false '25f missing ready with AllowLoadingSkipPulse=false must never pulse'

        & $writeReady @{
            simAdvancing     = $false
            onMainMenu       = $false
            inMenu           = $true
            isPreGame        = $true
            inEngagement     = $false
            inInitUser       = $false
            loadingSkipReady = $false
            inInitialLoading = $false
        }
        $pulseLog.Clear()
        $stBootPre = @{}
        $rBp79 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $true -BootStartUtc $baseUtc -NowUtc ($baseUtc.AddSeconds(7.9)) -State $stBootPre -SendPulseScript $mockSendOk
        Assert-Equal $rBp79.NeedsSpace $false '25f pregame at 7.9s must not pulse'

        $rBp80 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -AllowLoadingSkipPulse $true -BootStartUtc $baseUtc -NowUtc ($baseUtc.AddSeconds(8.0)) -State $stBootPre -SendPulseScript $mockSendOk
        Assert-Equal $rBp80.NeedsSpace $true '25f pregame at 8.0s must set NeedsSpace=true'
        Assert-Equal $rBp80.Attempted $true '25f pregame at 8.0s Attempted=true'
        Assert-Equal $rBp80.Sent $true '25f pregame at 8.0s Sent=true'
        Assert-Equal $rBp80.Reason 'boot_fallback_pregame' '25f pregame at 8.0s reason'

        # 25g. 1.5s pulse throttle progression
        & $writeReady @{
            simAdvancing     = $false
            onMainMenu       = $false
            inMenu           = $true
            isPreGame        = $true
            inEngagement     = $true
        }
        $pulseLog.Clear()
        $stThr = @{}
        $rT0 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -NowUtc $baseUtc -State $stThr -SendPulseScript $mockSendOk
        Assert-Equal $rT0.Attempted $true '25g t=0.0s Attempted=true'
        Assert-Equal $rT0.Sent $true '25g t=0.0s Sent=true'

        $rT05 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -NowUtc ($baseUtc.AddSeconds(0.5)) -State $stThr -SendPulseScript $mockSendOk
        Assert-Equal $rT05.NeedsSpace $true '25g t=0.5s NeedsSpace=true'
        Assert-Equal $rT05.Attempted $false '25g t=0.5s throttled Attempted=false'
        Assert-Equal $rT05.Sent $false '25g t=0.5s throttled Sent=false'
        Assert-Equal $rT05.Reason 'throttled' '25g t=0.5s Reason=throttled'

        $rT149 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -NowUtc ($baseUtc.AddSeconds(1.49)) -State $stThr -SendPulseScript $mockSendOk
        Assert-Equal $rT149.Attempted $false '25g t=1.49s still throttled'
        Assert-Equal $rT149.Reason 'throttled' '25g t=1.49s Reason=throttled'

        $rT150 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -NowUtc ($baseUtc.AddSeconds(1.5)) -State $stThr -SendPulseScript $mockSendOk
        Assert-Equal $rT150.Attempted $true '25g t=1.50s unthrottled Attempted=true'
        Assert-Equal $rT150.Sent $true '25g t=1.50s Sent=true'

        $rT299 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -NowUtc ($baseUtc.AddSeconds(2.99)) -State $stThr -SendPulseScript $mockSendOk
        Assert-Equal $rT299.Attempted $false '25g t=2.99s throttled again'

        $rT300 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -NowUtc ($baseUtc.AddSeconds(3.0)) -State $stThr -SendPulseScript $mockSendOk
        Assert-Equal $rT300.Attempted $true '25g t=3.00s unthrottled again'
        Assert-Equal $pulseLog.Count 3 '25g throttle progression must emit exactly 3 pulses'

        # 25h. Transient malformed JSON read tolerance, TargetPid resolution, no_window, and send_failed throttle
        [System.IO.File]::WriteAllText($readyPath, '{truncated_mid_write', $utf8NoBom)
        $rCorr = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -NowUtc $baseUtc -State @{} -SendPulseScript $mockSendOk
        Assert-Equal $rCorr.NeedsSpace $false '25h malformed transient JSON must not pulse or throw'
        Assert-Equal $rCorr.Attempted $false '25h malformed transient JSON Attempted=false'
        Assert-Equal $rCorr.Reason 'ready_read_transient' '25h malformed transient JSON Reason'

        & $writeReady @{ simAdvancing = $false; onMainMenu = $false; inEngagement = $true }
        $pulseLog.Clear()
        $stNoWin = @{}
        $rNoWin = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -TargetPid 999999 -NowUtc $baseUtc -State $stNoWin -SendPulseScript $mockSendOk
        Assert-Equal $rNoWin.NeedsSpace $true '25h missing TargetPid window sets NeedsSpace=true'
        Assert-Equal $rNoWin.Attempted $false '25h missing TargetPid window sets Attempted=false'
        Assert-Equal $rNoWin.Sent $false '25h missing TargetPid window sets Sent=false'
        Assert-Equal $rNoWin.Reason 'no_window' '25h missing TargetPid window Reason=no_window'
        Assert-Equal $stNoWin['LastSpacePulseUtc'] ([DateTime]::MinValue) '25h no_window must not consume throttle timestamp'
        Assert-Equal $pulseLog.Count 0 '25h no_window must not invoke SendPulseScript'

        $capturedPid = [ref]0
        $resolvedHwnd = New-Object System.IntPtr 0x67890
        $rPidRes = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -TargetPid 4242 -NowUtc $baseUtc -State @{} `
            -ResolveHwndScript { param($resolvedPid, $procName) $capturedPid.Value = $resolvedPid; return $resolvedHwnd } `
            -SendPulseScript $mockSendOk
        Assert-Equal $capturedPid.Value 4242 '25h TargetPid forwarded to HWND resolver'
        Assert-Equal $rPidRes.Sent $true '25h resolved TargetPid window sent pulse'
        Assert-Equal $pulseLog[0].Hwnd $resolvedHwnd '25h resolved HWND forwarded to SendPulseScript'

        $stFail = @{}
        $rFail1 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -NowUtc $baseUtc -State $stFail -SendPulseScript { param($w, $a) $false }
        Assert-Equal $rFail1.NeedsSpace $true '25h failed pulse NeedsSpace=true'
        Assert-Equal $rFail1.Attempted $true '25h failed pulse Attempted=true'
        Assert-Equal $rFail1.Sent $false '25h failed pulse Sent=false'
        Assert-Equal $rFail1.Reason 'send_failed:in_engagement' '25h failed pulse Reason'
        $rFail2 = Invoke-CpAutoSkipSpaceIfNeeded -ReadyPath $readyPath -Hwnd $fakeHwnd -NowUtc ($baseUtc.AddSeconds(0.5)) -State $stFail -SendPulseScript { param($w, $a) $true }
        Assert-Equal $rFail2.Attempted $false '25h failed pulse still engages 1.5s throttle'
        Assert-Equal $rFail2.Reason 'throttled' '25h post-failure immediate retry throttled'
    }
} finally {
    foreach ($p in @($TrackedProcs)) {
        try {
            if ($null -ne $p -and -not $p.HasExited) {
                $p.Kill()
                [void]$p.WaitForExit(2000)
            }
        } catch {}
    }
    if ([System.IO.Directory]::Exists($SandboxRoot)) {
        try { Remove-Item -LiteralPath $SandboxRoot -Recurse -Force } catch {}
    }
}

Write-Output ("SUMMARY: passed={0} failed={1} elapsed={2:N2}s" -f $PassCount, $FailCount, $SuiteSw.Elapsed.TotalSeconds)
if ((-not [string]::IsNullOrWhiteSpace($Filter)) -and (($PassCount + $FailCount) -eq 0)) {
    Write-Output ("ERROR: -Filter '{0}' matched 0 test cases." -f $Filter)
    exit 1
}
if ($FailCount -gt 0) {
    exit 1
}
exit 0
