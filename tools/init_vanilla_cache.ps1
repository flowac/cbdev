<#
.SYNOPSIS
    Populates and verifies the immutable Patch 2.51 vanilla REDscript cache
    (%LOCALAPPDATA%\cp_broker\vanilla_251_cache).

.DESCRIPTION
    Copies scc_lib.dll and the unmodified vanilla script bundle (preferring
    r6\cache\final.redscripts.bk, else r6\cache\final.redscripts ONLY when its
    SHA-256 matches -ExpectedFinalRedscriptsSha256; never copies .modded or .ts).
    Stores the cached script bundle as final.redscripts.bk (read-only) and records
    SHA-256 digests and source_name in version.json.
#>

[CmdletBinding()]
param(
    [string]$GameDir = '',
    [string]$CacheDir = '',
    [switch]$VerifyOnly,
    [string]$ExpectedGameExeSha256 = 'D9E567071CF23B4D7BA2CC6C2E9C2333DA43292ABA3A5A5405C4752B90D299B2',
    [string]$ExpectedSccLibSha256 = 'A24AF8B70F602E4E48F5DBDB66109FAC42CA11D67D762B2ADD309074B67FA924',
    [string]$ExpectedFinalRedscriptsSha256 = '33B46AAF9C053C78314AA4A65780FAD6C3DF12E0272BF5856E648855CF5C5F25',
    [switch]$AllowCustomHashes
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($CacheDir)) {
    $CacheDir = Join-Path (Join-Path $env:LOCALAPPDATA 'cp_broker') 'vanilla_251_cache'
}
$CacheFull = [System.IO.Path]::GetFullPath($CacheDir).TrimEnd('\', '/')
$VersionJsonPath = Join-Path $CacheFull 'version.json'
$CachedSccPath   = Join-Path $CacheFull 'scc_lib.dll'
$CachedBundlePath = Join-Path $CacheFull 'final.redscripts.bk'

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

function Get-JsonProp {
    param([object]$Obj, [string]$Name, [object]$Default = $null)
    if ($null -eq $Obj) { return $Default }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    return $p.Value
}

function Clear-ReadOnlyIfExists {
    param([string]$Path)
    if ([System.IO.File]::Exists($Path)) {
        $fi = New-Object System.IO.FileInfo($Path)
        if ($fi.IsReadOnly) {
            $fi.IsReadOnly = $false
        }
    }
}

function Set-ReadOnlyFile {
    param([string]$Path)
    $fi = New-Object System.IO.FileInfo($Path)
    $fi.IsReadOnly = $true
}

function Write-AtomicCopyReadOnly {
    param(
        [string]$SrcPath,
        [string]$DstPath
    )
    $parent = [System.IO.Path]::GetDirectoryName($DstPath)
    if (-not [System.IO.Directory]::Exists($parent)) {
        [System.IO.Directory]::CreateDirectory($parent) | Out-Null
    }
    Clear-ReadOnlyIfExists $DstPath
    $tmp = "{0}.tmp.{1}.{2}" -f $DstPath, $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
    [System.IO.File]::Copy($SrcPath, $tmp, $true)
    try {
        $maxAttempts = 5
        for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
            try {
                if ([System.IO.File]::Exists($DstPath)) {
                    [System.IO.File]::Replace($tmp, $DstPath, [NullString]::Value)
                } else {
                    [System.IO.File]::Move($tmp, $DstPath)
                }
                break
            } catch [System.IO.IOException] {
                if ($attempt -eq $maxAttempts) { throw }
                Start-Sleep -Milliseconds (50 * $attempt)
            }
        }
        Set-ReadOnlyFile $DstPath
    } finally {
        if ([System.IO.File]::Exists($tmp)) {
            try { [System.IO.File]::Delete($tmp) } catch {}
        }
    }
}

