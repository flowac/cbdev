<#
.SYNOPSIS
    Builds mods/IntroSkip/archive/pc/mod/CpDevkit_IntroSkip.archive for Cyberpunk 2077 (Patch 2.51).

.DESCRIPTION
    Extracts vanilla base\movies\tutorials\720x405\dummy_720x405.bk2 from
    <GameDir>\archive\pc\content\basegame_5_video.archive and
    base\gameplay\gui\fullscreen\splash_screen_loading\splash_screen_loading_animations.inkanim
    from <GameDir>\archive\pc\content\basegame_1_engine.archive via WolvenKit.CLI.exe,
    validates its KB2j header, deterministically slices a 364-byte 1-frame silent KB2j payload,
    stages all 29 strictly one-shot boot intro depot paths (explicitly preserving menu alpha/solid
    videos, splash_logo.bk2, standard_loading_screen.bk2, and loading_screen_03..13*.bk2 so
    looping loading screens never flicker), collapses the cold-boot splash/Stan intro animation
    timelines in splash_screen_loading_animations.inkanim (~81s -> 0.05s, stripping bumper/intro
    audio events and Stan subtitle opacity), packs CpDevkit_IntroSkip.archive, verifies all 30
    paths via archiveinfo -l, and round-trip unbundles + validates SHA-256 and CR2W JSON parity.
#>

