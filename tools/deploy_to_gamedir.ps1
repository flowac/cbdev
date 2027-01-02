<#
.SYNOPSIS
    Guarded, content-hashed mod deployment helper for Cyberpunk 2077 (Patch 2.51).

.DESCRIPTION
    Canonical unified deployment script hosted in cp-devkit\tools\deploy_to_gamedir.ps1.
    Mirrors r6\scripts\<ModFolderName>, r6\tweaks\<ModFolderName>, and optional r6\audioware\<ModFolderName>
    (only when the source folder exists), syncs allowlisted
    <ArchivePrefix>*.archive and <ArchivePrefix>*.xl files (skipping unchanged SHA-256),
    removes stale <ArchivePrefix>*.archive and <ArchivePrefix>*.xl files without touching
    other mods, copies only init.lua + scenarios.lua into the CET dev harness folder while
    preserving db.sqlite3, live_debug.txt, config.json, and *.log, tracks deployment with
    a per-mod marker (.cp_deployed_marker_<ModFolderName>.json) plus full destination
    integrity verification, supports -Uninstall, and guards against -IncompatibleModNames
    (optionally cleaning them with -RemoveIncompatibleMods while preserving CET state).
#>

[CmdletBinding()]
param(
    [string]$SourceDir = '',
    [string]$GameDir = '',

    [string]$ModFolderName = '',
    [string]$CetModName = '',
    [string]$ArchivePrefix = '',
    [string]$GameProcessName = 'Cyberpunk2077',
    [string]$BrokerRoot = '',
    [string]$SavedGamesDir = '',
    [int]$CooldownSeconds = 30,
    [switch]$Force,
    [switch]$DryRun,
    [switch]$Uninstall,
    [switch]$IncludeCetDevHarness,
    [string[]]$IncompatibleModNames = @(),
    [switch]$RemoveIncompatibleMods
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not ('CpDeployNativeV1' -as [type])) {
    $deployNativeCs = @'
using System;
using System.Runtime.InteropServices;

public static class CpDeployNativeV1 {
    [StructLayout(LayoutKind.Sequential)]
    public struct FILETIME {
        public uint dwLowDateTime;
        public uint dwHighDateTime;
        public long ToTicks() { return ((long)dwHighDateTime << 32) | (uint)dwLowDateTime; }
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr OpenProcess(uint dwDesiredAccess, bool bInheritHandle, uint dwProcessId);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetProcessTimes(IntPtr hProcess, out FILETIME lpCreationTime, out FILETIME lpExitTime, out FILETIME lpKernelTime, out FILETIME lpUserTime);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr hObject);

    public static long TryGetProcessCreationTicks(int pid) {
        if (pid <= 0) return 0;
        IntPtr h = OpenProcess(0x1000, false, (uint)pid);
        if (h == IntPtr.Zero) return 0;
        try {
            FILETIME ct, et, kt, ut;
            if (!GetProcessTimes(h, out ct, out et, out kt, out ut)) return 0;
            return ct.ToTicks();
        } finally {
            CloseHandle(h);
        }
    }
}
'@
    Add-Type -TypeDefinition $deployNativeCs -Language CSharp
}

if (-not ('CpDeployLivenessV2' -as [type])) {
    $deployLiveCs = @'
using System;
using System.Runtime.InteropServices;

public static class CpDeployLivenessV2 {
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr OpenProcess(uint dwDesiredAccess, bool bInheritHandle, uint dwProcessId);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetExitCodeProcess(IntPtr hProcess, out uint lpExitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr hObject);

    public static string CheckProcessLiveness(int pid) {
        if (pid <= 0) return "Dead";
        IntPtr h = OpenProcess(0x1000, false, (uint)pid);
        if (h == IntPtr.Zero) {
            int err = Marshal.GetLastWin32Error();
            return (err == 5) ? "AliveAccessDenied" : "Dead";
        }
        try {
            uint exitCode;
            if (!GetExitCodeProcess(h, out exitCode) || exitCode != 259u) return "Dead";
            return "Alive";
        } finally {
            CloseHandle(h);
        }
    }
}
'@
    Add-Type -TypeDefinition $deployLiveCs -Language CSharp
}

if ([string]::IsNullOrWhiteSpace($ModFolderName)) {
    throw 'Missing required -ModFolderName parameter.'
}
if ([string]::IsNullOrWhiteSpace($CetModName)) {
    $CetModName = $ModFolderName + 'Dev'
}
if ([string]::IsNullOrWhiteSpace($ArchivePrefix)) {
    $ArchivePrefix = $ModFolderName
}

function Assert-SafeToken {
    param(
        [string]$Value,
        [string]$ParamName
    )
    if ([string]::IsNullOrWhiteSpace($Value) -or ($Value -notmatch '^[A-Za-z0-9_]+$')) {
        throw "Invalid -$ParamName '$Value': must be non-empty and match ^[A-Za-z0-9_]+$."
    }
}

