<#
.SYNOPSIS
    Modular, sandboxed offline unit & integration test suite for check_repo_hygiene.ps1
    and install_git_hooks.ps1.

.DESCRIPTION
    Runs exclusively inside disposable %TEMP%\cp_hygiene_test_<pid>_<guid8> repositories
    cleaned up deterministically in finally. Never modifies real repositories, <GameDir>,
    <SavedGames>, ~/.gemini, ~/.kimi-code, or Pipe-master (which remains unconditionally
    refused by name).

    Use -Filter '<wildcard>' to run a single atomic scenario in isolation on retry.
    Strictly 7-bit ASCII, zero BOM, Windows PowerShell 5.1 compatible.
#>

[CmdletBinding()]
param(
    [string]$Filter = '*'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ToolsDir       = Split-Path -Parent $MyInvocation.MyCommand.Path
$CheckerScript  = Join-Path $ToolsDir 'check_repo_hygiene.ps1'
$HookInstaller  = Join-Path $ToolsDir 'install_git_hooks.ps1'

$SandboxName    = "cp_hygiene_test_{0}_{1}" -f $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
$SandboxRoot    = [System.IO.Path]::GetFullPath((Join-Path $env:TEMP $SandboxName)).TrimEnd('\', '/')
$SandboxPrefix  = $SandboxRoot + '\'
[void][System.IO.Directory]::CreateDirectory($SandboxRoot)

$Utf8NoBom      = New-Object System.Text.UTF8Encoding($false)
$PassCount      = 0
$FailCount      = 0
$SkipCount      = 0

function Assert-InSandbox {
    param([string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
    if (-not $full.Equals($SandboxRoot, [StringComparison]::OrdinalIgnoreCase) -and
        -not $full.StartsWith($SandboxPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "SANDBOX GUARD VIOLATION: '$full' is outside '$SandboxRoot'."
    }
    return $full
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

function Format-ProcArg {
    param([string]$Arg)
    if ($null -eq $Arg -or $Arg.Length -eq 0) { return '""' }
    if ($Arg -notmatch '[\s"]') { return $Arg }
    return ('"' + ($Arg -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"')
}

function Invoke-Proc {
    param(
        [Parameter(Mandatory = $true)][string]$FileName,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$WorkingDir,
        [hashtable]$EnvOverrides = @{}
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FileName
    $psi.WorkingDirectory = $WorkingDir
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.Arguments = (($Arguments | ForEach-Object { Format-ProcArg $_ }) -join ' ')

    foreach ($k in @('GIT_AUTHOR_NAME', 'GIT_AUTHOR_EMAIL', 'GIT_COMMITTER_NAME', 'GIT_COMMITTER_EMAIL', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE')) {
        if ($psi.EnvironmentVariables.ContainsKey($k)) {
            $psi.EnvironmentVariables.Remove($k)
        }
    }
    foreach ($ek in $EnvOverrides.Keys) {
        $psi.EnvironmentVariables[$ek] = [string]$EnvOverrides[$ek]
    }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $outText = $proc.StandardOutput.ReadToEnd()
        $proc.WaitForExit()
        $errText = $errTask.GetAwaiter().GetResult()
        return [PSCustomObject]@{
            ExitCode = $proc.ExitCode
            StdOut   = $outText
            StdErr   = $errText
            Combined = ($outText + "`n" + $errText).Trim()
        }
    } finally {
        $proc.Dispose()
    }
}

function New-TempGitRepo {
    param(
        [Parameter(Mandatory = $true)][string]$SubPath,
        [string]$UserName = 'Alan',
        [string]$UserEmail = '6239170+flowac@users.noreply.github.com'
    )
    $repoDir = Assert-InSandbox (Join-Path $SandboxRoot $SubPath)
    [void][System.IO.Directory]::CreateDirectory($repoDir)
    $r1 = Invoke-Proc -FileName 'git' -Arguments @('init', '-q') -WorkingDir $repoDir
    Assert-Equal $r1.ExitCode 0 ("git init failed: " + $r1.Combined)
    $r2 = Invoke-Proc -FileName 'git' -Arguments @('config', 'user.name', $UserName) -WorkingDir $repoDir
    Assert-Equal $r2.ExitCode 0 ("git config user.name failed: " + $r2.Combined)
    $r3 = Invoke-Proc -FileName 'git' -Arguments @('config', 'user.email', $UserEmail) -WorkingDir $repoDir
    Assert-Equal $r3.ExitCode 0 ("git config user.email failed: " + $r3.Combined)
    return $repoDir
}

function Write-RepoText {
    param(
        [string]$RepoDir,
        [string]$RelPath,
        [string]$Content
    )
    $abs = Assert-InSandbox (Join-Path $RepoDir ($RelPath.Replace('/', '\')))
    $parent = Split-Path -Parent $abs
    if (-not [System.IO.Directory]::Exists($parent)) {
        [void][System.IO.Directory]::CreateDirectory($parent)
    }
    [System.IO.File]::WriteAllText($abs, $Content, $Utf8NoBom)
}

function Write-RepoBytes {
    param(
        [string]$RepoDir,
        [string]$RelPath,
        [byte[]]$Bytes
    )
    $abs = Assert-InSandbox (Join-Path $RepoDir ($RelPath.Replace('/', '\')))
    $parent = Split-Path -Parent $abs
    if (-not [System.IO.Directory]::Exists($parent)) {
        [void][System.IO.Directory]::CreateDirectory($parent)
    }
    [System.IO.File]::WriteAllBytes($abs, $Bytes)
}

function Invoke-Hygiene {
    param(
        [string]$RepoDir,
        [switch]$Staged,
        [switch]$Json,
        [hashtable]$EnvOverrides = @{}
    )
    $argsList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CheckerScript, '-RepoRoot', $RepoDir)
    if ($Staged) { $argsList += '-Staged' }
    if ($Json) { $argsList += '-Json' }
    return (Invoke-Proc -FileName 'powershell.exe' -Arguments $argsList -WorkingDir $RepoDir -EnvOverrides $EnvOverrides)
}

function Invoke-HookInstaller {
    param(
        [string[]]$ExtraArgs,
        [string]$WorkingDir = $SandboxRoot
    )
    $argsList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $HookInstaller) + $ExtraArgs
    return (Invoke-Proc -FileName 'powershell.exe' -Arguments $argsList -WorkingDir $WorkingDir)
}

function Run-AtomicTest {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Body
    )
    if ($Name -notlike $Filter) {
        $script:SkipCount++
        return
    }
    try {
        & $Body
        Write-Host ("[PASS] {0}" -f $Name)
        $script:PassCount++
    } catch {
        Write-Host ("[FAIL] {0}: {1}" -f $Name, $_.Exception.Message)
        $script:FailCount++
    }
}

try {
    # T01: Clean baseline pass (text, allowed placeholders, allowed binaries, < 2 MiB PNG)
    Run-AtomicTest 'T01_CleanBaselinePass' {
        $repo = New-TempGitRepo -SubPath 't01\sample-repo'
        Write-RepoText -RepoDir $repo -RelPath 'README.md' -Content ("# Clean Doc`nOwner: Alan <6239170+flowac@users.noreply.github.com>`n" +
            "Placeholders: C:\Users\<user>\a C:\Users\<name>\b C:\Users\<username>\c /Users/<you> /Users/{username} C:\Users\Public\d C:\Users\Default\e /Users/Shared/f`n" +
            "Regex example: /Users/([A-Za-z0-9._<>-]+)`n")
        Write-RepoText -RepoDir $repo -RelPath 'tools/helper.ps1' -Content "Set-StrictMode -Version Latest`nWrite-Output 'ok'`n"
        Write-RepoText -RepoDir $repo -RelPath 'r6/scripts/mod.reds' -Content "public func Hello() -> Void {}`n"
        Write-RepoText -RepoDir $repo -RelPath 'config.json' -Content "{`"ok`": true}`n"
        # Non-UTF8 binary bytes in allowed .archive, .mp3, and < 1 MiB .png
        $binPayload = [byte[]]@(0xFF, 0xFE, 0x89, 0x50, 0x4E, 0x47, 0x00, 0xC3, 0x28, 0x99)
        Write-RepoBytes -RepoDir $repo -RelPath 'archive/mod.archive' -Bytes $binPayload
        Write-RepoBytes -RepoDir $repo -RelPath 'assets/track.mp3' -Bytes $binPayload
        $smallPng = New-Object byte[] 102400
        $smallPng[0] = 0x89; $smallPng[1] = 0x50; $smallPng[2] = 0x4E; $smallPng[3] = 0x47
        Write-RepoBytes -RepoDir $repo -RelPath 'assets/icon.png' -Bytes $smallPng

        $res = Invoke-Hygiene -RepoDir $repo
        Assert-Equal $res.ExitCode 0 ("Expected clean repo pass, got: " + $res.Combined)
    }

    # T02: Bad git author/email config + GIT_AUTHOR_*/GIT_COMMITTER_* env overrides
    Run-AtomicTest 'T02_GitIdentityConfigAndEnvOverrides' {
        $repoBadName = New-TempGitRepo -SubPath 't02\bad-name' -UserName 'NotAlan'
        Write-RepoText -RepoDir $repoBadName -RelPath 'a.txt' -Content "ok`n"
        $r1 = Invoke-Hygiene -RepoDir $repoBadName
        Assert-True ($r1.ExitCode -ne 0) 'Bad user.name should fail'
        Assert-True ($r1.Combined -match 'git-identity') ("Expected git-identity rule, got: " + $r1.Combined)

        $repoBadEmail = New-TempGitRepo -SubPath 't02\bad-email' -UserEmail ('wrong' + '@example.com')
        Write-RepoText -RepoDir $repoBadEmail -RelPath 'a.txt' -Content "ok`n"
        $r2 = Invoke-Hygiene -RepoDir $repoBadEmail
        Assert-True ($r2.ExitCode -ne 0) 'Bad user.email should fail'
        Assert-True ($r2.Combined -match 'git-identity') ("Expected git-identity rule, got: " + $r2.Combined)

        $repoEnv = New-TempGitRepo -SubPath 't02\env-override'
        Write-RepoText -RepoDir $repoEnv -RelPath 'a.txt' -Content "ok`n"
        $r3 = Invoke-Hygiene -RepoDir $repoEnv -EnvOverrides @{ GIT_AUTHOR_EMAIL = ('spoof' + '@example.com') }
        Assert-True ($r3.ExitCode -ne 0) 'Bad GIT_AUTHOR_EMAIL env override should fail'
        $r4 = Invoke-Hygiene -RepoDir $repoEnv -EnvOverrides @{ GIT_COMMITTER_NAME = 'EvilBot' }
        Assert-True ($r4.ExitCode -ne 0) 'Bad GIT_COMMITTER_NAME env override should fail'
    }

    # T03: Privacy leaks (Windows path both slashes, macOS path, personal email, Steam userdata + Steam64)
    Run-AtomicTest 'T03_PrivacyLeakDetection' {
        $winLeakBack  = 'C:' + '\Users\' + 'jdoe\Downloads\secret.txt'
        $winLeakSlash = 'C:' + '/Users/' + 'jdoe/Downloads/secret.txt'
        $macLeak      = '/' + 'Users/' + 'jdoe/Library/secret.txt'
        $emailLeak    = 'personal.user' + '@example.org'
        $steamPath    = 'Steam' + '\userdata\' + '98765432\1091500\remotecache.vdf'
        $steam64      = '7656119' + '8012345678'

        $cases = @(
            @{ Name = 'win_bs';    Text = "path = $winLeakBack`n";  Expect = 'Windows user path' },
            @{ Name = 'win_fs';    Text = "path = $winLeakSlash`n"; Expect = 'Windows user path' },
            @{ Name = 'mac';       Text = "path = $macLeak`n";      Expect = 'macOS user path' },
            @{ Name = 'email';     Text = "mail = $emailLeak`n";    Expect = 'personal/unexpected email' },
            @{ Name = 'steam_dir'; Text = "dir  = $steamPath`n";    Expect = 'Steam userdata' },
            @{ Name = 'steam64';   Text = "id   = $steam64`n";      Expect = 'Steam64' }
        )
        foreach ($c in $cases) {
            $repo = New-TempGitRepo -SubPath ("t03\" + $c.Name)
            Write-RepoText -RepoDir $repo -RelPath 'notes.txt' -Content $c.Text
            $res = Invoke-Hygiene -RepoDir $repo
            Assert-True ($res.ExitCode -ne 0) ("Case $($c.Name) should fail privacy scan")
            Assert-True ($res.Combined -match [regex]::Escape($c.Expect)) ("Case $($c.Name) output mismatch: " + $res.Combined)
        }
    }

    # T04: Forbidden scratch/secret/binary paths & cp-devkit .kimi exception
    Run-AtomicTest 'T04_ForbiddenPathsAndDevkitKimiException' {
        $forbiddenRelPaths = @(
            '.claude/settings.json',
            '.gemini/scratch.txt',
            '.cursor/rules.md',
            '.kimi/skills/a.md',
            '.kimi-code/config.toml',
            '.env',
            '.env.local',
            'saves/test.sav',
            'meshes/car.glb',
            'meshes/car.blend',
            'meshes/car.blend1',
            'tools/b2_save_slot.txt'
        )
        $idx = 0
        foreach ($fp in $forbiddenRelPaths) {
            $idx++
            $repo = New-TempGitRepo -SubPath ("t04\other_$idx")
            Write-RepoText -RepoDir $repo -RelPath $fp -Content "placeholder`n"
            $res = Invoke-Hygiene -RepoDir $repo
            Assert-True ($res.ExitCode -ne 0) ("Forbidden path '$fp' must fail in non-cp-devkit repo")
            Assert-True ($res.Combined -match 'forbidden-path') ("Expected forbidden-path for '$fp', got: " + $res.Combined)
        }

        # .kimi/** IS allowed inside cp-devkit, while .kimi-code/ is still forbidden inside cp-devkit
        $devkitRepo = New-TempGitRepo -SubPath 't04\devkit_ok\cp-devkit'
        Write-RepoText -RepoDir $devkitRepo -RelPath '.kimi/rules/AGENTS.md' -Content "# Kimi rules`n"
        $rOk = Invoke-Hygiene -RepoDir $devkitRepo
        Assert-Equal $rOk.ExitCode 0 (".kimi/** must be allowed in cp-devkit, got: " + $rOk.Combined)

        Write-RepoText -RepoDir $devkitRepo -RelPath '.kimi-code/state.json' -Content "{}`n"
        $rBad = Invoke-Hygiene -RepoDir $devkitRepo
        Assert-True ($rBad.ExitCode -ne 0) '.kimi-code/ must still fail inside cp-devkit'
    }

    # T05: Oversized PNG (> 2 MiB) rejected vs exact 2 MiB / < 1 MiB PNG allowed
    Run-AtomicTest 'T05_PngSizeBoundary' {
        $repo = New-TempGitRepo -SubPath 't05\png-repo'
        $exactLimit = New-Object byte[] 2097152
        Write-RepoBytes -RepoDir $repo -RelPath 'ok.png' -Bytes $exactLimit
        $rOk = Invoke-Hygiene -RepoDir $repo
        Assert-Equal $rOk.ExitCode 0 ("Exact 2 MiB PNG should pass, got: " + $rOk.Combined)

        $overLimit = New-Object byte[] 2097153
        Write-RepoBytes -RepoDir $repo -RelPath 'too_big.png' -Bytes $overLimit
        $rFail = Invoke-Hygiene -RepoDir $repo
        Assert-True ($rFail.ExitCode -ne 0) '2 MiB + 1 byte PNG must fail'
        Assert-True ($rFail.Combined -match 'oversized-png') ("Expected oversized-png, got: " + $rFail.Combined)
    }

    # T06: PowerShell .ps1 / .psm1 encoding (non-ASCII, BOM) and PS 5.1 parse error
    Run-AtomicTest 'T06_PowerShellAsciiBomAndParse' {
        $rNonAscii = New-TempGitRepo -SubPath 't06\nonascii'
        $badBytes = [byte[]]@(0x23, 0x20, 0xE2, 0x80, 0x94, 0x0A) # "# <em-dash>\n"
        Write-RepoBytes -RepoDir $rNonAscii -RelPath 'tools/bad.ps1' -Bytes $badBytes
        $res1 = Invoke-Hygiene -RepoDir $rNonAscii
        Assert-True ($res1.ExitCode -ne 0) 'Non-ASCII .ps1 must fail'
        Assert-True ($res1.Combined -match 'non-ASCII') ("Expected non-ASCII error, got: " + $res1.Combined)

        $rBom = New-TempGitRepo -SubPath 't06\bom'
        $bomBytes = [byte[]]@(0xEF, 0xBB, 0xBF) + [System.Text.Encoding]::ASCII.GetBytes("Write-Output 'hi'`n")
        Write-RepoBytes -RepoDir $rBom -RelPath 'tools/bom.psm1' -Bytes $bomBytes
        $res2 = Invoke-Hygiene -RepoDir $rBom
        Assert-True ($res2.ExitCode -ne 0) 'UTF-8 BOM .psm1 must fail'
        Assert-True ($res2.Combined -match 'BOM') ("Expected BOM error, got: " + $res2.Combined)

        $rParse = New-TempGitRepo -SubPath 't06\parse'
        Write-RepoText -RepoDir $rParse -RelPath 'tools/broken.ps1' -Content "function Broken {`n    if (`$true) {`n"
        $res3 = Invoke-Hygiene -RepoDir $rParse
        Assert-True ($res3.ExitCode -ne 0) 'Syntax-broken .ps1 must fail'
        Assert-True ($res3.Combined -match 'ps-parse') ("Expected ps-parse error, got: " + $res3.Combined)
    }

    # T07: Strict UTF-8 no-BOM on .md, .reds, .lua, .yaml, .toml, .json
    Run-AtomicTest 'T07_StrictUtf8NoBomExtensions' {
        $exts = @('.md', '.reds', '.lua', '.yaml', '.toml', '.json')
        foreach ($ext in $exts) {
            $tag = $ext.TrimStart('.')
            $repoBom = New-TempGitRepo -SubPath ("t07\bom_$tag")
            $bomBytes = [byte[]]@(0xEF, 0xBB, 0xBF) + [System.Text.Encoding]::ASCII.GetBytes("ok`n")
            Write-RepoBytes -RepoDir $repoBom -RelPath ("sample$ext") -Bytes $bomBytes
            $rBom = Invoke-Hygiene -RepoDir $repoBom
            Assert-True ($rBom.ExitCode -ne 0) ("UTF-8 BOM must fail on *$ext")
            Assert-True ($rBom.Combined -match 'BOM') ("Expected BOM message on *$ext, got: " + $rBom.Combined)

            $repoBadUtf8 = New-TempGitRepo -SubPath ("t07\badutf8_$tag")
            $invalidUtf8 = [byte[]]@(0x61, 0x62, 0xFF, 0xFE, 0x80, 0x0A)
            Write-RepoBytes -RepoDir $repoBadUtf8 -RelPath ("bad$ext") -Bytes $invalidUtf8
            $rBad = Invoke-Hygiene -RepoDir $repoBadUtf8
            Assert-True ($rBad.ExitCode -ne 0) ("Invalid UTF-8 must fail on *$ext")
            Assert-True ($rBad.Combined -match 'encoding') ("Expected encoding error on *$ext, got: " + $rBad.Combined)
        }
    }

    # T08: Size caps on .md and tools/cet_dev_harness/scenarios*.lua (500 L / < 46080 B)
    Run-AtomicTest 'T08_DefaultSizeCapDocAndScenarios' {
        # Exact 500 lines passes; 501 fails
        $repoLines = New-TempGitRepo -SubPath 't08\lines'
        Write-RepoText -RepoDir $repoLines -RelPath 'docs/guide.md' -Content (("a`n") * 500)
        Write-RepoText -RepoDir $repoLines -RelPath 'tools/cet_dev_harness/scenarios/part1.lua' -Content (("-- x`n") * 500)
        $r500 = Invoke-Hygiene -RepoDir $repoLines
        Assert-Equal $r500.ExitCode 0 ("Exact 500 lines should pass, got: " + $r500.Combined)

        Write-RepoText -RepoDir $repoLines -RelPath 'docs/guide.md' -Content (("a`n") * 501)
        $r501 = Invoke-Hygiene -RepoDir $repoLines
        Assert-True ($r501.ExitCode -ne 0) '501-line .md must fail'
        Assert-True ($r501.Combined -match 'size-cap') ("Expected size-cap, got: " + $r501.Combined)

        # Reset doc, exceed 500 lines on scenarios_extra.lua
        Write-RepoText -RepoDir $repoLines -RelPath 'docs/guide.md' -Content "ok`n"
        Write-RepoText -RepoDir $repoLines -RelPath 'tools/cet_dev_harness/scenarios/part1.lua' -Content (("-- x`n") * 501)
        $rLua501 = Invoke-Hygiene -RepoDir $repoLines
        Assert-True ($rLua501.ExitCode -ne 0) '501-line scenarios/part1.lua must fail'

        # Exact 46079 bytes passes; 46080 bytes fails (under 500 lines)
        $repoBytes = New-TempGitRepo -SubPath 't08\bytes'
        $line200 = ('x' * 199) + "`n" # 200 bytes
        $body46000 = $line200 * 230    # 230 lines, 46000 bytes
        $text46079 = $body46000 + ('y' * 78) + "`n" # 231 lines, 46079 bytes
        Write-RepoText -RepoDir $repoBytes -RelPath 'docs/big.md' -Content $text46079
        $rBPass = Invoke-Hygiene -RepoDir $repoBytes
        Assert-Equal $rBPass.ExitCode 0 ("46079-byte .md should pass, got: " + $rBPass.Combined)

        $text46080 = $body46000 + ('y' * 79) + "`n" # 231 lines, 46080 bytes
        Write-RepoText -RepoDir $repoBytes -RelPath 'docs/big.md' -Content $text46080
        $rBFail = Invoke-Hygiene -RepoDir $repoBytes
        Assert-True ($rBFail.ExitCode -ne 0) '46080-byte .md must fail'
        Assert-True ($rBFail.Combined -match 'size-cap') ("Expected size-cap, got: " + $rBFail.Combined)
    }

    # T09: Non-growing legacy ratchet ceilings (cb2079 .md + scenarios/*.lua) and retired cb2076/cb2078 ratchets
    Run-AtomicTest 'T09_LegacyRatchetCeilings' {
        # Helper to build exact N lines and exact B bytes
        function New-ExactContent([int]$Lines, [int]$Bytes) {
            $base = ("a`n") * ($Lines - 1)
            $rem = $Bytes - $base.Length - 1
            Assert-True ($rem -ge 0) "Invalid exact-content parameters"
            return ($base + ('b' * $rem) + "`n")
        }

        # Verify cb2076 and cb2078 scenarios.lua have no legacy ratchet (enforce 500L / <46080B default cap)
        foreach ($retiredRepo in @('cb2076', 'cb2078')) {
            $repoRet = New-TempGitRepo -SubPath ("t09\" + $retiredRepo + "_retired_box\" + $retiredRepo)
            Write-RepoText -RepoDir $repoRet -RelPath 'tools/cet_dev_harness/scenarios.lua' -Content (("-- x`n") * 501)
            $rRetOver = Invoke-Hygiene -RepoDir $repoRet
            Assert-True ($rRetOver.ExitCode -ne 0) ("$retiredRepo scenarios.lua > 500 lines must fail default size-cap after ratchet removal")
            Assert-True ($rRetOver.Combined -match 'size-cap') ("Expected size-cap for $retiredRepo scenarios.lua: " + $rRetOver.Combined)
        }

        foreach ($spec in @(
            @{ Tag = 'cb2079_arch';  Repo = 'cb2079'; RelPath = 'docs/ARCHITECTURE.md';                                 MaxLines = 232;  MaxBytes = 49452 },
            @{ Tag = 'cb2079_audio'; Repo = 'cb2079'; RelPath = 'tools/cet_dev_harness/scenarios/audio_probes.lua';     MaxLines = 1747; MaxBytes = 102342 },
            @{ Tag = 'cb2079_pers';  Repo = 'cb2079'; RelPath = 'tools/cet_dev_harness/scenarios/persistence_probes.lua'; MaxLines = 526; MaxBytes = 29431 }
        )) {
            $repo = New-TempGitRepo -SubPath ("t09\" + $spec.Tag + "_box\" + $spec.Repo)
            $rel = $spec.RelPath

            # Exact ceiling passes
            Write-RepoText -RepoDir $repo -RelPath $rel -Content (New-ExactContent $spec.MaxLines $spec.MaxBytes)
            $rExact = Invoke-Hygiene -RepoDir $repo
            Assert-Equal $rExact.ExitCode 0 ("Exact ratchet ceiling for $($spec.Tag) must pass: " + $rExact.Combined)

            # Shrinking passes
            Write-RepoText -RepoDir $repo -RelPath $rel -Content (New-ExactContent ($spec.MaxLines - 5) ($spec.MaxBytes - 50))
            $rShrink = Invoke-Hygiene -RepoDir $repo
            Assert-Equal $rShrink.ExitCode 0 ("Shrinking under ratchet for $($spec.Tag) must pass: " + $rShrink.Combined)

            # +1 line (within byte cap) fails
            Write-RepoText -RepoDir $repo -RelPath $rel -Content (New-ExactContent ($spec.MaxLines + 1) $spec.MaxBytes)
            $rPlusLine = Invoke-Hygiene -RepoDir $repo
            Assert-True ($rPlusLine.ExitCode -ne 0) ("+1 line above ratchet for $($spec.Tag) must fail")
            Assert-True ($rPlusLine.Combined -match 'size-ratchet') ("Expected size-ratchet for $($spec.Tag)+1L: " + $rPlusLine.Combined)

            # +1 byte (within line cap) fails
            Write-RepoText -RepoDir $repo -RelPath $rel -Content (New-ExactContent $spec.MaxLines ($spec.MaxBytes + 1))
            $rPlusByte = Invoke-Hygiene -RepoDir $repo
            Assert-True ($rPlusByte.ExitCode -ne 0) ("+1 byte above ratchet for $($spec.Tag) must fail")
            Assert-True ($rPlusByte.Combined -match 'size-ratchet') ("Expected size-ratchet for $($spec.Tag)+1B: " + $rPlusByte.Combined)
        }
    }

    # T10: -Staged index-vs-worktree isolation
    Run-AtomicTest 'T10_StagedIndexIsolation' {
        $repo = New-TempGitRepo -SubPath 't10\staged-repo'
        Write-RepoText -RepoDir $repo -RelPath 'doc.md' -Content "# Clean staged version`n"
        $add1 = Invoke-Proc -FileName 'git' -Arguments @('add', 'doc.md') -WorkingDir $repo
        Assert-Equal $add1.ExitCode 0 'git add clean doc.md failed'

        # Corrupt worktree copy AFTER staging (unstaged leak + unstaged forbidden file)
        Write-RepoText -RepoDir $repo -RelPath 'doc.md' -Content ("leak: " + 'badperson' + '@example.com' + "`n")
        Write-RepoText -RepoDir $repo -RelPath '.env' -Content "SECRET=1`n"

        # -Staged MUST PASS (staged blob is clean, .env is unstaged)
        $rStagedOk = Invoke-Hygiene -RepoDir $repo -Staged
        Assert-Equal $rStagedOk.ExitCode 0 ("-Staged must inspect index only; got: " + $rStagedOk.Combined)

        # Full mode MUST FAIL (worktree has email leak + .env)
        $rFullFail = Invoke-Hygiene -RepoDir $repo
        Assert-True ($rFullFail.ExitCode -ne 0) 'Full mode must catch unstaged worktree violations'

        # Now stage the dirty doc.md, then clean the worktree WITHOUT re-staging
        $add2 = Invoke-Proc -FileName 'git' -Arguments @('add', 'doc.md') -WorkingDir $repo
        Assert-Equal $add2.ExitCode 0 'git add dirty doc.md failed'
        Write-RepoText -RepoDir $repo -RelPath 'doc.md' -Content "# Clean worktree again`n"
        [System.IO.File]::Delete((Join-Path $repo '.env'))

        # -Staged MUST FAIL (staged blob still has email leak)
        $rStagedFail = Invoke-Hygiene -RepoDir $repo -Staged
        Assert-True ($rStagedFail.ExitCode -ne 0) '-Staged must fail when staged blob is dirty even if worktree is clean'
        Assert-True ($rStagedFail.Combined -match 'privacy') ("Expected privacy violation on staged blob, got: " + $rStagedFail.Combined)
    }

    # T11: install_git_hooks.ps1 lifecycle (install, idempotence, verify, unmanaged protection, -Force, uninstall, refusal)
    Run-AtomicTest 'T11_HookInstallerLifecycleAndRefusal' {
        $repo = New-TempGitRepo -SubPath 't11\hook-repo'

        # Verify fails before install
        $v0 = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $repo, '-VerifyOnly')
        Assert-True ($v0.ExitCode -ne 0) '-VerifyOnly must fail before install'

        # Install + idempotent re-install + verify
        $i1 = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $repo)
        Assert-Equal $i1.ExitCode 0 ("Install failed: " + $i1.Combined)
        $i2 = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $repo)
        Assert-Equal $i2.ExitCode 0 ("Idempotent re-install failed: " + $i2.Combined)
        $v1 = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $repo, '-VerifyOnly')
        Assert-Equal $v1.ExitCode 0 ("Verify after install failed: " + $v1.Combined)

        # Uninstall removes managed hook
        $u1 = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $repo, '-Uninstall')
        Assert-Equal $u1.ExitCode 0 ("Uninstall failed: " + $u1.Combined)
        Assert-True (-not [System.IO.File]::Exists((Join-Path $repo '.git\hooks\pre-commit'))) 'Managed hook should be deleted'

        # Unmanaged custom hook must be preserved unless -Force
        $hookPath = Assert-InSandbox (Join-Path $repo '.git\hooks\pre-commit')
        [System.IO.File]::WriteAllText($hookPath, "#!/bin/sh`necho custom`n", $Utf8NoBom)
        $iBlocked = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $repo)
        Assert-True ($iBlocked.ExitCode -ne 0) 'Install must refuse to overwrite unmanaged hook without -Force'
        Assert-True ([System.IO.File]::ReadAllText($hookPath).Contains('echo custom')) 'Unmanaged hook content must remain intact'

        $uBlocked = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $repo, '-Uninstall')
        Assert-True ($uBlocked.ExitCode -ne 0) 'Uninstall must refuse to delete unmanaged hook without -Force'

        $iForced = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $repo, '-Force')
        Assert-Equal $iForced.ExitCode 0 ("Install -Force failed: " + $iForced.Combined)
        Assert-True ([System.IO.File]::Exists($hookPath + '.pre-cpdevkit.bak')) 'Backup of unmanaged hook should be created on -Force'

        # Sandboxed cb2079 repo must succeed on install + idempotent re-install + -VerifyOnly
        $sandbox2079 = New-TempGitRepo -SubPath 't11\cb2079'
        $i2079 = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $sandbox2079)
        Assert-Equal $i2079.ExitCode 0 ("Sandboxed cb2079 install must succeed: " + $i2079.Combined)
        $v2079 = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $sandbox2079, '-VerifyOnly')
        Assert-Equal $v2079.ExitCode 0 ("Sandboxed cb2079 -VerifyOnly must succeed: " + $v2079.Combined)

        # Hard refusal of Pipe-master (both by leaf name and resolved git top-level name)
        $fakePipe = New-TempGitRepo -SubPath 't11\Pipe-master'
        $refPipe = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $fakePipe)
        Assert-True ($refPipe.ExitCode -ne 0) 'Pipe-master must always be refused'
        Assert-True ($refPipe.Combined -match 'Refused') ("Expected Refused message for Pipe-master, got: " + $refPipe.Combined)
        $refPipeSub = Assert-InSandbox (Join-Path $fakePipe 'sub')
        [void][System.IO.Directory]::CreateDirectory($refPipeSub)
        $refPipe2 = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $refPipeSub)
        Assert-True ($refPipe2.ExitCode -ne 0) 'Pipe-master subdir must also be refused via resolved git top-level'
    }

    # T12: Live git commit pre-commit hook block and pass inside %TEMP%
    Run-AtomicTest 'T12_LiveGitCommitPreCommitHook' {
        $repo = New-TempGitRepo -SubPath 't12\live-commit'
        $inst = Invoke-HookInstaller -ExtraArgs @('-RepoRoots', $repo)
        Assert-Equal $inst.ExitCode 0 ("Hook install failed: " + $inst.Combined)

        # Stage a violating file (personal email) -> git commit MUST be blocked
        Write-RepoText -RepoDir $repo -RelPath 'notes.md' -Content ("Contact: " + 'leak.test' + '@example.net' + "`n")
        $addBad = Invoke-Proc -FileName 'git' -Arguments @('add', 'notes.md') -WorkingDir $repo
        Assert-Equal $addBad.ExitCode 0 'git add bad file failed'

        $commitBad = Invoke-Proc -FileName 'git' -Arguments @('commit', '-m', 'should fail') -WorkingDir $repo
        Assert-True ($commitBad.ExitCode -ne 0) 'git commit must be blocked by pre-commit hook on violation'
        Assert-True ($commitBad.Combined -match 'privacy') ("Expected privacy message from hook, got: " + $commitBad.Combined)

        # Fix file, stage it -> git commit MUST succeed
        Write-RepoText -RepoDir $repo -RelPath 'notes.md' -Content "# Clean commit`nContact: 6239170+flowac@users.noreply.github.com`n"
        $addGood = Invoke-Proc -FileName 'git' -Arguments @('add', 'notes.md') -WorkingDir $repo
        Assert-Equal $addGood.ExitCode 0 'git add clean file failed'

        $commitGood = Invoke-Proc -FileName 'git' -Arguments @('commit', '-m', 'clean commit') -WorkingDir $repo
        Assert-Equal $commitGood.ExitCode 0 ("git commit should succeed on clean staged file; got: " + $commitGood.Combined)

        # Verify commit was actually recorded
        $logRes = Invoke-Proc -FileName 'git' -Arguments @('log', '-1', '--format=%an <%ae> %s') -WorkingDir $repo
        Assert-Equal $logRes.ExitCode 0 'git log failed'
        Assert-Equal ($logRes.StdOut.Trim()) 'Alan <6239170+flowac@users.noreply.github.com> clean commit' 'Recorded commit metadata'
    }

    # T13: -Json output regression across 0, 1, and >= 2 violations (PS 5.1 List[object] binder fix)
    Run-AtomicTest 'T13_JsonOutputZeroOneAndMultiViolations' {
        # 0 violations (full + staged)
        $repo0 = New-TempGitRepo -SubPath 't13\zero'
        Write-RepoText -RepoDir $repo0 -RelPath 'README.md' -Content "# Clean`n"
        $r0 = Invoke-Hygiene -RepoDir $repo0 -Json
        Assert-Equal $r0.ExitCode 0 ("-Json with 0 violations must exit 0; got: " + $r0.Combined)
        $j0 = $r0.StdOut | ConvertFrom-Json
        Assert-Equal ([bool]$j0.Passed) $true '0-violation Passed must be true'
        Assert-Equal ([string]$j0.Mode) 'full' '0-violation Mode must be full'
        Assert-Equal ([int]$j0.CheckedFiles) 1 '0-violation CheckedFiles must be 1'
        Assert-Equal (@($j0.Violations).Count) 0 '0-violation Violations array must be empty'

        $add0 = Invoke-Proc -FileName 'git' -Arguments @('add', 'README.md') -WorkingDir $repo0
        Assert-Equal $add0.ExitCode 0 'git add README.md failed'
        $r0s = Invoke-Hygiene -RepoDir $repo0 -Staged -Json
        Assert-Equal $r0s.ExitCode 0 ("-Staged -Json with 0 violations must exit 0; got: " + $r0s.Combined)
        $j0s = $r0s.StdOut | ConvertFrom-Json
        Assert-Equal ([bool]$j0s.Passed) $true '0-violation staged Passed must be true'
        Assert-Equal ([string]$j0s.Mode) 'staged' '0-violation staged Mode must be staged'
        Assert-Equal (@($j0s.Violations).Count) 0 '0-violation staged Violations array must be empty'

        # 1 violation
        $repo1 = New-TempGitRepo -SubPath 't13\one'
        Write-RepoText -RepoDir $repo1 -RelPath '.env' -Content "SECRET=1`n"
        $r1 = Invoke-Hygiene -RepoDir $repo1 -Json
        Assert-Equal $r1.ExitCode 1 ("-Json with 1 violation must exit 1; got: " + $r1.Combined)
        $j1 = $r1.StdOut | ConvertFrom-Json
        Assert-Equal ([bool]$j1.Passed) $false '1-violation Passed must be false'
        $v1 = @($j1.Violations)
        Assert-Equal $v1.Count 1 '1-violation count must be 1'
        Assert-Equal ([string]$v1[0].Rule) 'forbidden-path' '1-violation Rule must be forbidden-path'
        Assert-Equal ([string]$v1[0].Path) '.env' '1-violation Path must be .env'

        # >= 2 violations
        $repoN = New-TempGitRepo -SubPath 't13\multi'
        Write-RepoText -RepoDir $repoN -RelPath '.env' -Content "SECRET=1`n"
        Write-RepoText -RepoDir $repoN -RelPath 'notes.md' -Content ("Mail: " + 'leak.multi' + '@example.org' + "`n")
        $badPsBytes = [byte[]]@(0x23, 0x20, 0xE2, 0x80, 0x94, 0x0A)
        Write-RepoBytes -RepoDir $repoN -RelPath 'tools/bad.ps1' -Bytes $badPsBytes
        $rN = Invoke-Hygiene -RepoDir $repoN -Json
        Assert-Equal $rN.ExitCode 1 ("-Json with >=2 violations must exit 1; got: " + $rN.Combined)
        $jN = $rN.StdOut | ConvertFrom-Json
        Assert-Equal ([bool]$jN.Passed) $false 'multi-violation Passed must be false'
        $vN = @($jN.Violations)
        Assert-True ($vN.Count -ge 3) ("Expected >= 3 violations, got " + $vN.Count)
        $rules = @($vN | ForEach-Object { [string]$_.Rule })
        Assert-True ($rules -contains 'forbidden-path') 'multi-violation must include forbidden-path'
        Assert-True ($rules -contains 'privacy') 'multi-violation must include privacy'
        Assert-True ($rules -contains 'encoding') 'multi-violation must include encoding'
    }
} finally {
    if ([System.IO.Directory]::Exists($SandboxRoot)) {
        try {
            Remove-Item -LiteralPath $SandboxRoot -Recurse -Force -ErrorAction SilentlyContinue
        } catch {
            # Best-effort cleanup
        }
    }
}

Write-Host ("`n=== Summary: {0} passed, {1} failed, {2} skipped ===" -f $PassCount, $FailCount, $SkipCount)
if ($FailCount -gt 0 -or ($PassCount -eq 0 -and $SkipCount -eq 0)) {
    exit 1
}
exit 0
