[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$installer = Join-Path $repoRoot 'tools\install_kimi_config.ps1'
$tempRoot = Join-Path $env:TEMP ('cp-kimi-config-test-' + [guid]::NewGuid().ToString('N'))

function Invoke-TestInstaller {
    param(
        [Parameter(Mandatory = $true)][string]$Mode,
        [Parameter(Mandatory = $true)][string]$KimiHome,
        [Parameter(Mandatory = $true)][string]$BackupDir
    )
    $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer "-$Mode" -DevkitRoot $repoRoot -KimiHome $KimiHome -BackupDir $BackupDir 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Installer mode $Mode failed with exit ${LASTEXITCODE}:`n$($output -join "`n")"
    }
}

try {
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

    $kimiHome = Join-Path $tempRoot 'existing-home'
    $backupDir = Join-Path $tempRoot 'existing-backup'
    New-Item -ItemType Directory -Path (Join-Path $kimiHome 'skills\unrelated-skill') -Force | Out-Null
    $rulesPath = Join-Path $kimiHome 'AGENTS.md'
    [IO.File]::WriteAllText($rulesPath, 'CUSTOM USER RULES', [Text.Encoding]::UTF8)
    $unrelatedPath = Join-Path $kimiHome 'skills\unrelated-skill\SKILL.md'
    [IO.File]::WriteAllText($unrelatedPath, 'KEEP ME', [Text.Encoding]::ASCII)

    Invoke-TestInstaller -Mode Install -KimiHome $kimiHome -BackupDir $backupDir
    Invoke-TestInstaller -Mode VerifyOnly -KimiHome $kimiHome -BackupDir $backupDir
    Invoke-TestInstaller -Mode Install -KimiHome $kimiHome -BackupDir $backupDir
    Invoke-TestInstaller -Mode VerifyOnly -KimiHome $kimiHome -BackupDir $backupDir

    $merged = [IO.File]::ReadAllText($rulesPath)
    if (-not $merged.Contains('CUSTOM USER RULES')) {
        throw 'Existing global rules were not preserved.'
    }
    if ([regex]::Matches($merged, 'cp-devkit Kimi domain rules: begin').Count -ne 1) {
        throw 'Managed rules block was duplicated on reinstall.'
    }
    if ([IO.File]::ReadAllText($unrelatedPath) -ne 'KEEP ME') {
        throw 'Unrelated Kimi skill was modified.'
    }

    Invoke-TestInstaller -Mode Rollback -KimiHome $kimiHome -BackupDir $backupDir
    if ([IO.File]::ReadAllText($rulesPath) -ne 'CUSTOM USER RULES') {
        throw 'Rollback did not restore original rules exactly.'
    }
    foreach ($skill in @('cp2077-blender-car', 'cp2077-blender-char')) {
        if (Test-Path -LiteralPath (Join-Path $kimiHome ('skills\' + $skill))) {
            throw "Rollback left managed skill $skill when it was originally absent."
        }
    }
    if ([IO.File]::ReadAllText($unrelatedPath) -ne 'KEEP ME') {
        throw 'Rollback modified unrelated skill.'
    }

    $freshHome = Join-Path $tempRoot 'fresh-home'
    $freshBackup = Join-Path $tempRoot 'fresh-backup'
    Invoke-TestInstaller -Mode Install -KimiHome $freshHome -BackupDir $freshBackup
    Invoke-TestInstaller -Mode VerifyOnly -KimiHome $freshHome -BackupDir $freshBackup
    Invoke-TestInstaller -Mode Rollback -KimiHome $freshHome -BackupDir $freshBackup
    if (Test-Path -LiteralPath (Join-Path $freshHome 'AGENTS.md')) {
        throw 'Fresh-home rollback left AGENTS.md that did not originally exist.'
    }

    Write-Host '[PASS] install_kimi_config.ps1 install, idempotence, preservation, verify, and rollback tests passed.'
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force
    }
}