function Normalize-FullDir {
    param([string]$Path)
    return [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
}

function Assert-StrictChildDir {
    param(
        [string]$ParentDir,
        [string]$ChildDir,
        [string]$Label
    )
    $pNorm = Normalize-FullDir $ParentDir
    $cNorm = Normalize-FullDir $ChildDir
    $cParent = Normalize-FullDir ([System.IO.Path]::GetDirectoryName($cNorm))
    if (-not $cParent.Equals($pNorm, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Path safety violation for ${Label}: '$cNorm' is not a direct child of '$pNorm'."
    }
}

function Get-FileSha256Hex {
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

function Get-StringSha256Hex {
    param([string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text))
        return ([System.BitConverter]::ToString($hash)).Replace('-', '').ToUpperInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Read-JsonFileShared {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$MaxAttempts = 6,
        [int]$BaseDelayMs = 15
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return [pscustomobject]@{ Status = 'Missing'; Value = $null; Error = '' }
    }
    if ($MaxAttempts -lt 1) { $MaxAttempts = 1 }
    if ($BaseDelayMs -lt 0) { $BaseDelayMs = 0 }

    $existedOnEntry = [System.IO.File]::Exists($Path)
    $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $lastStatus = 'IoError'
    $lastErr = ''
    $parseFailures = 0
    $missingFailures = 0
    $maxTransientSubAttempts = [Math]::Min(3, $MaxAttempts)

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $raw = $null
        $readOk = $false
        $fs = $null
        $sr = $null
        try {
            $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
            $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8, $true)
            $raw = $sr.ReadToEnd()
            $readOk = $true
        } catch {
            $ex = $_.Exception
            while ($null -ne $ex.InnerException -and (($ex -is [System.Management.Automation.MethodInvocationException]) -or ($ex -is [System.Reflection.TargetInvocationException]))) {
                $ex = $ex.InnerException
            }
            $lastErr = $ex.Message
            if (($ex -is [System.IO.FileNotFoundException]) -or ($ex -is [System.IO.DirectoryNotFoundException])) {
                $lastStatus = 'Missing'
                $missingFailures++
                if ((-not $existedOnEntry) -or ($missingFailures -ge $maxTransientSubAttempts) -or ($attempt -eq $MaxAttempts)) {
                    return [pscustomobject]@{ Status = 'Missing'; Value = $null; Error = $lastErr }
                }
            } elseif (($ex -is [System.IO.IOException]) -or ($ex -is [System.UnauthorizedAccessException])) {
                $lastStatus = 'IoError'
                if ($attempt -eq $MaxAttempts) {
                    return [pscustomobject]@{ Status = 'IoError'; Value = $null; Error = $lastErr }
                }
            } else {
                $lastStatus = 'IoError'
                if ($attempt -eq $MaxAttempts) {
                    return [pscustomobject]@{ Status = 'IoError'; Value = $null; Error = $lastErr }
                }
            }
        } finally {
            if ($null -ne $sr) {
                try { $sr.Dispose() } catch {}
            }
            if ($null -ne $fs) {
                try { $fs.Dispose() } catch {}
            }
        }

        if ($readOk) {
            if ([string]::IsNullOrWhiteSpace($raw)) {
                $parseFailures++
                $lastStatus = 'ParseError'
                $lastErr = 'Empty JSON content'
                if ($parseFailures -ge $maxTransientSubAttempts -or $attempt -eq $MaxAttempts) {
                    return [pscustomobject]@{ Status = 'ParseError'; Value = $null; Error = $lastErr }
                }
            } else {
                try {
                    $parsed = ConvertFrom-Json -InputObject $raw
                    if ($null -eq $parsed) {
                        $parseFailures++
                        $lastStatus = 'ParseError'
                        $lastErr = 'JSON parsed to null'
                        if ($parseFailures -ge $maxTransientSubAttempts -or $attempt -eq $MaxAttempts) {
                            return [pscustomobject]@{ Status = 'ParseError'; Value = $null; Error = $lastErr }
                        }
                    } else {
                        return [pscustomobject]@{ Status = 'Ok'; Value = $parsed; Error = '' }
                    }
                } catch {
                    $parseFailures++
                    $lastStatus = 'ParseError'
                    $lastErr = $_.Exception.Message
                    if ($parseFailures -ge $maxTransientSubAttempts -or $attempt -eq $MaxAttempts) {
                        return [pscustomobject]@{ Status = 'ParseError'; Value = $null; Error = $lastErr }
                    }
                }
            }
        }

        if ($attempt -lt $MaxAttempts -and $BaseDelayMs -gt 0) {
            $delayCap = [Math]::Max(35, $BaseDelayMs)
            $sleepMs = [Math]::Min($delayCap, $BaseDelayMs + (5 * ($attempt - 1)))
            Start-Sleep -Milliseconds $sleepMs
        }
    }

    return [pscustomobject]@{ Status = $lastStatus; Value = $null; Error = $lastErr }
}

function Write-AtomicFileCopy {
    param(
        [string]$SrcPath,
        [string]$DstPath
    )
    $parent = [System.IO.Path]::GetDirectoryName($DstPath)
    if (-not [System.IO.Directory]::Exists($parent)) {
        [System.IO.Directory]::CreateDirectory($parent) | Out-Null
    }
    $tmp = "{0}.tmp.{1}.{2}" -f $DstPath, $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
    [System.IO.File]::Copy($SrcPath, $tmp, $true)
    try {
        $maxAttempts = 8
        for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
            try {
                if (-not [System.IO.File]::Exists($tmp)) {
                    [System.IO.File]::Copy($SrcPath, $tmp, $true)
                }
                if ([System.IO.File]::Exists($DstPath)) {
                    [System.IO.File]::Replace($tmp, $DstPath, [NullString]::Value)
                } else {
                    [System.IO.File]::Move($tmp, $DstPath)
                }
                return
            } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
                if ($attempt -eq $maxAttempts) { throw }
                Start-Sleep -Milliseconds (50 * $attempt)
            }
        }
    } finally {
        if ([System.IO.File]::Exists($tmp)) {
            try { [System.IO.File]::Delete($tmp) } catch {}
        }
    }
}

function Write-AtomicText {
    param(
        [string]$DstPath,
        [string]$Content
    )
    $parent = [System.IO.Path]::GetDirectoryName($DstPath)
    if (-not [System.IO.Directory]::Exists($parent)) {
        [System.IO.Directory]::CreateDirectory($parent) | Out-Null
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $maxAttempts = 8
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        $tmp = "{0}.tmp.{1}.{2}" -f $DstPath, $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
        try {
            [System.IO.File]::WriteAllText($tmp, $Content, $utf8NoBom)
            if ([System.IO.File]::Exists($DstPath)) {
                [System.IO.File]::Replace($tmp, $DstPath, [NullString]::Value)
            } else {
                [System.IO.File]::Move($tmp, $DstPath)
            }
            return
        } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
            if ($attempt -eq $maxAttempts) { throw }
            Start-Sleep -Milliseconds (50 * $attempt)
        } finally {
            if ([System.IO.File]::Exists($tmp)) {
                try { [System.IO.File]::Delete($tmp) } catch {}
            }
        }
    }
}

function Get-JsonProp {
    param([object]$Obj, [string]$Name, [object]$Default = $null)
    if ($null -eq $Obj) { return $Default }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    return $p.Value
}

function Invoke-RobocopyMirror {
    param(
        [string]$SrcDir,
        [string]$DstDir
    )
    if (-not [System.IO.Directory]::Exists($DstDir)) {
        [System.IO.Directory]::CreateDirectory($DstDir) | Out-Null
    }
    $null = & robocopy.exe $SrcDir $DstDir /MIR /NFL /NDL /NJH /NJS /NC /NS /NP
    $rc = $LASTEXITCODE
    if ($rc -ge 8) {
        throw "robocopy failed ($rc) mirroring '$SrcDir' -> '$DstDir'."
    }
}

# ---------------------------------------------------------------------------
# 1. Safety Guards
# ---------------------------------------------------------------------------
Assert-SafeToken -Value $ModFolderName -ParamName 'ModFolderName'
Assert-SafeToken -Value $CetModName -ParamName 'CetModName'
Assert-SafeToken -Value $ArchivePrefix -ParamName 'ArchivePrefix'

$NormalizedIncompat = New-Object System.Collections.ArrayList
foreach ($rawIncompat in @($IncompatibleModNames)) {
    if ([string]::IsNullOrWhiteSpace($rawIncompat)) { continue }
    foreach ($tok in ($rawIncompat -split ',')) {
        $trimmed = $tok.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
        Assert-SafeToken -Value $trimmed -ParamName 'IncompatibleModNames'
        if (-not $trimmed.Equals($ModFolderName, [StringComparison]::OrdinalIgnoreCase)) {
            [void]$NormalizedIncompat.Add($trimmed)
        }
    }
}

if ([string]::IsNullOrWhiteSpace($GameDir)) {
    throw 'Missing required -GameDir parameter.'
}
$GameFull = Normalize-FullDir $GameDir
if (-not [System.IO.Directory]::Exists($GameFull)) {
    throw "GameDir does not exist: $GameFull"
}