function Write-AtomicJson {
    param(
        [string]$DstPath,
        [string]$Content
    )
    $parent = [System.IO.Path]::GetDirectoryName($DstPath)
    if (-not [System.IO.Directory]::Exists($parent)) {
        [System.IO.Directory]::CreateDirectory($parent) | Out-Null
    }
    Clear-ReadOnlyIfExists $DstPath
    $tmp = "{0}.tmp.{1}.{2}" -f $DstPath, $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tmp, $Content, $utf8NoBom)
    try {
        $maxAttempts = 5
        for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
            try {
                if ([System.IO.File]::Exists($DstPath)) {
                    [System.IO.File]::Replace($tmp, $DstPath, [NullString]::Value)
                } else {
                    [System.IO.File]::Move($tmp, $DstPath)
                }
                break
            } catch [System.IO.IOException] {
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

# ---------------------------------------------------------------------------
# VerifyOnly Mode
# ---------------------------------------------------------------------------
if ($VerifyOnly) {
    if (-not [System.IO.File]::Exists($VersionJsonPath)) {
        [Console]::Error.WriteLine("Cache verification failed: missing $VersionJsonPath")
        exit 1
    }
    if (-not [System.IO.File]::Exists($CachedSccPath) -or -not [System.IO.File]::Exists($CachedBundlePath)) {
        [Console]::Error.WriteLine("Cache verification failed: missing scc_lib.dll or final.redscripts.bk in $CacheFull")
        exit 1
    }
    $ver = Get-Content -Path $VersionJsonPath -Raw | ConvertFrom-Json
    $expScc = [string](Get-JsonProp $ver 'scc_lib_sha256' '')
    $expBundle = [string](Get-JsonProp $ver 'final_redscripts_sha256' '')
    $actScc = Get-FileSha256Upper $CachedSccPath
    $actBundle = Get-FileSha256Upper $CachedBundlePath

    if (-not $actScc.Equals($expScc, [StringComparison]::OrdinalIgnoreCase)) {
        [Console]::Error.WriteLine("Cache verification failed: scc_lib.dll SHA-256 mismatch (actual=$actScc expected=$expScc)")
        exit 1
    }
    if (-not $actBundle.Equals($expBundle, [StringComparison]::OrdinalIgnoreCase)) {
        [Console]::Error.WriteLine("Cache verification failed: final.redscripts.bk SHA-256 mismatch (actual=$actBundle expected=$expBundle)")
        exit 1
    }
    Write-Output "CACHE_VERIFY_OK cache=$CacheFull source_name=$(Get-JsonProp $ver 'source_name' '')"
    exit 0
}

# ---------------------------------------------------------------------------
# Populate Mode
# ---------------------------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($GameDir)) {
    [Console]::Error.WriteLine("-GameDir is required when -VerifyOnly is not specified.")
    exit 2
}

$GameFull = [System.IO.Path]::GetFullPath($GameDir).TrimEnd('\', '/')
$ExePath  = Join-Path (Join-Path (Join-Path $GameFull 'bin') 'x64') 'Cyberpunk2077.exe'
$SccPath  = Join-Path (Join-Path (Join-Path $GameFull 'engine') 'tools') 'scc_lib.dll'
$CacheSrcDir = Join-Path (Join-Path $GameFull 'r6') 'cache'
$BkPath      = Join-Path $CacheSrcDir 'final.redscripts.bk'
$PlainPath   = Join-Path $CacheSrcDir 'final.redscripts'

foreach ($reqPath in @($ExePath, $SccPath)) {
    if (-not [System.IO.File]::Exists($reqPath)) {
        [Console]::Error.WriteLine("Required source file missing: $reqPath")
        exit 1
    }
}

$PinnedGameExe = 'D9E567071CF23B4D7BA2CC6C2E9C2333DA43292ABA3A5A5405C4752B90D299B2'
$PinnedSccLib  = 'A24AF8B70F602E4E48F5DBDB66109FAC42CA11D67D762B2ADD309074B67FA924'
$PinnedBundle  = '33B46AAF9C053C78314AA4A65780FAD6C3DF12E0272BF5856E648855CF5C5F25'

if (-not $AllowCustomHashes) {
    if (-not $ExpectedGameExeSha256.Equals($PinnedGameExe, [StringComparison]::OrdinalIgnoreCase) -or
        -not $ExpectedSccLibSha256.Equals($PinnedSccLib, [StringComparison]::OrdinalIgnoreCase) -or
        -not $ExpectedFinalRedscriptsSha256.Equals($PinnedBundle, [StringComparison]::OrdinalIgnoreCase)) {
        [Console]::Error.WriteLine("Custom expected hashes require -AllowCustomHashes.")
        exit 2
    }
} else {
    if ([string]::IsNullOrWhiteSpace($ExpectedGameExeSha256) -or
        [string]::IsNullOrWhiteSpace($ExpectedSccLibSha256) -or
        [string]::IsNullOrWhiteSpace($ExpectedFinalRedscriptsSha256)) {
        [Console]::Error.WriteLine("-AllowCustomHashes requires explicit non-empty expected hashes.")
        exit 2
    }
}

$actualExeHash = Get-FileSha256Upper $ExePath
if (-not $actualExeHash.Equals($ExpectedGameExeSha256, [StringComparison]::OrdinalIgnoreCase)) {
    [Console]::Error.WriteLine("Cyberpunk2077.exe SHA-256 mismatch: actual=$actualExeHash expected=$ExpectedGameExeSha256")
    exit 1
}

$actualSccHash = Get-FileSha256Upper $SccPath
if (-not $actualSccHash.Equals($ExpectedSccLibSha256, [StringComparison]::OrdinalIgnoreCase)) {
    [Console]::Error.WriteLine("scc_lib.dll SHA-256 mismatch: actual=$actualSccHash expected=$ExpectedSccLibSha256")
    exit 1
}

# Prefer final.redscripts.bk; else accept unmodified final.redscripts ONLY if SHA-256 matches
$selectedBundlePath = ''
$sourceName = ''
if ([System.IO.File]::Exists($BkPath)) {
    $selectedBundlePath = $BkPath
    $sourceName = 'final.redscripts.bk'
} elseif ([System.IO.File]::Exists($PlainPath)) {
    $selectedBundlePath = $PlainPath
    $sourceName = 'final.redscripts'
} else {
    [Console]::Error.WriteLine("Neither final.redscripts.bk nor final.redscripts found under $CacheSrcDir (never uses .modded).")
    exit 1
}

$actualBundleHash = Get-FileSha256Upper $selectedBundlePath
if (-not $actualBundleHash.Equals($ExpectedFinalRedscriptsSha256, [StringComparison]::OrdinalIgnoreCase)) {
    [Console]::Error.WriteLine("$sourceName SHA-256 mismatch: actual=$actualBundleHash expected=$ExpectedFinalRedscriptsSha256")
    exit 1
}

# Informational mtime cross-check only (hash is the sole trust anchor)
$exeInfo = New-Object System.IO.FileInfo($ExePath)
$bundleInfo = New-Object System.IO.FileInfo($selectedBundlePath)
$mtimeDelta = [Math]::Abs(($exeInfo.LastWriteTimeUtc - $bundleInfo.LastWriteTimeUtc).TotalSeconds)
if ($sourceName -eq 'final.redscripts' -and $mtimeDelta -gt 60.0) {
    Write-Warning ("Informational: final.redscripts mtime differs from Cyberpunk2077.exe by {0:N1}s (SHA-256 matched)." -f $mtimeDelta)
}

if (-not [System.IO.Directory]::Exists($CacheFull)) {
    [System.IO.Directory]::CreateDirectory($CacheFull) | Out-Null
}

Write-AtomicCopyReadOnly -SrcPath $SccPath -DstPath $CachedSccPath
Write-AtomicCopyReadOnly -SrcPath $selectedBundlePath -DstPath $CachedBundlePath

$versionObj = [ordered]@{
    patch_version           = '2.51'
    source_name             = $sourceName
    game_exe_sha256         = $actualExeHash
    scc_lib_sha256          = $actualSccHash
    final_redscripts_sha256 = $actualBundleHash
    cached_utc              = [DateTime]::UtcNow.ToString('o')
}
Write-AtomicJson -DstPath $VersionJsonPath -Content ($versionObj | ConvertTo-Json -Depth 4)

Write-Output "CACHE_INIT_OK cache=$CacheFull source_name=$sourceName"
exit 0