[CmdletBinding()]
param(
    [string]$GameDir = '',
    [string]$WkitCli = '',
    [string]$OutputArchive = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$DevkitRoot = Split-Path -Parent $PSScriptRoot

if ([string]::IsNullOrWhiteSpace($GameDir)) {
    $candidates = @(
        'C:\Program Files (x86)\Steam\steamapps\common\Cyberpunk 2077',
        'C:\Program Files\GOG Galaxy\Games\Cyberpunk 2077',
        'C:\GOG Games\Cyberpunk 2077'
    )
    foreach ($c in $candidates) {
        if ([System.IO.File]::Exists((Join-Path $c 'archive\pc\content\basegame_5_video.archive'))) {
            $GameDir = $c
            break
        }
    }
}
if ([string]::IsNullOrWhiteSpace($GameDir)) {
    throw 'GameDir not specified and could not be auto-detected. Pass -GameDir "<GameDir>".'
}
$GameDir = [System.IO.Path]::GetFullPath($GameDir).TrimEnd('\', '/')

$BaseVideoArchive = Join-Path $GameDir 'archive\pc\content\basegame_5_video.archive'
if (-not [System.IO.File]::Exists($BaseVideoArchive)) {
    throw "Missing vanilla archive: $BaseVideoArchive"
}
$BaseEngineArchive = Join-Path $GameDir 'archive\pc\content\basegame_1_engine.archive'
if (-not [System.IO.File]::Exists($BaseEngineArchive)) {
    throw "Missing vanilla archive: $BaseEngineArchive"
}

if ([string]::IsNullOrWhiteSpace($env:DOTNET_ROOT)) {
    $dotnetCand = Join-Path $env:LOCALAPPDATA 'Microsoft\dotnet'
    if ([System.IO.Directory]::Exists($dotnetCand)) {
        $env:DOTNET_ROOT = $dotnetCand
    }
}

if ([string]::IsNullOrWhiteSpace($WkitCli)) {
    $parentRoot = Split-Path -Parent $DevkitRoot
    $wkitCandidates = @(
        (Join-Path $DevkitRoot 'tools\WolvenKit.Console\WolvenKit.CLI.exe'),
        (Join-Path $parentRoot 'cb2076\tools\WolvenKit.Console\WolvenKit.CLI.exe'),
        (Join-Path $parentRoot 'cb2078\tools\WolvenKit.Console\WolvenKit.CLI.exe'),
        (Join-Path $parentRoot 'cb2079\tools\WolvenKit.Console\WolvenKit.CLI.exe')
    )
    foreach ($wc in $wkitCandidates) {
        if ([System.IO.File]::Exists($wc)) {
            $WkitCli = $wc
            break
        }
    }
}
if ([string]::IsNullOrWhiteSpace($WkitCli) -or -not [System.IO.File]::Exists($WkitCli)) {
    throw 'WolvenKit.CLI.exe not found. Pass -WkitCli "<path-to-WolvenKit.CLI.exe>".'
}
$WkitCli = [System.IO.Path]::GetFullPath($WkitCli)

if ([string]::IsNullOrWhiteSpace($OutputArchive)) {
    $OutputArchive = Join-Path $DevkitRoot 'mods\IntroSkip\archive\pc\mod\CpDevkit_IntroSkip.archive'
}
$OutputArchive = [System.IO.Path]::GetFullPath($OutputArchive)
$OutputDir = Split-Path -Parent $OutputArchive
$ArchiveBaseName = [System.IO.Path]::GetFileNameWithoutExtension($OutputArchive)

function Get-BytesSha256Hex {
    param([byte[]]$Data)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($Data)
        return ([System.BitConverter]::ToString($hash)).Replace('-', '').ToUpperInvariant()
    } finally {
        $sha.Dispose()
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

function Write-UInt32LE {
    param(
        [byte[]]$Buffer,
        [int]$Offset,
        [uint32]$Value
    )
    $bytes = [System.BitConverter]::GetBytes($Value)
    [Array]::Copy($bytes, 0, $Buffer, $Offset, 4)
}

function Invoke-WkitCli {
    param([string[]]$Arguments)
    $outLines = & $WkitCli @Arguments 2>&1
    $rc = $LASTEXITCODE
    if ($rc -ne 0) {
        $text = ($outLines | ForEach-Object { [string]$_ }) -join "`n"
        throw "WolvenKit.CLI.exe ($($Arguments -join ' ')) failed with exit code ${rc}:`n$text"
    }
    return @($outLines | ForEach-Object { [string]$_ })
}

function Build-OneFrameKb2jPayload {
    param([byte[]]$SourceBytes)
    if ($null -eq $SourceBytes -or $SourceBytes.Length -lt 64) {
        throw "Invalid dummy_720x405.bk2 length: $(if ($null -eq $SourceBytes) { 0 } else { $SourceBytes.Length })"
    }
    $magic = [System.Text.Encoding]::ASCII.GetString($SourceBytes, 0, 4)
    if ($magic -ne 'KB2j') {
        throw "Unexpected Bink2 magic '$magic' (expected 'KB2j')."
    }
    $origNumFrames = [System.BitConverter]::ToUInt32($SourceBytes, 0x08)
    $flags         = [System.BitConverter]::ToUInt32($SourceBytes, 0x24)
    $numTracks     = [System.BitConverter]::ToUInt32($SourceBytes, 0x28)
    $ext44         = [System.BitConverter]::ToUInt32($SourceBytes, 0x2C)

    if ($numTracks -ne ([uint32]0)) {
        throw ("Unexpected numTracks={0} (expected 0)." -f $numTracks)
    }
    if ($flags -ne ([uint32]0x00000012)) {
        throw ("Unexpected flags=0x{0:X8} (expected 0x00000012)." -f $flags)
    }
    if ($ext44 -ne ([uint32]0x02070A00)) {
        throw ("Unexpected ext44=0x{0:X8} (expected 0x02070A00)." -f $ext44)
    }
    if ($origNumFrames -lt ([uint32]1)) {
        throw "Unexpected origNumFrames=$origNumFrames (expected >= 1)."
    }

    $entry0 = [System.BitConverter]::ToUInt32($SourceBytes, 0x30)
    $entry1 = [System.BitConverter]::ToUInt32($SourceBytes, 0x34)
    if (($entry0 -band ([uint32]1)) -ne ([uint32]1)) {
        throw ("Frame 0 is not a keyframe (entry0=0x{0:X8})." -f $entry0)
    }
    $evenMask    = [uint32]4294967294
    $frame0Start = [int]($entry0 -band $evenMask)
    $frame1Start = [int]($entry1 -band $evenMask)
    $frame0Len   = $frame1Start - $frame0Start
    if ($frame0Len -ne 308) {
        throw "Unexpected frame 0 length $frame0Len (expected 308)."
    }
    if (($frame0Start + $frame0Len) -gt $SourceBytes.Length) {
        throw "Frame 0 slice [$frame0Start..$($frame0Start + $frame0Len)] exceeds source file length $($SourceBytes.Length)."
    }

    # Output layout: 48 B header + 8 B frame table ([57, 364]) + 308 B frame 0 = 364 B.
    $payload = New-Object byte[] 364
    [Array]::Copy($SourceBytes, 0, $payload, 0, 48)
    Write-UInt32LE -Buffer $payload -Offset 0x04 -Value ([uint32]356)
    Write-UInt32LE -Buffer $payload -Offset 0x08 -Value ([uint32]1)
    Write-UInt32LE -Buffer $payload -Offset 0x0C -Value ([uint32]308)
    Write-UInt32LE -Buffer $payload -Offset 0x10 -Value ([uint32]1)
    Write-UInt32LE -Buffer $payload -Offset 0x30 -Value ([uint32]57)
    Write-UInt32LE -Buffer $payload -Offset 0x34 -Value ([uint32]364)
    [Array]::Copy($SourceBytes, $frame0Start, $payload, 56, 308)
    return ,$payload
}

# Exact 29 strictly one-shot boot intro depot paths (explicitly excluding menu alpha/solid videos,
# standard_loading_screen.bk2, looping splash_logo.bk2, and save-load loading_screen_03..13*.bk2)
$OverridePaths = @(
    # Company bumpers (4)
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_namco.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_rtx.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_stadia.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_wb.bk2',
    # Main intro (1)
    'base\movies\fullscreen\common\cyberpunk2077_game_intro.bk2',
    # Epilepsy / warning locales (19)
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_ar.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_cz.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_de.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_en.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_es.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_fr.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_hu.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_it.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_jp.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_kr.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_mx.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_pl.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_pr.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_ru.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_th.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_tr.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_tw.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_ua.bk2',
    'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_zh_cn.bk2',
    # Post-splash broadcast (1)
    'base\movies\fullscreen\common\intro_after_splash_screens.bk2',
    # Logo splashscreens (4)
    'base\movies\fullscreen\logo_splashscreen\cp_logo_intro_en.bk2',
    'base\movies\fullscreen\logo_splashscreen\cp_logo_intro_kr.bk2',
    'base\movies\fullscreen\logo_splashscreen\cp_logo_intro_zhs.bk2',
    'base\movies\fullscreen\logo_splashscreen\cp_logo_intro_zht.bk2'
)

if ($OverridePaths.Count -ne 29) {
    throw "Internal error: expected 29 override paths, got $($OverridePaths.Count)."
}

$SplashAnimRelPath = 'base\gameplay\gui\fullscreen\splash_screen_loading\splash_screen_loading_animations.inkanim'

$TempRoot = Join-Path $env:TEMP ("cpdevkit_introskip_{0}_{1}" -f $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8)))
$ExtractDir = Join-Path $TempRoot 'extract'
$SplashExtractDir = Join-Path $TempRoot 'extract_splash'
$SplashJsonDir = Join-Path $TempRoot 'splash_json'
$SplashBuildDir = Join-Path $TempRoot 'splash_build'
$StageArchiveDir = Join-Path (Join-Path $TempRoot 'stage') $ArchiveBaseName
$PackOutDir = Join-Path $TempRoot 'pack_out'
$VerifyDir = Join-Path $TempRoot 'verify_unbundle'
$VerifyJsonDir = Join-Path $TempRoot 'verify_json'

try {
    [System.IO.Directory]::CreateDirectory($ExtractDir) | Out-Null
    [System.IO.Directory]::CreateDirectory($SplashExtractDir) | Out-Null
    [System.IO.Directory]::CreateDirectory($SplashJsonDir) | Out-Null
    [System.IO.Directory]::CreateDirectory($SplashBuildDir) | Out-Null
    [System.IO.Directory]::CreateDirectory($StageArchiveDir) | Out-Null
    [System.IO.Directory]::CreateDirectory($PackOutDir) | Out-Null
    [System.IO.Directory]::CreateDirectory($VerifyDir) | Out-Null
    [System.IO.Directory]::CreateDirectory($VerifyJsonDir) | Out-Null

    Write-Host "[1/5] Extracting vanilla dummy_720x405.bk2 and splash_screen_loading_animations.inkanim..."
    $null = Invoke-WkitCli -Arguments @('unbundle', $BaseVideoArchive, '-o', $ExtractDir, '-w', '*dummy_720x405.bk2', '-v', 'Quiet')
    $null = Invoke-WkitCli -Arguments @('unbundle', $BaseEngineArchive, '-o', $SplashExtractDir, '-w', '*splash_screen_loading_animations.inkanim', '-v', 'Quiet')

    $dummyPath = Join-Path $ExtractDir 'base\movies\tutorials\720x405\dummy_720x405.bk2'
    if (-not [System.IO.File]::Exists($dummyPath)) {
        $found = @(Get-ChildItem -LiteralPath $ExtractDir -Recurse -Filter 'dummy_720x405.bk2' -File -ErrorAction SilentlyContinue)
        if ($found.Count -eq 0) {
            throw "Failed to extract dummy_720x405.bk2 from $BaseVideoArchive."
        }
        $dummyPath = $found[0].FullName
    }

    $vanillaSplashAnim = Join-Path $SplashExtractDir $SplashAnimRelPath
    if (-not [System.IO.File]::Exists($vanillaSplashAnim)) {
        $foundAnim = @(Get-ChildItem -LiteralPath $SplashExtractDir -Recurse -Filter 'splash_screen_loading_animations.inkanim' -File -ErrorAction SilentlyContinue)
        if ($foundAnim.Count -eq 0) {
            throw "Failed to extract splash_screen_loading_animations.inkanim from $BaseEngineArchive."
        }
        $vanillaSplashAnim = $foundAnim[0].FullName
    }

    Write-Host "[2/5] Slicing deterministic 364-byte 1-frame KB2j payload and patching splash_screen_loading_animations.inkanim..."
    $sourceBytes = [System.IO.File]::ReadAllBytes($dummyPath)
    $payloadBytes = Build-OneFrameKb2jPayload -SourceBytes $sourceBytes
    $payloadSha256 = Get-BytesSha256Hex -Data $payloadBytes
    Write-Host ("      Payload: {0} bytes, SHA-256={1}" -f $payloadBytes.Length, $payloadSha256)

    $null = Invoke-WkitCli -Arguments @('cr2w', '-s', $vanillaSplashAnim, '-o', $SplashJsonDir, '-v', 'Quiet')
    $splashJsonPath = Join-Path $SplashJsonDir 'splash_screen_loading_animations.inkanim.json'
    if (-not [System.IO.File]::Exists($splashJsonPath)) {
        throw "WolvenKit.CLI cr2w -s did not produce $splashJsonPath."
    }
    $splashObj = Get-Content -LiteralPath $splashJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $patchedSeqCount = 0
    foreach ($seq in @($splashObj.Data.RootChunk.sequences)) {
        $seqName = [string]$seq.Data.name.'$value'
        $patchedSeqCount++
        foreach ($def in @($seq.Data.definitions)) {
            # Strip cold-boot bumper/intro audio trigger events
            $def.Data.events = @()
            foreach ($interp in @($def.Data.interpolators)) {
                $iType = [string]$interp.Data.'$type'
                $interp.Data.startDelay = 0.0
                if ($iType -eq 'inkanimVideoInterpolator') {
                    $interp.Data.duration = 0.05
                    $interp.Data.synchronizeToAudio = 0
                    if ($null -ne $interp.Data.audioEvent) {
                        $interp.Data.audioEvent.'$value' = 'None'
                    }
                } elseif ($seqName -eq 'game_intro') {
                    # Collapse Stan subtitle opacity and duration to zero/0.01s
                    $interp.Data.duration = 0.01
                    if ($iType -eq 'inkanimTransparencyInterpolator') {
                        $interp.Data.startValue = 0.0
                        $interp.Data.endValue = 0.0
                    }
                } else {
                    $interp.Data.duration = 0.05
                }
            }
        }
    }
    if ($patchedSeqCount -lt 4) {
        throw "Unexpected sequence count ($patchedSeqCount) in splash_screen_loading_animations.inkanim."
    }
    $patchedJsonPath = Join-Path $SplashJsonDir 'splash_screen_loading_animations.inkanim.json'
    $patchedJsonText = $splashObj | ConvertTo-Json -Depth 32
    [System.IO.File]::WriteAllText($patchedJsonPath, $patchedJsonText, (New-Object System.Text.UTF8Encoding($false)))
    $null = Invoke-WkitCli -Arguments @('cr2w', '-d', $patchedJsonPath, '-o', $SplashBuildDir, '-v', 'Quiet')
    $builtSplashAnim = Join-Path $SplashBuildDir 'splash_screen_loading_animations.inkanim'
    if (-not [System.IO.File]::Exists($builtSplashAnim)) {
        throw "WolvenKit.CLI cr2w -d did not produce $builtSplashAnim."
    }
    $splashAnimSha256 = Get-FileSha256Hex -Path $builtSplashAnim
    Write-Host ("      SplashAnim: {0} sequences collapsed, {1} bytes, SHA-256={2}" -f $patchedSeqCount, (New-Object System.IO.FileInfo($builtSplashAnim)).Length, $splashAnimSha256)

    Write-Host "[3/5] Staging 29 one-shot boot video overrides + patched splash_screen_loading_animations.inkanim..."
    foreach ($relPath in $OverridePaths) {
        $dstPath = Join-Path $StageArchiveDir $relPath
        $dstParent = Split-Path -Parent $dstPath
        if (-not [System.IO.Directory]::Exists($dstParent)) {
            [System.IO.Directory]::CreateDirectory($dstParent) | Out-Null
        }
        [System.IO.File]::WriteAllBytes($dstPath, $payloadBytes)
    }
    $dstSplashAnim = Join-Path $StageArchiveDir $SplashAnimRelPath
    $dstSplashParent = Split-Path -Parent $dstSplashAnim
    if (-not [System.IO.Directory]::Exists($dstSplashParent)) {
        [System.IO.Directory]::CreateDirectory($dstSplashParent) | Out-Null
    }
    [System.IO.File]::Copy($builtSplashAnim, $dstSplashAnim, $true)

    Write-Host "[4/5] Packing $ArchiveBaseName.archive via WolvenKit.CLI..."
    $null = Invoke-WkitCli -Arguments @('pack', $StageArchiveDir, '-o', $PackOutDir, '-v', 'Quiet')

    $builtArchive = Join-Path $PackOutDir ($ArchiveBaseName + '.archive')
    if (-not [System.IO.File]::Exists($builtArchive)) {
        throw "WolvenKit.CLI pack did not produce expected archive: $builtArchive"
    }

    Write-Host "[5/5] Verifying archive listing (30 exact paths) and round-trip SHA-256 + CR2W JSON parity..."
    $infoLines = Invoke-WkitCli -Arguments @('archiveinfo', $builtArchive, '-l', '-v', 'Normal')
    $listedSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($line in $infoLines) {
        $trimmed = $line.Trim()
        if ($trimmed -match '(base[\\/][^\s]+\.(?:bk2|inkanim))') {
            $normPath = $Matches[1].Replace('/', '\')
            $null = $listedSet.Add($normPath)
        }
    }

    $expectedAll = @($OverridePaths) + @($SplashAnimRelPath)
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($expected in $expectedAll) {
        if (-not $listedSet.Contains($expected)) {
            $missing.Add($expected) | Out-Null
        }
    }
    if ($missing.Count -gt 0) {
        throw ("Archive missing {0} expected path(s): {1}" -f $missing.Count, ($missing -join ', '))
    }
    if ($listedSet.Count -ne 30) {
        throw "Archive contains $($listedSet.Count) paths (expected exactly 30)."
    }

    # Round-trip unbundle all entries and assert bit-for-bit SHA-256 parity on sampled .bk2 entries + CR2W JSON check on .inkanim
    $null = Invoke-WkitCli -Arguments @('unbundle', $builtArchive, '-o', $VerifyDir, '-v', 'Quiet')
    $samplePaths = @(
        'base\movies\fullscreen\common\cyberpunk2077_game_intro_wb.bk2',
        'base\movies\fullscreen\common\cyberpunk2077_game_intro.bk2',
        'base\movies\fullscreen\common\cyberpunk2077_game_intro_message_en.bk2',
        'base\movies\fullscreen\common\intro_after_splash_screens.bk2',
        'base\movies\fullscreen\logo_splashscreen\cp_logo_intro_en.bk2',
        'base\movies\fullscreen\logo_splashscreen\cp_logo_intro_zht.bk2'
    )
    foreach ($sp in $samplePaths) {
        $unbundledFile = Join-Path $VerifyDir $sp
        if (-not [System.IO.File]::Exists($unbundledFile)) {
            throw "Round-trip unbundle missing sampled entry: $sp"
        }
        $fi = New-Object System.IO.FileInfo($unbundledFile)
        if ($fi.Length -ne 364) {
            throw "Round-trip length mismatch for ${sp}: expected 364, got $($fi.Length)."
        }
        $unbSha = Get-FileSha256Hex -Path $unbundledFile
        if (-not $unbSha.Equals($payloadSha256, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Round-trip SHA-256 mismatch for ${sp}: expected $payloadSha256, got $unbSha."
        }
    }

    $unbundledSplashAnim = Join-Path $VerifyDir $SplashAnimRelPath
    if (-not [System.IO.File]::Exists($unbundledSplashAnim)) {
        throw "Round-trip unbundle missing $SplashAnimRelPath"
    }
    $unbSplashSha = Get-FileSha256Hex -Path $unbundledSplashAnim
    if (-not $unbSplashSha.Equals($splashAnimSha256, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Round-trip SHA-256 mismatch for $SplashAnimRelPath"
    }
    $null = Invoke-WkitCli -Arguments @('cr2w', '-s', $unbundledSplashAnim, '-o', $VerifyJsonDir, '-v', 'Quiet')
    $verifySplashJson = Join-Path $VerifyJsonDir 'splash_screen_loading_animations.inkanim.json'
    $verifyObj = Get-Content -LiteralPath $verifySplashJson -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($seq in @($verifyObj.Data.RootChunk.sequences)) {
        foreach ($def in @($seq.Data.definitions)) {
            if (@($def.Data.events).Count -ne 0) {
                throw "Round-trip check failed: sequence $($seq.Data.name.'$value') still has events."
            }
            foreach ($interp in @($def.Data.interpolators)) {
                $endT = [double]$interp.Data.startDelay + [double]$interp.Data.duration
                if ($endT -gt 0.11) {
                    throw ("Round-trip check failed: sequence {0} has interpolator ending at {1:F3}s (> 0.11s)." -f $seq.Data.name.'$value', $endT)
                }
                if ([string]$interp.Data.'$type' -eq 'inkanimVideoInterpolator' -and [string]$interp.Data.audioEvent.'$value' -ne 'None') {
                    throw "Round-trip check failed: video interpolator still has audioEvent=$($interp.Data.audioEvent.'$value')."
                }
            }
        }
    }

    if (-not [System.IO.Directory]::Exists($OutputDir)) {
        [System.IO.Directory]::CreateDirectory($OutputDir) | Out-Null
    }
    $tmpOut = "{0}.tmp.{1}.{2}" -f $OutputArchive, $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
    [System.IO.File]::Copy($builtArchive, $tmpOut, $true)
    try {
        if ([System.IO.File]::Exists($OutputArchive)) {
            [System.IO.File]::Replace($tmpOut, $OutputArchive, [NullString]::Value)
        } else {
            [System.IO.File]::Move($tmpOut, $OutputArchive)
        }
    } finally {
        if ([System.IO.File]::Exists($tmpOut)) {
            try { [System.IO.File]::Delete($tmpOut) } catch {}
        }
    }

    $archiveSha256 = Get-FileSha256Hex -Path $OutputArchive
    $archiveLen = (New-Object System.IO.FileInfo($OutputArchive)).Length
    Write-Output ("BUILD_OK archive={0} bytes={1} paths=30 payload_sha256={2} splash_anim_sha256={3} archive_sha256={4}" -f $OutputArchive, $archiveLen, $payloadSha256, $splashAnimSha256, $archiveSha256)
    exit 0
} finally {
    if ([System.IO.Directory]::Exists($TempRoot)) {
        try { Remove-Item -LiteralPath $TempRoot -Recurse -Force -ErrorAction SilentlyContinue } catch {}
    }
}