function Test-IsReparsePoint {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try {
        if ([System.IO.Directory]::Exists($Path) -or [System.IO.File]::Exists($Path)) {
            $a = [System.IO.File]::GetAttributes($Path)
            return (($a -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
        }
    } catch {}
    return $false
}

function Remove-DirectorySafe {
    param(
        [string]$ParentDir,
        [string]$TargetDir,
        [string]$Label
    )
    if (-not [System.IO.Directory]::Exists($TargetDir)) { return $false }
    Assert-StrictChildDir -ParentDir $ParentDir -ChildDir $TargetDir -Label $Label
    if (Test-IsReparsePoint -Path $TargetDir) {
        throw "Path safety violation for ${Label}: '$TargetDir' is a ReparsePoint."
    }
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        try {
            Remove-Item -LiteralPath $TargetDir -Recurse -Force -ErrorAction Stop
            return $true
        } catch {
            if ($attempt -eq 5) { throw }
            Start-Sleep -Milliseconds (150 * $attempt)
        }
    }
    return $false
}

function Get-DeploySaveDirNewestTicks {
    param([string]$DirPath)
    if ([string]::IsNullOrWhiteSpace($DirPath) -or -not [System.IO.Directory]::Exists($DirPath)) { return [long]0 }
    $newest = [long]0
    try {
        foreach ($f in [System.IO.Directory]::GetFiles($DirPath, '*', [System.IO.SearchOption]::AllDirectories)) {
            try {
                $t = [System.IO.File]::GetLastWriteTimeUtc($f).Ticks
                if ($t -gt $newest) { $newest = $t }
            } catch {}
        }
    } catch {}
    if ($newest -le 0) {
        try { $newest = [System.IO.Directory]::GetLastWriteTimeUtc($DirPath).Ticks } catch {}
    }
    return $newest
}

function Invoke-DeployBrokerGuards {
    $opName = if ($Uninstall) { 'uninstall' } else { 'deploy' }
    $effBroker = $BrokerRoot
    if ([string]::IsNullOrWhiteSpace($effBroker)) { $effBroker = [string]$env:CP_LOCK_BROKER_ROOT }
    if ([string]::IsNullOrWhiteSpace($effBroker)) { $effBroker = Join-Path $env:LOCALAPPDATA 'cp_broker' }
    $effBroker = Normalize-FullDir $effBroker
    $pausePath = Join-Path $effBroker 'HUMAN_PAUSE'
    if ([System.IO.File]::Exists($pausePath)) {
        [Console]::Error.WriteLine("Refusing ${opName}: blocked by HUMAN_PAUSE ($pausePath).")
        exit 20
    }

    $stateDir = Join-Path $effBroker 'state'
    $mgPath   = Join-Path $stateDir 'managed_game.json'
    $haPath   = Join-Path $stateDir 'human_activity.json'
    $lmePath  = Join-Path $stateDir 'last_managed_exit.json'

    $managedPid = 0
    $managedTicks = [long]0
    $managedLastAliveTicks = [long]0
    $hasManaged = $false
    $mgRes = Read-JsonFileShared -Path $mgPath
    $mgIoError = ($mgRes.Status -eq 'IoError')
    if ($mgRes.Status -eq 'Ok') {
        $mg = $mgRes.Value
        $managedPid = [int](Get-JsonProp $mg 'pid' 0)
        $managedTicks = [long](Get-JsonProp $mg 'start_time_utc_ticks' 0)
        $managedLastAliveTicks = [long](Get-JsonProp $mg 'last_alive_utc_ticks' 0)
        if ($managedPid -gt 0 -and $managedTicks -gt 0) { $hasManaged = $true }
    }

    $lmePid = 0
    $lmeTicks = [long]0
    $hasLme = $false
    $lmeRes = Read-JsonFileShared -Path $lmePath
    if ($lmeRes.Status -eq 'Ok') {
        $lmeTop = $lmeRes.Value
        $lmePid = [int](Get-JsonProp $lmeTop 'pid' 0)
        $lmeTicks = [long](Get-JsonProp $lmeTop 'start_time_utc_ticks' 0)
        if ($lmePid -gt 0 -and $lmeTicks -gt 0) { $hasLme = $true }
    }

    $existingHa = $null
    $haRes = Read-JsonFileShared -Path $haPath
    if ($haRes.Status -eq 'Ok') {
        $existingHa = $haRes.Value
    }

    $nowUtc = [DateTime]::UtcNow
    $nowTicks = $nowUtc.Ticks
    $cooldownTicks = [long]([Math]::Max(0, $CooldownSeconds)) * 10000000L
    $graceTicks = 50000000L

    $runningGame = @(Get-Process -Name $GameProcessName -ErrorAction SilentlyContinue)
    if ($runningGame.Count -gt 0) {
        $alivePids = New-Object System.Collections.ArrayList
        $unmProc = $null
        $didRecheck = $false
        foreach ($p in $runningGame) {
            $procId = [int]$p.Id
            $pTicks = [long][CpDeployNativeV1]::TryGetProcessCreationTicks($procId)
            if ($pTicks -le 0) {
                try { $pTicks = [long]$p.StartTime.ToUniversalTime().ToFileTimeUtc() } catch {}
            }
            $isManagedMatch = ($hasManaged -and $procId -eq $managedPid -and $pTicks -eq $managedTicks) -or
                              ($hasLme -and $procId -eq $lmePid -and $pTicks -eq $lmeTicks)
            if (-not $isManagedMatch -and -not $didRecheck) {
                $didRecheck = $true
                $mgRetryAttempts = if ($mgIoError) { 1 } else { 6 }
                $mgRes2 = Read-JsonFileShared -Path $mgPath -MaxAttempts $mgRetryAttempts
                $mgIoError = ($mgRes2.Status -eq 'IoError')
                $managedPid = 0
                $managedTicks = [long]0
                $managedLastAliveTicks = [long]0
                $hasManaged = $false
                if ($mgRes2.Status -eq 'Ok') {
                    $mg = $mgRes2.Value
                    $managedPid = [int](Get-JsonProp $mg 'pid' 0)
                    $managedTicks = [long](Get-JsonProp $mg 'start_time_utc_ticks' 0)
                    $managedLastAliveTicks = [long](Get-JsonProp $mg 'last_alive_utc_ticks' 0)
                    if ($managedPid -gt 0 -and $managedTicks -gt 0) { $hasManaged = $true }
                }
                $lmeRes2 = Read-JsonFileShared -Path $lmePath
                $lmePid = 0
                $lmeTicks = [long]0
                $hasLme = $false
                if ($lmeRes2.Status -eq 'Ok') {
                    $lmeTop = $lmeRes2.Value
                    $lmePid = [int](Get-JsonProp $lmeTop 'pid' 0)
                    $lmeTicks = [long](Get-JsonProp $lmeTop 'start_time_utc_ticks' 0)
                    if ($lmePid -gt 0 -and $lmeTicks -gt 0) { $hasLme = $true }
                }
                $isManagedMatch = ($hasManaged -and $procId -eq $managedPid -and $pTicks -eq $managedTicks) -or
                                  ($hasLme -and $procId -eq $lmePid -and $pTicks -eq $lmeTicks)
            }
            if ($isManagedMatch) {
                if ([CpDeployLivenessV2]::CheckProcessLiveness($procId) -ne 'Dead') {
                    [void]$alivePids.Add($procId)
                }
                continue
            }
            if ($pTicks -le 0) {
                if (($hasManaged -and $procId -eq $managedPid) -or ($hasLme -and $procId -eq $lmePid)) {
                    for ($w = 0; $w -lt 5; $w++) {
                        Start-Sleep -Milliseconds 100
                        $deadStep = $false
                        try { $p.Refresh(); if ($p.HasExited) { $deadStep = $true } } catch { $deadStep = $true }
                        if ($deadStep -or $null -eq (Get-Process -Id $procId -ErrorAction SilentlyContinue) -or ([CpDeployLivenessV2]::CheckProcessLiveness($procId) -eq 'Dead')) {
                            break
                        }
                        $pTicks = [long][CpDeployNativeV1]::TryGetProcessCreationTicks($procId)
                        if ($pTicks -gt 0) { break }
                    }
                }
                $isDead = $false
                try { $p.Refresh(); if ($p.HasExited) { $isDead = $true } } catch { $isDead = $true }
                if (-not $isDead -and $null -eq (Get-Process -Id $procId -ErrorAction SilentlyContinue)) { $isDead = $true }
                $liveState = [CpDeployLivenessV2]::CheckProcessLiveness($procId)
                if ($isDead -or $liveState -eq 'Dead') {
                    continue
                }
                if ($pTicks -le 0) {
                    $pTicks = [long][CpDeployNativeV1]::TryGetProcessCreationTicks($procId)
                }
                if (($hasManaged -and $procId -eq $managedPid -and $pTicks -eq $managedTicks) -or
                    ($hasLme -and $procId -eq $lmePid -and $pTicks -eq $lmeTicks)) {
                    [void]$alivePids.Add($procId)
                    continue
                }
                if ($pTicks -le 0 -and $liveState -ne 'AliveAccessDenied') {
                    continue
                }
            }
            [void]$alivePids.Add($procId)
            # Persistent IoError on existing managed_game.json: fail closed (exit 21) without stamping human_activity.json
            if ((-not $mgIoError) -and ($null -eq $unmProc)) {
                $unmProc = @{ Id = $procId; Ticks = $pTicks }
            }
        }
        if ($null -ne $unmProc) {
            $prevUntil = [long](Get-JsonProp $existingHa 'cooldown_until_utc_ticks' 0)
            $actObj = [ordered]@{
                schemaVersion                   = 1
                last_seen_unmanaged_pid         = $unmProc.Id
                last_seen_unmanaged_start_ticks = $unmProc.Ticks
                last_seen_unmanaged_utc_ticks   = $nowTicks
                last_seen_unmanaged_utc         = $nowUtc.ToString('o')
                cooldown_until_utc_ticks        = [Math]::Max($prevUntil, $nowTicks + $cooldownTicks)
                last_source                     = 'process'
            }
            try { Write-AtomicText -DstPath $haPath -Content ($actObj | ConvertTo-Json -Depth 4) } catch {}
        }
        if ($alivePids.Count -gt 0) {
            [Console]::Error.WriteLine("Refusing ${opName}: process '$GameProcessName' is currently running (PID $($alivePids[0])).")
            exit 21
        }
    }

    $recUntil = [long](Get-JsonProp $existingHa 'cooldown_until_utc_ticks' 0)
    if ($recUntil -gt $nowTicks) {
        $remSec = [Math]::Round(($recUntil - $nowTicks) / 10000000.0, 2)
        [Console]::Error.WriteLine("Refusing ${opName}: post-exit human cooldown active (${remSec}s remaining).")
        exit 21
    }

    if ($cooldownTicks -gt 0) {
        $savesExplicit = -not [string]::IsNullOrWhiteSpace($SavedGamesDir)
        $effSaves = $SavedGamesDir
        if (-not $savesExplicit -and ($GameProcessName -ieq 'Cyberpunk2077') -and -not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
            $defSaves = Join-Path (Join-Path (Join-Path $env:USERPROFILE 'Saved Games') 'CD Projekt Red') 'Cyberpunk 2077'
            if ([System.IO.Directory]::Exists($defSaves)) { $effSaves = $defSaves }
        }

        if (($savesExplicit -or ($GameProcessName -ieq 'Cyberpunk2077')) -and -not [string]::IsNullOrWhiteSpace($effSaves) -and [System.IO.Directory]::Exists($effSaves)) {
            $managedSettleTicks = [long]0
            $lmeSettleRes = Read-JsonFileShared -Path $lmePath
            if ($lmeSettleRes.Status -eq 'Ok') {
                $lme = $lmeSettleRes.Value
                $managedSettleTicks = [Math]::Max([long](Get-JsonProp $lme 'exit_utc_ticks' 0), [long](Get-JsonProp $lme 'saves_settled_utc_ticks' 0))
            }

            $newestSaveTicks = [long]0
            try {
                foreach ($sd in @(Get-ChildItem -LiteralPath $effSaves -Directory -ErrorAction SilentlyContinue)) {
                    if ($sd.Name -match '^ManualSave-9\d\d$') { continue }
                    $t = Get-DeploySaveDirNewestTicks $sd.FullName
                    if ($t -gt $newestSaveTicks) { $newestSaveTicks = $t }
                }
                foreach ($gf in @(Get-ChildItem -LiteralPath $effSaves -Filter 'user.gls*' -File -ErrorAction SilentlyContinue)) {
                    $t = $gf.LastWriteTimeUtc.Ticks
                    if ($t -gt $newestSaveTicks) { $newestSaveTicks = $t }
                }
            } catch {}

            if ($newestSaveTicks -gt 0 -and ($nowTicks - $newestSaveTicks) -lt $cooldownTicks -and $newestSaveTicks -le ($nowTicks + $graceTicks)) {
                $effectiveManagedTicks = [Math]::Max($managedSettleTicks, $managedLastAliveTicks)
                $attributable = ($effectiveManagedTicks -gt 0 -and $newestSaveTicks -le ($effectiveManagedTicks + $graceTicks))
                if (-not $attributable) {
                    $fbUntil = $newestSaveTicks + $cooldownTicks
                    if ($fbUntil -gt $nowTicks) {
                        $actObj = [ordered]@{
                            schemaVersion                   = 1
                            last_seen_unmanaged_pid         = [int](Get-JsonProp $existingHa 'last_seen_unmanaged_pid' 0)
                            last_seen_unmanaged_start_ticks = [long](Get-JsonProp $existingHa 'last_seen_unmanaged_start_ticks' 0)
                            last_seen_unmanaged_utc_ticks   = $newestSaveTicks
                            last_seen_unmanaged_utc         = (New-Object DateTime($newestSaveTicks, [DateTimeKind]::Utc)).ToString('o')
                            cooldown_until_utc_ticks        = $fbUntil
                            last_source                     = 'saved_games_mtime'
                        }
                        try { Write-AtomicText -DstPath $haPath -Content ($actObj | ConvertTo-Json -Depth 4) } catch {}
                        $remSec = [Math]::Round(($fbUntil - $nowTicks) / 10000000.0, 2)
                        [Console]::Error.WriteLine("Refusing ${opName}: post-exit human cooldown active via saved_games_mtime (${remSec}s remaining).")
                        exit 21
                    }
                }
            }
        }
    }
}

Invoke-DeployBrokerGuards

$DstScriptsParent = Join-Path (Join-Path $GameFull 'r6') 'scripts'
$DstTweaksParent  = Join-Path (Join-Path $GameFull 'r6') 'tweaks'
$DstAudiowareParent = Join-Path (Join-Path $GameFull 'r6') 'audioware'
$DstArchiveDir    = Join-Path (Join-Path (Join-Path $GameFull 'archive') 'pc') 'mod'
$DstCetParent     = Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $GameFull 'bin') 'x64') 'plugins') 'cyber_engine_tweaks') 'mods'

