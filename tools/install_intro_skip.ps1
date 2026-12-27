<#
.SYNOPSIS
    Installs or uninstalls the standalone CpDevkitIntroSkip mod into <GameDir>.

.DESCRIPTION
    Thin typed wrapper delegating to canonical tools\deploy_to_gamedir.ps1 with
    -ModFolderName CpDevkitIntroSkip and -ArchivePrefix CpDevkit_IntroSkip.
    Inherits Option 1 human-activity guards, SHA-256 atomic sync, per-mod marker
    (.cp_deployed_marker_CpDevkitIntroSkip.json), -DryRun, -Force, and -Uninstall.
#>

[CmdletBinding()]
param(
    [string]$GameDir = '',
    [string]$BrokerRoot = '',
    [string]$SavedGamesDir = '',
    [int]$CooldownSeconds = 30,
    [switch]$Force,
    [switch]$DryRun,
    [switch]$Uninstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$DevkitRoot = Split-Path -Parent $PSScriptRoot
$DeployScript = Join-Path $PSScriptRoot 'deploy_to_gamedir.ps1'
$ModSourceDir = Join-Path $DevkitRoot 'mods\IntroSkip'

if (-not [System.IO.File]::Exists($DeployScript)) {
    throw "Canonical deploy script not found: $DeployScript"
}
if (-not $Uninstall -and -not [System.IO.Directory]::Exists($ModSourceDir)) {
    throw "IntroSkip mod source directory not found: $ModSourceDir"
}

if ([string]::IsNullOrWhiteSpace($GameDir)) {
    $candidates = @(
        'C:\Program Files (x86)\Steam\steamapps\common\Cyberpunk 2077',
        'C:\Program Files\GOG Galaxy\Games\Cyberpunk 2077',
        'C:\GOG Games\Cyberpunk 2077'
    )
    foreach ($c in $candidates) {
        if ([System.IO.Directory]::Exists((Join-Path $c 'bin\x64'))) {
            $GameDir = $c
            break
        }
    }
}
if ([string]::IsNullOrWhiteSpace($GameDir)) {
    throw 'GameDir not specified and could not be auto-detected. Pass -GameDir "<GameDir>".'
}

$deployParams = @{
    GameDir         = $GameDir
    ModFolderName   = 'CpDevkitIntroSkip'
    ArchivePrefix   = 'CpDevkit_IntroSkip'
    CooldownSeconds = $CooldownSeconds
}
if (-not $Uninstall) {
    $deployParams['SourceDir'] = $ModSourceDir
}
if (-not [string]::IsNullOrWhiteSpace($BrokerRoot)) {
    $deployParams['BrokerRoot'] = $BrokerRoot
}
if (-not [string]::IsNullOrWhiteSpace($SavedGamesDir)) {
    $deployParams['SavedGamesDir'] = $SavedGamesDir
}
if ($Force) { $deployParams['Force'] = $true }
if ($DryRun) { $deployParams['DryRun'] = $true }
if ($Uninstall) { $deployParams['Uninstall'] = $true }

& $DeployScript @deployParams
exit $LASTEXITCODE
