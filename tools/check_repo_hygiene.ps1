<#
.SYNOPSIS
    Fast offline repo-hygiene, privacy, encoding, and size-ratchet gate for CP2077 repos.

.DESCRIPTION
    Audits either the full working tree (git tracked + untracked non-ignored files) or
    exact staged index blobs (-Staged) for:
      1. Git identity (Alan <6239170+flowac@users.noreply.github.com>, including env overrides)
      2. Forbidden scratch/secret/binary paths and oversized PNGs (> 2 MiB)
      3. Encoding & parse hygiene (PS 5.1 7-bit ASCII no-BOM + AST parse; strict UTF-8 no-BOM)
      4. Privacy leak scan on text files (Windows/macOS user paths, personal emails, Steam IDs)
      5. Doc (.md) and CET scenarios*.lua size cap (<= 500 lines and < 46,080 bytes) with
         non-growing legacy ratchet ceilings for cb2076/cb2078/cb2079 baseline files.

    Strictly 7-bit ASCII, zero BOM, Windows PowerShell 5.1 compatible.
#>

[CmdletBinding()]
param(
    [string]$RepoRoot = '',
    [switch]$Staged,
    [switch]$Json,
    [switch]$Quiet
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ExpectedGitName  = 'Alan'
$ExpectedGitEmail = '6239170+flowac@users.noreply.github.com'
$MaxPngBytes      = 2097152
$DefaultMaxLines  = 500
$DefaultMaxBytes  = 46080

# Non-growing legacy ratchet table (exact baseline ceilings for cb2076/cb2078/cb2079)
$LegacyRatchets = @{
    'cb2076|tools/cet_dev_harness/scenarios.lua'                             = @{ MaxLines = 4745; MaxBytes = 236119 }
    'cb2078|tools/cet_dev_harness/scenarios.lua'                             = @{ MaxLines = 2227; MaxBytes = 101328 }
    'cb2079|docs/architecture.md'                                            = @{ MaxLines = 232;  MaxBytes = 49452 }
    'cb2079|tools/cet_dev_harness/scenarios/aero_and_hero_probes.lua'        = @{ MaxLines = 740;  MaxBytes = 46069 }
    'cb2079|tools/cet_dev_harness/scenarios/audio_probes.lua'                = @{ MaxLines = 1747; MaxBytes = 102342 }
    'cb2079|tools/cet_dev_harness/scenarios/core_gameplay.lua'               = @{ MaxLines = 1209; MaxBytes = 69373 }
    'cb2079|tools/cet_dev_harness/scenarios/e2e_and_allcars_aero.lua'        = @{ MaxLines = 1564; MaxBytes = 91363 }
    'cb2079|tools/cet_dev_harness/scenarios/ecu_and_appearances.lua'         = @{ MaxLines = 997;  MaxBytes = 60805 }
    'cb2079|tools/cet_dev_harness/scenarios/fitment_probes.lua'              = @{ MaxLines = 1696; MaxBytes = 98271 }
    'cb2079|tools/cet_dev_harness/scenarios/iconic_callable_probes.lua'      = @{ MaxLines = 896;  MaxBytes = 51453 }
    'cb2079|tools/cet_dev_harness/scenarios/iconic_panam_probes.lua'         = @{ MaxLines = 1636; MaxBytes = 93809 }
    'cb2079|tools/cet_dev_harness/scenarios/nos_and_stance_probes.lua'       = @{ MaxLines = 1662; MaxBytes = 101660 }
    'cb2079|tools/cet_dev_harness/scenarios/persistence_probes.lua'          = @{ MaxLines = 526;  MaxBytes = 29431 }
    'cb2079|tools/cet_dev_harness/scenarios/pursuit_and_cyberware.lua'       = @{ MaxLines = 1242; MaxBytes = 76197 }
    'cb2079|tools/cet_dev_harness/scenarios/rg_ecu_and_driving.lua'          = @{ MaxLines = 1362; MaxBytes = 84390 }
    'cb2079|tools/cet_dev_harness/scenarios/rg_race_pursuit_cyberware.lua'   = @{ MaxLines = 880;  MaxBytes = 55189 }
    'cb2079|tools/cet_dev_harness/scenarios/story_exempt_probes.lua'         = @{ MaxLines = 606;  MaxBytes = 36112 }
    'cb2079|tools/cet_dev_harness/scenarios/street_and_sidewalls.lua'        = @{ MaxLines = 824;  MaxBytes = 48627 }
    'cb2079|tools/cet_dev_harness/scenarios/universal_wheel_size_probes.lua' = @{ MaxLines = 1593; MaxBytes = 96856 }
    'cb2079|tools/cet_dev_harness/scenarios/visual_showcase_and_decals.lua'  = @{ MaxLines = 1157; MaxBytes = 64891 }
    'cb2079|tools/cet_dev_harness/scenarios/wheel_combo_probes.lua'          = @{ MaxLines = 1652; MaxBytes = 100613 }
    'cb2079|tools/cet_dev_harness/scenarios/ws1_wheel_probes.lua'            = @{ MaxLines = 1174; MaxBytes = 66149 }
}

$PsExtensions = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($e in @('.ps1', '.psm1')) { [void]$PsExtensions.Add($e) }

$Utf8RequiredExtensions = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($e in @('.md', '.reds', '.lua', '.yaml', '.yml', '.toml', '.json')) { [void]$Utf8RequiredExtensions.Add($e) }

$BinaryExtensions = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($e in @(
    '.archive', '.mp3', '.png', '.wem', '.bnk', '.wav', '.ogg', '.flac',
    '.dll', '.exe', '.bk', '.zip', '.7z', '.tar', '.gz',
    '.mesh', '.app', '.ent', '.rig', '.anims', '.xbm', '.mlmask', '.mlsetup',
    '.mi', '.workspot', '.streamingsector', '.journal', '.scene', '.inkwidget',
    '.inkatlas', '.cr2w', '.redscripts', '.modded',
    '.jpg', '.jpeg', '.webp', '.gif', '.bmp', '.ico', '.tif', '.tiff',
    '.pdf', '.pyc', '.pyo', '.so', '.dylib', '.pdb', '.bin', '.dat',
    '.woff', '.woff2', '.ttf', '.otf', '.sav', '.glb'
)) { [void]$BinaryExtensions.Add($e) }

$WinAllowedUsers = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($u in @('Public', 'Default', 'Default User', 'All Users')) { [void]$WinAllowedUsers.Add($u) }

$MacAllowedUsers = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($u in @('Shared')) { [void]$MacAllowedUsers.Add($u) }

$StrictUtf8  = New-Object System.Text.UTF8Encoding($false, $true)
$StrictAscii = [System.Text.Encoding]::GetEncoding(
    'us-ascii',
    (New-Object System.Text.EncoderExceptionFallback),
    (New-Object System.Text.DecoderExceptionFallback)
)

$RegexWinUser   = New-Object System.Text.RegularExpressions.Regex('(?i)(?<![A-Za-z0-9_])[A-Z]:[\\/]+Users[\\/]+([A-Za-z0-9._-]+)', [System.Text.RegularExpressions.RegexOptions]::Compiled)
$RegexMacUser   = New-Object System.Text.RegularExpressions.Regex('(?<![A-Za-z0-9._:-])\/Users\/([A-Za-z0-9._-]+)', [System.Text.RegularExpressions.RegexOptions]::Compiled)
$RegexEmail     = New-Object System.Text.RegularExpressions.Regex('(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b', [System.Text.RegularExpressions.RegexOptions]::Compiled)
$RegexSteamPath = New-Object System.Text.RegularExpressions.Regex('(?i)Steam[\\/]+userdata[\\/]+\d+', [System.Text.RegularExpressions.RegexOptions]::Compiled)
$RegexSteam64   = New-Object System.Text.RegularExpressions.Regex('\b7656119\d{10}\b', [System.Text.RegularExpressions.RegexOptions]::Compiled)
$RegexScenario  = New-Object System.Text.RegularExpressions.Regex('(?i)^tools/cet_dev_harness/scenarios([^/]*\.lua|/.*\.lua)$', [System.Text.RegularExpressions.RegexOptions]::Compiled)

function Format-ProcessArg {
    param([string]$Arg)
    if ($null -eq $Arg -or $Arg.Length -eq 0) {
        return '""'
    }
    if ($Arg -notmatch '[\s"]') {
        return $Arg
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $bsCount = 0
    for ($i = 0; $i -lt $Arg.Length; $i++) {
        $ch = $Arg[$i]
        if ($ch -eq '\') {
            $bsCount++
        } elseif ($ch -eq '"') {
            if ($bsCount -gt 0) {
                [void]$sb.Append('\', ($bsCount * 2))
                $bsCount = 0
            }
            [void]$sb.Append('\"')
        } else {
            if ($bsCount -gt 0) {
                [void]$sb.Append('\', $bsCount)
                $bsCount = 0
            }
            [void]$sb.Append($ch)
        }
    }
    if ($bsCount -gt 0) {
        [void]$sb.Append('\', ($bsCount * 2))
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Invoke-GitBytes {
    param(
        [Parameter(Mandatory = $true)][string]$WorkingDir,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'git'
    $psi.WorkingDirectory = $WorkingDir
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.Arguments = (($Arguments | ForEach-Object { Format-ProcessArg $_ }) -join ' ')

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $ms = New-Object System.IO.MemoryStream
        try {
            $proc.StandardOutput.BaseStream.CopyTo($ms)
            $proc.WaitForExit()
            $errText = $errTask.GetAwaiter().GetResult()
            return [PSCustomObject]@{
                ExitCode = $proc.ExitCode
                Bytes    = $ms.ToArray()
                StdErr   = $errText
            }
        } finally {
            $ms.Dispose()
        }
    } finally {
        $proc.Dispose()
    }
}

function Invoke-GitText {
    param(
        [Parameter(Mandatory = $true)][string]$WorkingDir,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    $res = Invoke-GitBytes -WorkingDir $WorkingDir -Arguments $Arguments
    $outText = [System.Text.Encoding]::UTF8.GetString($res.Bytes)
    return [PSCustomObject]@{
        ExitCode = $res.ExitCode
        StdOut   = $outText
        StdErr   = $res.StdErr
    }
}

function Split-NullSeparatedPaths {
    param([byte[]]$Bytes)
    $list = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) {
        return $list
    }
    $start = 0
    for ($i = 0; $i -lt $Bytes.Length; $i++) {
        if ($Bytes[$i] -eq 0) {
            if ($i -gt $start) {
                $s = [System.Text.Encoding]::UTF8.GetString($Bytes, $start, ($i - $start))
                if (-not [string]::IsNullOrEmpty($s)) {
                    $list.Add($s)
                }
            }
            $start = $i + 1
        }
    }
    if ($start -lt $Bytes.Length) {
        $s = [System.Text.Encoding]::UTF8.GetString($Bytes, $start, ($Bytes.Length - $start))
        if (-not [string]::IsNullOrEmpty($s)) {
            $list.Add($s)
        }
    }
    return $list
}

function Get-BomLabel {
    param([byte[]]$Bytes)
    if ($null -eq $Bytes -or $Bytes.Length -lt 2) {
        return ''
    }
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        return 'UTF-8 BOM (EF BB BF)'
    }
    if ($Bytes.Length -ge 4 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE -and $Bytes[2] -eq 0x00 -and $Bytes[3] -eq 0x00) {
        return 'UTF-32 LE BOM (FF FE 00 00)'
    }
    if ($Bytes.Length -ge 4 -and $Bytes[0] -eq 0x00 -and $Bytes[1] -eq 0x00 -and $Bytes[2] -eq 0xFE -and $Bytes[3] -eq 0xFF) {
        return 'UTF-32 BE BOM (00 00 FE FF)'
    }
    if ($Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        return 'UTF-16 LE BOM (FF FE)'
    }
    if ($Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF) {
        return 'UTF-16 BE BOM (FE FF)'
    }
    return ''
}

function Test-HasNullBytePrefix {
    param([byte[]]$Bytes)
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) {
        return $false
    }
    $limit = [Math]::Min($Bytes.Length, 8192)
    for ($i = 0; $i -lt $limit; $i++) {
        if ($Bytes[$i] -eq 0) {
            return $true
        }
    }
    return $false
}

function Get-LineNumberAt {
    param(
        [string]$Text,
        [int]$Index
    )
    if ($Index -le 0 -or [string]::IsNullOrEmpty($Text)) {
        return 1
    }
    $line = 1
    $pos = 0
    while ($pos -lt $Index) {
        $nl = $Text.IndexOf([char]10, $pos)
        if ($nl -lt 0 -or $nl -ge $Index) {
            break
        }
        $line++
        $pos = $nl + 1
    }
    return $line
}

function Get-LogicalLineCount {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) {
        return 0
    }
    $lfCount = ([regex]::Matches($Text, "`n")).Count
    if ($Text[$Text.Length - 1] -eq [char]10) {
        return $lfCount
    }
    return ($lfCount + 1)
}

$Failures = New-Object System.Collections.Generic.List[object]

function Add-Violation {
    param(
        [string]$Rule,
        [string]$Path,
        [string]$Message
    )
    $Failures.Add([PSCustomObject]@{
        Rule    = $Rule
        Path    = $Path
        Message = $Message
    })
}

# 1. Resolve target Git repository root
$probeDir = if ([string]::IsNullOrWhiteSpace($RepoRoot)) { (Get-Location).Path } else { [System.IO.Path]::GetFullPath($RepoRoot) }
if (-not (Test-Path -LiteralPath $probeDir -PathType Container)) {
    Add-Violation -Rule 'repo' -Path $probeDir -Message "Repository directory does not exist: $probeDir"
    $resolvedRoot = $probeDir
    $repoName = ''
} else {
    $topRes = Invoke-GitText -WorkingDir $probeDir -Arguments @('rev-parse', '--show-toplevel')
    if ($topRes.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($topRes.StdOut)) {
        Add-Violation -Rule 'repo' -Path $probeDir -Message ("Not a valid git repository: " + $topRes.StdErr.Trim())
        $resolvedRoot = $probeDir
        $repoName = ''
    } else {
        $resolvedRoot = [System.IO.Path]::GetFullPath($topRes.StdOut.Trim())
        $repoName = Split-Path -Leaf $resolvedRoot
        $commonRes = Invoke-GitText -WorkingDir $resolvedRoot -Arguments @('rev-parse', '--git-common-dir')
        if ($commonRes.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($commonRes.StdOut)) {
            $commonRaw = $commonRes.StdOut.Trim()
            $commonAbs = if ([System.IO.Path]::IsPathRooted($commonRaw)) {
                [System.IO.Path]::GetFullPath($commonRaw)
            } else {
                [System.IO.Path]::GetFullPath((Join-Path $resolvedRoot $commonRaw))
            }
            if ((Split-Path -Leaf $commonAbs) -ieq '.git') {
                $parentName = Split-Path -Leaf (Split-Path -Parent $commonAbs)
                if (-not [string]::IsNullOrWhiteSpace($parentName)) {
                    $repoName = $parentName
                }
            }
        }
    }
}

$checkedFiles = 0

if ($Failures.Count -eq 0) {
    $isCpDevkit = ($repoName -ieq 'cp-devkit')

    # 2. Git identity check (config + GIT_AUTHOR_* / GIT_COMMITTER_* env overrides)
    $cfgNameRes  = Invoke-GitText -WorkingDir $resolvedRoot -Arguments @('config', '--get', 'user.name')
    $cfgEmailRes = Invoke-GitText -WorkingDir $resolvedRoot -Arguments @('config', '--get', 'user.email')
    $cfgName  = if ($cfgNameRes.ExitCode -eq 0) { $cfgNameRes.StdOut.Trim() } else { '' }
    $cfgEmail = if ($cfgEmailRes.ExitCode -eq 0) { $cfgEmailRes.StdOut.Trim() } else { '' }

    $envAuthorName     = [string]$env:GIT_AUTHOR_NAME
    $envCommitterName  = [string]$env:GIT_COMMITTER_NAME
    $envAuthorEmail    = [string]$env:GIT_AUTHOR_EMAIL
    $envCommitterEmail = [string]$env:GIT_COMMITTER_EMAIL

    $effAuthorName     = if (-not [string]::IsNullOrEmpty($envAuthorName)) { $envAuthorName } else { $cfgName }
    $effCommitterName  = if (-not [string]::IsNullOrEmpty($envCommitterName)) { $envCommitterName } else { $cfgName }
    $effAuthorEmail    = if (-not [string]::IsNullOrEmpty($envAuthorEmail)) { $envAuthorEmail } else { $cfgEmail }
    $effCommitterEmail = if (-not [string]::IsNullOrEmpty($envCommitterEmail)) { $envCommitterEmail } else { $cfgEmail }

    if ($effAuthorName -cne $ExpectedGitName) {
        Add-Violation -Rule 'git-identity' -Path '.git/config' -Message "Effective git author name is '$effAuthorName'; expected '$ExpectedGitName'."
    }
    if ($effCommitterName -cne $ExpectedGitName) {
        Add-Violation -Rule 'git-identity' -Path '.git/config' -Message "Effective git committer name is '$effCommitterName'; expected '$ExpectedGitName'."
    }
    if ($effAuthorEmail -cne $ExpectedGitEmail) {
        Add-Violation -Rule 'git-identity' -Path '.git/config' -Message "Effective git author email is '$effAuthorEmail'; expected '$ExpectedGitEmail'."
    }
    if ($effCommitterEmail -cne $ExpectedGitEmail) {
        Add-Violation -Rule 'git-identity' -Path '.git/config' -Message "Effective git committer email is '$effCommitterEmail'; expected '$ExpectedGitEmail'."
    }
    if (-not [string]::IsNullOrEmpty($cfgName) -and $cfgName -cne $ExpectedGitName -and $effAuthorName -ceq $ExpectedGitName) {
        Add-Violation -Rule 'git-identity' -Path '.git/config' -Message "Configured git user.name is '$cfgName'; expected '$ExpectedGitName'."
    }
    if (-not [string]::IsNullOrEmpty($cfgEmail) -and $cfgEmail -cne $ExpectedGitEmail -and $effAuthorEmail -ceq $ExpectedGitEmail) {
        Add-Violation -Rule 'git-identity' -Path '.git/config' -Message "Configured git user.email is '$cfgEmail'; expected '$ExpectedGitEmail'."
    }

    # 3. Enumerate candidate paths
    $relPaths = New-Object System.Collections.Generic.List[string]
    $seenPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)

    if ($Staged) {
        $listRes = Invoke-GitBytes -WorkingDir $resolvedRoot -Arguments @('diff', '--cached', '--name-only', '-z', '--diff-filter=ACMR')
        if ($listRes.ExitCode -ne 0) {
            Add-Violation -Rule 'git' -Path $resolvedRoot -Message ("git diff --cached failed: " + $listRes.StdErr.Trim())
        } else {
            foreach ($p in (Split-NullSeparatedPaths -Bytes $listRes.Bytes)) {
                $norm = $p.Replace('\', '/')
                if ($seenPaths.Add($norm)) {
                    $relPaths.Add($norm)
                }
            }
        }
    } else {
        $listRes = Invoke-GitBytes -WorkingDir $resolvedRoot -Arguments @('ls-files', '-z', '--cached', '--others', '--exclude-standard')
        if ($listRes.ExitCode -ne 0) {
            Add-Violation -Rule 'git' -Path $resolvedRoot -Message ("git ls-files failed: " + $listRes.StdErr.Trim())
        } else {
            foreach ($p in (Split-NullSeparatedPaths -Bytes $listRes.Bytes)) {
                $norm = $p.Replace('\', '/')
                if ($seenPaths.Add($norm)) {
                    $relPaths.Add($norm)
                }
            }
        }
    }

    # 4. Inspect each file
    foreach ($rel in $relPaths) {
        [byte[]]$bytes = $null
        $diskPath = Join-Path $resolvedRoot ($rel.Replace('/', '\'))

        if ($Staged) {
            $blobRes = Invoke-GitBytes -WorkingDir $resolvedRoot -Arguments @('cat-file', 'blob', (':' + $rel))
            if ($blobRes.ExitCode -ne 0) {
                $stageRes = Invoke-GitText -WorkingDir $resolvedRoot -Arguments @('ls-files', '--stage', '--', $rel)
                if ($stageRes.ExitCode -eq 0 -and $stageRes.StdOut -match '^160000\s') {
                    continue
                }
                Add-Violation -Rule 'git' -Path $rel -Message ("Unable to read staged blob: " + $blobRes.StdErr.Trim())
                continue
            }
            $bytes = $blobRes.Bytes
        } else {
            if (-not [System.IO.File]::Exists($diskPath)) {
                continue
            }
            $bytes = [System.IO.File]::ReadAllBytes($diskPath)
        }

        $checkedFiles++
        $fileName = [System.IO.Path]::GetFileName($rel)
        $ext = [System.IO.Path]::GetExtension($fileName).ToLowerInvariant()

        # 4a. Forbidden paths & oversized PNGs
        if ($rel -match '(?i)(^|/)\.claude(/|$)') {
            Add-Violation -Rule 'forbidden-path' -Path $rel -Message 'Forbidden scratch path (.claude/).'
        }
        if ($rel -match '(?i)(^|/)\.gemini(/|$)') {
            Add-Violation -Rule 'forbidden-path' -Path $rel -Message 'Forbidden scratch path (.gemini/).'
        }
        if ($rel -match '(?i)(^|/)\.cursor(/|$)') {
            Add-Violation -Rule 'forbidden-path' -Path $rel -Message 'Forbidden scratch path (.cursor/).'
        }
        if ($rel -match '(?i)(^|/)\.kimi-code(/|$)') {
            Add-Violation -Rule 'forbidden-path' -Path $rel -Message 'Forbidden runtime path (.kimi-code/).'
        }
        if ($rel -match '(?i)(^|/)\.kimi(/|$)') {
            $allowedDevkitKimi = ($isCpDevkit -and ($rel -match '(?i)^\.kimi/'))
            if (-not $allowedDevkitKimi) {
                Add-Violation -Rule 'forbidden-path' -Path $rel -Message 'Forbidden scratch path (.kimi/ is only allowed at cp-devkit/.kimi/**).'
            }
        }
        if ($fileName -match '(?i)^\.env($|\.)') {
            Add-Violation -Rule 'forbidden-path' -Path $rel -Message 'Forbidden environment/secrets file (.env*).'
        }
        if ($ext -eq '.sav') {
            Add-Violation -Rule 'forbidden-path' -Path $rel -Message 'Forbidden stray save file (.sav).'
        }
        if ($ext -eq '.glb') {
            Add-Violation -Rule 'forbidden-path' -Path $rel -Message 'Forbidden binary mesh export (.glb).'
        }
        if ($fileName -match '(?i)\.blend[^/]*$') {
            Add-Violation -Rule 'forbidden-path' -Path $rel -Message 'Forbidden Blender project/backup file (.blend*).'
        }
        if ($fileName -ieq 'b2_save_slot.txt') {
            Add-Violation -Rule 'forbidden-path' -Path $rel -Message 'Forbidden transient test artifact (b2_save_slot.txt).'
        }
        if ($ext -eq '.png' -and $bytes.Length -gt $MaxPngBytes) {
            Add-Violation -Rule 'oversized-png' -Path $rel -Message ("PNG exceeds 2 MiB limit: {0} bytes (max {1})." -f $bytes.Length, $MaxPngBytes)
        }

        # 4b. Encoding & parse hygiene
        $isPsFile = $PsExtensions.Contains($ext)
        $isUtf8Required = $Utf8RequiredExtensions.Contains($ext)
        $isKnownBinary = $BinaryExtensions.Contains($ext) -or ($fileName -match '(?i)\.blend[^/]*$')
        $decodedText = $null
        $decodeFailed = $false

        if ($isPsFile) {
            $bom = Get-BomLabel -Bytes $bytes
            $bomLen = 0
            if (-not [string]::IsNullOrEmpty($bom)) {
                Add-Violation -Rule 'encoding' -Path $rel -Message "PowerShell file contains forbidden $bom."
                if ($bom.StartsWith('UTF-8')) { $bomLen = 3 }
                elseif ($bom.StartsWith('UTF-32')) { $bomLen = 4 }
                else { $bomLen = 2 }
            }
            $nonAsciiReported = $false
            try {
                if ($bomLen -gt 0 -and $bytes.Length -ge $bomLen) {
                    $decodedText = $StrictAscii.GetString($bytes, $bomLen, ($bytes.Length - $bomLen))
                } else {
                    $decodedText = $StrictAscii.GetString($bytes)
                }
            } catch [System.Text.DecoderFallbackException] {
                $ex = $_.Exception
                $badIdx = $ex.Index + $bomLen
                $badHex = if ($null -ne $ex.BytesUnknown -and $ex.BytesUnknown.Length -gt 0) { ('0x{0:X2}' -f $ex.BytesUnknown[0]) } else { '>0x7F' }
                Add-Violation -Rule 'encoding' -Path $rel -Message "PowerShell file contains non-ASCII byte $badHex at byte offset $badIdx."
                $nonAsciiReported = $true
                $decodedText = [System.Text.Encoding]::UTF8.GetString($bytes)
            }
            $tokens = $null
            $parseErrors = $null
            if ($Staged -or $nonAsciiReported -or -not [string]::IsNullOrEmpty($bom)) {
                $null = [System.Management.Automation.Language.Parser]::ParseInput($decodedText, $rel, [ref]$tokens, [ref]$parseErrors)
            } else {
                $null = [System.Management.Automation.Language.Parser]::ParseFile($diskPath, [ref]$tokens, [ref]$parseErrors)
            }
            if ($null -ne $parseErrors -and $parseErrors.Count -gt 0) {
                $firstErr = $parseErrors[0]
                $errLine = if ($null -ne $firstErr.Extent -and $null -ne $firstErr.Extent.StartScriptPosition) { $firstErr.Extent.StartScriptPosition.LineNumber } else { 0 }
                Add-Violation -Rule 'ps-parse' -Path $rel -Message ("PS 5.1 parse error (line {0}): {1}" -f $errLine, $firstErr.Message)
            }
        } elseif ($isUtf8Required) {
            $bom = Get-BomLabel -Bytes $bytes
            if (-not [string]::IsNullOrEmpty($bom)) {
                Add-Violation -Rule 'encoding' -Path $rel -Message "File contains forbidden $bom."
            }
            try {
                $decodedText = $StrictUtf8.GetString($bytes)
            } catch [System.Text.DecoderFallbackException] {
                $ex = $_.Exception
                Add-Violation -Rule 'encoding' -Path $rel -Message ("Invalid UTF-8 byte sequence at byte offset {0}." -f $ex.Index)
                $decodeFailed = $true
            }
        } elseif (-not $isKnownBinary) {
            if (-not (Test-HasNullBytePrefix -Bytes $bytes)) {
                try {
                    $decodedText = $StrictUtf8.GetString($bytes)
                } catch [System.Text.DecoderFallbackException] {
                    $decodedText = [System.Text.Encoding]::UTF8.GetString($bytes)
                }
            }
        }

        # 4c. Privacy leak scan (text files only)
        if ($null -ne $decodedText -and -not $decodeFailed) {
            foreach ($m in $RegexWinUser.Matches($decodedText)) {
                $seg = $m.Groups[1].Value
                if (-not $WinAllowedUsers.Contains($seg)) {
                    $ln = Get-LineNumberAt -Text $decodedText -Index $m.Index
                    Add-Violation -Rule 'privacy' -Path $rel -Message ("Line {0}: hardcoded Windows user path segment detected." -f $ln)
                    break
                }
            }
            foreach ($m in $RegexMacUser.Matches($decodedText)) {
                $seg = $m.Groups[1].Value
                if (-not $MacAllowedUsers.Contains($seg)) {
                    $ln = Get-LineNumberAt -Text $decodedText -Index $m.Index
                    Add-Violation -Rule 'privacy' -Path $rel -Message ("Line {0}: hardcoded macOS user path segment detected." -f $ln)
                    break
                }
            }
            foreach ($m in $RegexEmail.Matches($decodedText)) {
                if ($m.Value -ine $ExpectedGitEmail) {
                    $ln = Get-LineNumberAt -Text $decodedText -Index $m.Index
                    Add-Violation -Rule 'privacy' -Path $rel -Message ("Line {0}: personal/unexpected email detected ('{1}')." -f $ln, $m.Value)
                    break
                }
            }
            $mSteamPath = $RegexSteamPath.Match($decodedText)
            if ($mSteamPath.Success) {
                $ln = Get-LineNumberAt -Text $decodedText -Index $mSteamPath.Index
                Add-Violation -Rule 'privacy' -Path $rel -Message ("Line {0}: Steam userdata numeric ID detected." -f $ln)
            }
            $mSteam64 = $RegexSteam64.Match($decodedText)
            if ($mSteam64.Success) {
                $ln = Get-LineNumberAt -Text $decodedText -Index $mSteam64.Index
                Add-Violation -Rule 'privacy' -Path $rel -Message ("Line {0}: Steam64 ID detected." -f $ln)
            }
        }

        # 4d. Size cap & non-growing legacy ratchet (.md and tools/cet_dev_harness/scenarios*.lua)
        $isSizeCapped = ($ext -eq '.md') -or ($RegexScenario.IsMatch($rel))
        if ($isSizeCapped -and $null -ne $decodedText -and -not $decodeFailed) {
            $lineCount = Get-LogicalLineCount -Text $decodedText
            $byteCount = $bytes.Length
            $ratchetKey = ($repoName.ToLowerInvariant() + '|' + $rel.ToLowerInvariant())
            if ($LegacyRatchets.ContainsKey($ratchetKey)) {
                $cap = $LegacyRatchets[$ratchetKey]
                if ($lineCount -gt $cap.MaxLines) {
                    Add-Violation -Rule 'size-ratchet' -Path $rel -Message ("Legacy ratchet exceeded: {0} lines > ceiling {1} lines (must not grow)." -f $lineCount, $cap.MaxLines)
                }
                if ($byteCount -gt $cap.MaxBytes) {
                    Add-Violation -Rule 'size-ratchet' -Path $rel -Message ("Legacy ratchet exceeded: {0} bytes > ceiling {1} bytes (must not grow)." -f $byteCount, $cap.MaxBytes)
                }
            } else {
                if ($lineCount -gt $DefaultMaxLines) {
                    Add-Violation -Rule 'size-cap' -Path $rel -Message ("File exceeds {0}-line cap: {1} lines." -f $DefaultMaxLines, $lineCount)
                }
                if ($byteCount -ge $DefaultMaxBytes) {
                    Add-Violation -Rule 'size-cap' -Path $rel -Message ("File reaches/exceeds {0}-byte cap: {1} bytes (must be < {0})." -f $DefaultMaxBytes, $byteCount)
                }
            }
        }
    }
}

$passed = ($Failures.Count -eq 0)
$modeLabel = if ($Staged) { 'staged' } else { 'full' }

if ($Json) {
    [object[]]$violationsArray = $Failures.ToArray()
    $report = [PSCustomObject]@{
        Passed       = $passed
        Mode         = $modeLabel
        RepoRoot     = $resolvedRoot
        RepoName     = $repoName
        CheckedFiles = $checkedFiles
        Violations   = $violationsArray
    }
    $report | ConvertTo-Json -Depth 5
} elseif (-not $Quiet -or -not $passed) {
    if ($passed) {
        Write-Host ("[PASS] Repo hygiene ({0}) clean for {1} ({2} files checked)." -f $modeLabel, $repoName, $checkedFiles)
    } else {
        Write-Host ("[FAIL] Repo hygiene ({0}) found {1} violation(s) in {2} ({3} files checked):" -f $modeLabel, $Failures.Count, $repoName, $checkedFiles)
        foreach ($v in $Failures) {
            Write-Host ("  - [{0}] {1}: {2}" -f $v.Rule, $v.Path, $v.Message)
        }
    }
}

if ($passed) {
    exit 0
}
exit 1