$DstScriptsDir = Join-Path $DstScriptsParent $ModFolderName
$DstTweaksDir  = Join-Path $DstTweaksParent $ModFolderName
$DstAudiowareDir = Join-Path $DstAudiowareParent $ModFolderName
$DstCetDir     = Join-Path $DstCetParent $CetModName

Assert-StrictChildDir -ParentDir $DstScriptsParent -ChildDir $DstScriptsDir -Label 'r6/scripts'
Assert-StrictChildDir -ParentDir $DstTweaksParent -ChildDir $DstTweaksDir -Label 'r6/tweaks'
Assert-StrictChildDir -ParentDir $DstAudiowareParent -ChildDir $DstAudiowareDir -Label 'r6/audioware'
Assert-StrictChildDir -ParentDir $DstCetParent -ChildDir $DstCetDir -Label 'CET mods'

$markerPath = Join-Path $GameFull (".cp_deployed_marker_{0}.json" -f $ModFolderName)
$legacyMarkerPath = Join-Path $GameFull '.cp_deployed_marker.json'

# ---------------------------------------------------------------------------
# 1a. Optional -Uninstall Mode
# ---------------------------------------------------------------------------
if ($Uninstall) {
    $removeTargets = New-Object System.Collections.ArrayList
    if ([System.IO.Directory]::Exists($DstScriptsDir)) { [void]$removeTargets.Add(@{ Kind = 'Dir'; Path = $DstScriptsDir }) }
    if ([System.IO.Directory]::Exists($DstTweaksDir))  { [void]$removeTargets.Add(@{ Kind = 'Dir'; Path = $DstTweaksDir }) }
    if ([System.IO.Directory]::Exists($DstAudiowareDir)) { [void]$removeTargets.Add(@{ Kind = 'AudiowareDir'; Path = $DstAudiowareDir }) }
    if ([System.IO.Directory]::Exists($DstArchiveDir)) {
        $uArch = @(Get-ChildItem -LiteralPath $DstArchiveDir -Filter ($ArchivePrefix + '*.archive') -File -ErrorAction SilentlyContinue)
        $uXls  = @(Get-ChildItem -LiteralPath $DstArchiveDir -Filter ($ArchivePrefix + '*.xl') -File -ErrorAction SilentlyContinue)
        foreach ($uf in ($uArch + $uXls)) {
            if ($null -ne $uf) { [void]$removeTargets.Add(@{ Kind = 'File'; Path = $uf.FullName }) }
        }
    }
    if ([System.IO.Directory]::Exists($DstCetDir)) {
        [void]$removeTargets.Add(@{ Kind = 'CetDir'; Path = $DstCetDir })
    }
    if ([System.IO.File]::Exists($markerPath)) {
        [void]$removeTargets.Add(@{ Kind = 'File'; Path = $markerPath })
    }
    $lmRes = Read-JsonFileShared -Path $legacyMarkerPath
    if ($lmRes.Status -eq 'Ok') {
        $lmMod = [string](Get-JsonProp $lmRes.Value 'mod_folder_name' '')
        if ($lmMod.Equals($ModFolderName, [StringComparison]::OrdinalIgnoreCase)) {
            [void]$removeTargets.Add(@{ Kind = 'File'; Path = $legacyMarkerPath })
        }
    }

    if ($DryRun) {
        Write-Output "UNINSTALL_DRYRUN mod=$ModFolderName targets=$($removeTargets.Count)"
        exit 0
    }

    $removedCount = 0
    foreach ($t in $removeTargets) {
        if ($t.Kind -eq 'Dir') {
            if ([System.IO.Directory]::Exists($t.Path)) {
                [System.IO.Directory]::Delete($t.Path, $true)
                $removedCount++
            }
        } elseif ($t.Kind -eq 'AudiowareDir') {
            if (Remove-DirectorySafe -ParentDir $DstAudiowareParent -TargetDir $t.Path -Label 'r6/audioware') {
                $removedCount++
            }
        } elseif ($t.Kind -eq 'CetDir') {
            if (Remove-DirectorySafe -ParentDir $DstCetParent -TargetDir $t.Path -Label 'CET mods') {
                $removedCount++
            }
        } else {
            if ([System.IO.File]::Exists($t.Path)) {
                [System.IO.File]::Delete($t.Path)
                $removedCount++
            }
        }
    }
    Write-Output "UNINSTALL_OK mod=$ModFolderName removed=$removedCount"
    exit 0
}

if ([string]::IsNullOrWhiteSpace($SourceDir)) {
    throw 'Missing required -SourceDir parameter.'
}
$SourceFull = Normalize-FullDir $SourceDir
if (-not [System.IO.Directory]::Exists($SourceFull)) {
    throw "SourceDir does not exist: $SourceFull"
}

$SrcScriptsDir = Join-Path (Join-Path (Join-Path $SourceFull 'r6') 'scripts') $ModFolderName
$SrcTweaksDir  = Join-Path (Join-Path (Join-Path $SourceFull 'r6') 'tweaks') $ModFolderName
$SrcAudiowareDir = Join-Path (Join-Path (Join-Path $SourceFull 'r6') 'audioware') $ModFolderName
$SrcArchiveDir = Join-Path (Join-Path (Join-Path $SourceFull 'archive') 'pc') 'mod'
$SrcCetDir     = Join-Path (Join-Path $SourceFull 'tools') 'cet_dev_harness'

# ---------------------------------------------------------------------------
# 1b. Incompatible-Mod Guard (-IncompatibleModNames / -RemoveIncompatibleMods)
# ---------------------------------------------------------------------------
foreach ($incompatMod in $NormalizedIncompat) {
    $incompatDirs = New-Object System.Collections.ArrayList
    $incompatFiles = New-Object System.Collections.ArrayList
    $incompatCetFiles = New-Object System.Collections.ArrayList
    $incompatMarker = Join-Path $GameFull (".cp_deployed_marker_{0}.json" -f $incompatMod)
    $hasIncompatMarker = [System.IO.File]::Exists($incompatMarker)

    $candDirs = @(
        @{ Parent = $DstScriptsParent; Path = (Join-Path $DstScriptsParent $incompatMod); Label = "incompatible r6/scripts/$incompatMod" },
        @{ Parent = $DstTweaksParent;  Path = (Join-Path $DstTweaksParent $incompatMod);  Label = "incompatible r6/tweaks/$incompatMod" }
    )
    foreach ($cd in $candDirs) {
        if ([System.IO.Directory]::Exists($cd.Path)) {
            [void]$incompatDirs.Add($cd)
        }
    }

    $incompatCetDir = Join-Path $DstCetParent ($incompatMod + 'Dev')
    $hasIncompatCetDir = [System.IO.Directory]::Exists($incompatCetDir)

    if ([System.IO.Directory]::Exists($DstArchiveDir)) {
        foreach ($pat in @(($incompatMod + '*.archive'), ($incompatMod + '*.xl'))) {
            $hits = @(Get-ChildItem -LiteralPath $DstArchiveDir -Filter $pat -File -ErrorAction SilentlyContinue | Sort-Object Name)
            foreach ($hf in $hits) {
                [void]$incompatFiles.Add($hf)
            }
        }
    }

    if ($incompatDirs.Count -gt 0 -or $incompatFiles.Count -gt 0 -or $hasIncompatCetDir -or $hasIncompatMarker) {
        $detectedPaths = New-Object System.Collections.ArrayList
        foreach ($d in $incompatDirs) { [void]$detectedPaths.Add($d.Path) }
        if ($hasIncompatCetDir) { [void]$detectedPaths.Add($incompatCetDir) }
        foreach ($f in $incompatFiles) { [void]$detectedPaths.Add($f.FullName) }
        if ($hasIncompatMarker) { [void]$detectedPaths.Add($incompatMarker) }
        [Console]::Error.WriteLine(("INCOMPATIBLE_MOD_WARNING: Detected {0} artifacts in '{1}' ({2} item(s)): {3}. Pass -RemoveIncompatibleMods to remove them." -f $incompatMod, $GameFull, $detectedPaths.Count, ($detectedPaths -join '; ')))

        if ($RemoveIncompatibleMods -and -not $DryRun) {
            $dstArchiveNorm = Normalize-FullDir $DstArchiveDir
            $removedCount = 0
            foreach ($d in $incompatDirs) {
                Assert-StrictChildDir -ParentDir $d.Parent -ChildDir $d.Path -Label $d.Label
                Remove-Item -LiteralPath $d.Path -Recurse -Force
                $removedCount++
            }
            if ($hasIncompatCetDir) {
                if (Remove-DirectorySafe -ParentDir $DstCetParent -TargetDir $incompatCetDir -Label ("incompatible CET mods/${incompatMod}Dev")) {
                    $removedCount++
                }
            }
            $incompatRegex = '^' + [regex]::Escape($incompatMod) + '.*\.(archive|xl)$'
            foreach ($f in $incompatFiles) {
                $fParent = Normalize-FullDir ([System.IO.Path]::GetDirectoryName($f.FullName))
                if (-not $fParent.Equals($dstArchiveNorm, [StringComparison]::OrdinalIgnoreCase)) {
                    throw "Path safety violation for incompatible archive: '$($f.FullName)' is not a direct child of '$dstArchiveNorm'."
                }
                if ($f.Name -notmatch $incompatRegex) {
                    throw "Filename safety violation for incompatible archive: '$($f.Name)'."
                }
                [System.IO.File]::Delete($f.FullName)
                $removedCount++
            }
            if ($hasIncompatMarker) {
                $mParent = Normalize-FullDir ([System.IO.Path]::GetDirectoryName($incompatMarker))
                if (-not $mParent.Equals($GameFull, [StringComparison]::OrdinalIgnoreCase)) {
                    throw "Path safety violation for incompatible marker: '$incompatMarker'."
                }
                [System.IO.File]::Delete($incompatMarker)
                $removedCount++
            }
            [Console]::Error.WriteLine(("INCOMPATIBLE_MOD_REMOVED: Removed {0} {1} artifact(s) from '{2}'." -f $removedCount, $incompatMod, $GameFull))
        }
    }
}

# ---------------------------------------------------------------------------
# 2. Collect Source Payload, Expected Destinations & Deterministic Content SHA-256
# ---------------------------------------------------------------------------
$manifestLines = New-Object System.Collections.ArrayList
$expectedDstDirs = New-Object System.Collections.ArrayList
$expectedDstFiles = New-Object System.Collections.ArrayList
$expectedMirrorCounts = @{}
$allowNameSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

foreach ($pair in @(
    @{ Root = $SrcScriptsDir; DstRoot = $DstScriptsDir; Tag = "scripts/$ModFolderName" },
    @{ Root = $SrcTweaksDir;  DstRoot = $DstTweaksDir;  Tag = "tweaks/$ModFolderName" },
    @{ Root = $SrcAudiowareDir; DstRoot = $DstAudiowareDir; Tag = "audioware/$ModFolderName" }
)) {
    if ([System.IO.Directory]::Exists($pair.Root)) {
        [void]$expectedDstDirs.Add($pair.DstRoot)
        $rootPrefix = (Normalize-FullDir $pair.Root) + '\'
        $files = @(Get-ChildItem -LiteralPath $pair.Root -Recurse -File | Sort-Object FullName)
        $expectedMirrorCounts[$pair.DstRoot] = $files.Count
        foreach ($f in $files) {
            $relWin = $f.FullName.Substring($rootPrefix.Length)
            $rel = $relWin.Replace('\', '/')
            $h = Get-FileSha256Hex $f.FullName
            [void]$manifestLines.Add(("{0}/{1}:{2}" -f $pair.Tag, $rel, $h))
            [void]$expectedDstFiles.Add(@{ Dst = (Join-Path $pair.DstRoot $relWin); Sha256 = $h; Length = [long]$f.Length })
        }
    }
}

$allowlistedArchives = New-Object System.Collections.ArrayList
$voicePackArchives = New-Object System.Collections.ArrayList
if ([System.IO.Directory]::Exists($SrcArchiveDir)) {
    $archCandidates = @(Get-ChildItem -LiteralPath $SrcArchiveDir -File | Sort-Object Name)
    foreach ($af in $archCandidates) {
        $isMatchingArchive = ($af.Name -like ($ArchivePrefix + '*.archive'))
        $isMatchingXl      = ($af.Name -like ($ArchivePrefix + '*.xl'))
        if ($isMatchingArchive -or $isMatchingXl) {
            if ($af.Name -like ($ArchivePrefix + '_Voices_*.archive')) {
                [void]$voicePackArchives.Add($af.Name)
            }
            [void]$allowlistedArchives.Add($af)
            [void]$allowNameSet.Add($af.Name)
            $h = Get-FileSha256Hex $af.FullName
            [void]$manifestLines.Add(("archive/{0}:{1}" -f $af.Name.ToLowerInvariant(), $h))
            [void]$expectedDstFiles.Add(@{ Dst = (Join-Path $DstArchiveDir $af.Name); Sha256 = $h; Length = [long]$af.Length })
        }
    }
}
if ($allowlistedArchives.Count -gt 0) {
    [void]$expectedDstDirs.Add($DstArchiveDir)
}
if ($voicePackArchives.Count -gt 1) {
    throw "Refusing deploy: multiple competing voice packs found in '$SrcArchiveDir': $($voicePackArchives -join ', '). Keep only one ${ArchivePrefix}_Voices_*.archive in archive/pc/mod/."
}

$cetFilesToCopy = New-Object System.Collections.ArrayList
$cetExpectedDstSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
$cetExpectedSubDirSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
if ($IncludeCetDevHarness -and [System.IO.Directory]::Exists($SrcCetDir)) {
    $srcCetNorm = [System.IO.Path]::GetFullPath($SrcCetDir).TrimEnd('\', '/')
    $srcCetLuaFiles = @(Get-ChildItem -LiteralPath $srcCetNorm -Filter '*.lua' -File -Recurse -ErrorAction SilentlyContinue | Sort-Object FullName)
    foreach ($cf in $srcCetLuaFiles) {
        $relWin = $cf.FullName.Substring($srcCetNorm.Length + 1)
        $relPosix = $relWin.Replace('\', '/').ToLowerInvariant()
        $dstCetPath = [System.IO.Path]::GetFullPath((Join-Path $DstCetDir $relWin))
        $dstCetSubDir = [System.IO.Path]::GetDirectoryName($dstCetPath)
        [void]$cetFilesToCopy.Add(@{ Src = $cf.FullName; Rel = $relWin; RelPosix = $relPosix; Dst = $dstCetPath })
        [void]$cetExpectedDstSet.Add($dstCetPath)
        if (-not [string]::IsNullOrWhiteSpace($dstCetSubDir) -and $cetExpectedSubDirSet.Add($dstCetSubDir)) {
            [void]$expectedDstDirs.Add($dstCetSubDir)
        }
        $h = Get-FileSha256Hex $cf.FullName
        [void]$manifestLines.Add(("cet/{0}:{1}" -f $relPosix, $h))
        [void]$expectedDstFiles.Add(@{ Dst = $dstCetPath; Sha256 = $h; Length = [long]$cf.Length })
    }
}
if ($IncludeCetDevHarness -and $cetFilesToCopy.Count -gt 0) {
    if ($cetExpectedSubDirSet.Add([System.IO.Path]::GetFullPath($DstCetDir))) {
        [void]$expectedDstDirs.Add($DstCetDir)
    }
}

$manifestArray = @($manifestLines)
[Array]::Sort($manifestArray, [StringComparer]::Ordinal)
$contentHash = Get-StringSha256Hex ($manifestArray -join "`n")

$allDestinationsValid = $true
foreach ($ed in $expectedDstDirs) {
    if (-not [System.IO.Directory]::Exists($ed)) {
        $allDestinationsValid = $false
        break
    }
}
if ($allDestinationsValid) {
    foreach ($mk in $expectedMirrorCounts.Keys) {
        $dstMirrorFiles = @(Get-ChildItem -LiteralPath $mk -Recurse -File -ErrorAction SilentlyContinue)
        if ($dstMirrorFiles.Count -ne $expectedMirrorCounts[$mk]) {
            $allDestinationsValid = $false
            break
        }
    }
}
if ($allDestinationsValid -and [System.IO.Directory]::Exists($DstArchiveDir)) {
    foreach ($stalePat in @(($ArchivePrefix + '*.archive'), ($ArchivePrefix + '*.xl'))) {
        foreach ($ef in @(Get-ChildItem -LiteralPath $DstArchiveDir -Filter $stalePat -File -ErrorAction SilentlyContinue)) {
            if (-not $allowNameSet.Contains($ef.Name)) {
                $allDestinationsValid = $false
                break
            }
        }
        if (-not $allDestinationsValid) { break }
    }
}
if ($allDestinationsValid -and [System.IO.Directory]::Exists($DstCetParent)) {
    if (-not $IncludeCetDevHarness) {
        if ([System.IO.Directory]::Exists($DstCetDir)) {
            $allDestinationsValid = $false
        } else {
            foreach ($cd in @(Get-ChildItem -LiteralPath $DstCetParent -Directory -Force -ErrorAction SilentlyContinue)) {
                if ($cd.Name -match '^Edgerunners207[0-9A-Za-z_]*Dev$') {
                    $allDestinationsValid = $false
                    break
                }
            }
        }
    } else {
        foreach ($cd in @(Get-ChildItem -LiteralPath $DstCetParent -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($cd.Name -match '^Edgerunners207[0-9A-Za-z_]*Dev$' -and (-not $cd.Name.Equals($CetModName, [StringComparison]::OrdinalIgnoreCase))) {
                $allDestinationsValid = $false
                break
            }
        }
        if ($allDestinationsValid -and [System.IO.Directory]::Exists($DstCetDir)) {
            foreach ($dl in @(Get-ChildItem -LiteralPath $DstCetDir -Filter '*.lua' -File -Recurse -ErrorAction SilentlyContinue)) {
                if (-not $cetExpectedDstSet.Contains([System.IO.Path]::GetFullPath($dl.FullName))) {
                    $allDestinationsValid = $false
                    break
                }
            }
        }
    }
}
if ($allDestinationsValid) {
    foreach ($efEntry in $expectedDstFiles) {
        if (-not [System.IO.File]::Exists($efEntry.Dst)) {
            $allDestinationsValid = $false
            break
        }
        $dstInfo = New-Object System.IO.FileInfo($efEntry.Dst)
        if ($dstInfo.Length -ne $efEntry.Length) {
            $allDestinationsValid = $false
            break
        }
        if (-not (Get-FileSha256Hex $efEntry.Dst).Equals($efEntry.Sha256, [StringComparison]::OrdinalIgnoreCase)) {
            $allDestinationsValid = $false
            break
        }
    }
}

if (-not $Force -and $allDestinationsValid) {
    $mkRes = Read-JsonFileShared -Path $markerPath
    if ($mkRes.Status -eq 'Ok') {
        $existingMarker = $mkRes.Value
        $prevHash = [string](Get-JsonProp $existingMarker 'content_sha256' '')
        $prevMod  = [string](Get-JsonProp $existingMarker 'mod_folder_name' '')
        $prevArch = [string](Get-JsonProp $existingMarker 'archive_prefix' '')
        $prevCet  = [string](Get-JsonProp $existingMarker 'cet_mod_name' '')
        $prevIncCetProp = $existingMarker.PSObject.Properties['include_cet_dev_harness']
        $prevIncCetValid = ($null -ne $prevIncCetProp) -and ([bool]$prevIncCetProp.Value -eq [bool]$IncludeCetDevHarness)
        if ($prevHash.Equals($contentHash, [StringComparison]::OrdinalIgnoreCase) -and
            $prevMod.Equals($ModFolderName, [StringComparison]::OrdinalIgnoreCase) -and
            $prevArch.Equals($ArchivePrefix, [StringComparison]::OrdinalIgnoreCase) -and
            $prevCet.Equals($CetModName, [StringComparison]::OrdinalIgnoreCase) -and
            $prevIncCetValid) {
            Write-Output "DEPLOY_SKIPPED content_sha256=$contentHash copies=0"
            exit 0
        }
    }
}

if ($DryRun) {
    Write-Output "DEPLOY_DRYRUN content_sha256=$contentHash archives=$($allowlistedArchives.Count) cet_files=$($cetFilesToCopy.Count)"
    exit 0
}

# Invalidate existing marker BEFORE mutating <GameDir> so an interrupted deploy never leaves a stale valid marker
if ([System.IO.File]::Exists($markerPath)) {
    [System.IO.File]::Delete($markerPath)
}

# ---------------------------------------------------------------------------
# 3. Mirror Scripts & Tweaks
# ---------------------------------------------------------------------------
$copiedCount = 0
if ([System.IO.Directory]::Exists($SrcScriptsDir)) {
    Invoke-RobocopyMirror -SrcDir $SrcScriptsDir -DstDir $DstScriptsDir
    $copiedCount++
}
if ([System.IO.Directory]::Exists($SrcTweaksDir)) {
    Invoke-RobocopyMirror -SrcDir $SrcTweaksDir -DstDir $DstTweaksDir
    $copiedCount++
}
if ([System.IO.Directory]::Exists($SrcAudiowareDir)) {
    Invoke-RobocopyMirror -SrcDir $SrcAudiowareDir -DstDir $DstAudiowareDir
    $copiedCount++
}

# ---------------------------------------------------------------------------
# 4. Sync Allowlisted Archives & .xl (SHA-256 skip + stale cleanup)
# ---------------------------------------------------------------------------
if (-not [System.IO.Directory]::Exists($DstArchiveDir)) {
    [System.IO.Directory]::CreateDirectory($DstArchiveDir) | Out-Null
}

$allowSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
foreach ($af in $allowlistedArchives) {
    [void]$allowSet.Add($af.Name)
    $dstFile = Join-Path $DstArchiveDir $af.Name
    $needsCopy = $true
    if ([System.IO.File]::Exists($dstFile)) {
        $srcH = Get-FileSha256Hex $af.FullName
        $dstH = Get-FileSha256Hex $dstFile
        if ($srcH.Equals($dstH, [StringComparison]::OrdinalIgnoreCase)) {
            $needsCopy = $false
        }
    }
    if ($needsCopy) {
        Write-AtomicFileCopy -SrcPath $af.FullName -DstPath $dstFile
        $copiedCount++
    }
}

# Remove stale <ArchivePrefix>*.archive and <ArchivePrefix>*.xl not in allowlist (other mods untouched)
foreach ($stalePattern in @(($ArchivePrefix + '*.archive'), ($ArchivePrefix + '*.xl'))) {
    $existingModFiles = @(Get-ChildItem -LiteralPath $DstArchiveDir -Filter $stalePattern -File -ErrorAction SilentlyContinue)
    foreach ($ef in $existingModFiles) {
        if (-not $allowSet.Contains($ef.Name)) {
            [System.IO.File]::Delete($ef.FullName)
        }
    }
}

# ---------------------------------------------------------------------------
# 5. CET Dev Harness Handling (default: zero *Dev dirs; -IncludeCetDevHarness: exclusive)
# ---------------------------------------------------------------------------
if (-not $IncludeCetDevHarness) {
    if ([System.IO.Directory]::Exists($DstCetDir)) {
        $null = Remove-DirectorySafe -ParentDir $DstCetParent -TargetDir $DstCetDir -Label 'CET mods'
    }
    if ([System.IO.Directory]::Exists($DstCetParent)) {
        foreach ($cd in @(Get-ChildItem -LiteralPath $DstCetParent -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($cd.Name -match '^Edgerunners207[0-9A-Za-z_]*Dev$') {
                $null = Remove-DirectorySafe -ParentDir $DstCetParent -TargetDir $cd.FullName -Label ("stale CET mods/$($cd.Name)")
            }
        }
    }
} else {
    if ([System.IO.Directory]::Exists($DstCetParent)) {
        foreach ($cd in @(Get-ChildItem -LiteralPath $DstCetParent -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($cd.Name -match '^Edgerunners207[0-9A-Za-z_]*Dev$' -and (-not $cd.Name.Equals($CetModName, [StringComparison]::OrdinalIgnoreCase))) {
                $null = Remove-DirectorySafe -ParentDir $DstCetParent -TargetDir $cd.FullName -Label ("sibling CET mods/$($cd.Name)")
            }
        }
    }
    if ($cetFilesToCopy.Count -gt 0) {
        if (-not [System.IO.Directory]::Exists($DstCetDir)) {
            [System.IO.Directory]::CreateDirectory($DstCetDir) | Out-Null
        }
        foreach ($cfItem in $cetFilesToCopy) {
            $cfPath = [string]$cfItem.Src
            $dstCetFile = [string]$cfItem.Dst
            $dstCetSub = [System.IO.Path]::GetDirectoryName($dstCetFile)
            if (-not [string]::IsNullOrWhiteSpace($dstCetSub) -and (-not [System.IO.Directory]::Exists($dstCetSub))) {
                [System.IO.Directory]::CreateDirectory($dstCetSub) | Out-Null
            }
            $needsCopy = $true
            if ([System.IO.File]::Exists($dstCetFile)) {
                if ((Get-FileSha256Hex $cfPath).Equals((Get-FileSha256Hex $dstCetFile), [StringComparison]::OrdinalIgnoreCase)) {
                    $needsCopy = $false
                }
            }
            if ($needsCopy) {
                Write-AtomicFileCopy -SrcPath $cfPath -DstPath $dstCetFile
                $copiedCount++
            }
        }
        # Prune stale .lua files under $DstCetDir not present in source harness (preserve CET runtime files)
        foreach ($dstLua in @(Get-ChildItem -LiteralPath $DstCetDir -Filter '*.lua' -File -Recurse -ErrorAction SilentlyContinue)) {
            $dstLuaFull = [System.IO.Path]::GetFullPath($dstLua.FullName)
            if (-not $cetExpectedDstSet.Contains($dstLuaFull)) {
                [System.IO.File]::Delete($dstLuaFull)
                $copiedCount++
            }
        }
        $dstCetSubDirs = @(Get-ChildItem -LiteralPath $DstCetDir -Directory -Recurse -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Length } -Descending)
        foreach ($subDir in $dstCetSubDirs) {
            try {
                $entries = @(Get-ChildItem -LiteralPath $subDir.FullName -Force -ErrorAction SilentlyContinue)
                if ($entries.Count -eq 0) {
                    [System.IO.Directory]::Delete($subDir.FullName, $false)
                }
            } catch {}
        }
    }
}

# ---------------------------------------------------------------------------
# 6. Write Atomic Per-Mod Marker
# ---------------------------------------------------------------------------
$markerObj = [ordered]@{
    source_path             = $SourceFull
    mod_folder_name         = $ModFolderName
    archive_prefix          = $ArchivePrefix
    cet_mod_name            = $CetModName
    include_cet_dev_harness = [bool]$IncludeCetDevHarness
    content_sha256          = $contentHash
    deployed_utc            = [DateTime]::UtcNow.ToString('o')
}
Write-AtomicText -DstPath $markerPath -Content ($markerObj | ConvertTo-Json -Depth 4)
Write-Output "DEPLOY_OK content_sha256=$contentHash copies=$copiedCount"
exit 0
