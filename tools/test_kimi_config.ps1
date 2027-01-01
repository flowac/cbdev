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
        [Parameter(Mandatory = $true)][string]$BackupDir,
        [string]$DevkitRoot = $repoRoot,
        [bool]$ExpectSuccess = $true
    )
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer "-$Mode" -DevkitRoot $DevkitRoot -KimiHome $KimiHome -BackupDir $BackupDir 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    if ($ExpectSuccess -and $code -ne 0) {
        throw "Installer mode $Mode failed with exit ${code}:`n$($output -join "`n")"
    }
    if (-not $ExpectSuccess -and $code -eq 0) {
        throw "Installer mode $Mode unexpectedly succeeded when failure was expected (DevkitRoot=$DevkitRoot)."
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

    $fixtureRoot = Join-Path $tempRoot 'fixture-devkit'
    foreach ($sub in @('.kimi\skills\cp2077-blender-car', '.kimi\skills\cp2077-blender-char', '.kimi\rules', 'skills\cp2077-blender-car', 'skills\cp2077-blender-char')) {
        New-Item -ItemType Directory -Path (Join-Path $fixtureRoot $sub) -Force | Out-Null
    }
    Copy-Item -LiteralPath (Join-Path $repoRoot '.kimi\rules\AGENTS.md') -Destination (Join-Path $fixtureRoot '.kimi\rules\AGENTS.md') -Force
    foreach ($s in @('cp2077-blender-car', 'cp2077-blender-char')) {
        Copy-Item -LiteralPath (Join-Path $repoRoot ".kimi\skills\$s\SKILL.md") -Destination (Join-Path $fixtureRoot ".kimi\skills\$s\SKILL.md") -Force
        Copy-Item -LiteralPath (Join-Path $repoRoot "skills\$s\SKILL.md") -Destination (Join-Path $fixtureRoot "skills\$s\SKILL.md") -Force
    }
    $driftHome = Join-Path $tempRoot 'drift-home'
    $driftBackup = Join-Path $tempRoot 'drift-backup'
    Invoke-TestInstaller -Mode Install -KimiHome $driftHome -BackupDir $driftBackup -DevkitRoot $fixtureRoot -ExpectSuccess $true
    Invoke-TestInstaller -Mode VerifyOnly -KimiHome $driftHome -BackupDir $driftBackup -DevkitRoot $fixtureRoot -ExpectSuccess $true

    $carKimiFixture = Join-Path $fixtureRoot '.kimi\skills\cp2077-blender-car\SKILL.md'
    Add-Content -LiteralPath $carKimiFixture -Value "`nDRIFTED KIMI-ONLY INSTRUCTION`n" -Encoding ASCII
    Invoke-TestInstaller -Mode VerifyOnly -KimiHome $driftHome -BackupDir $driftBackup -DevkitRoot $fixtureRoot -ExpectSuccess $false
    $installedCar = Join-Path $driftHome 'skills\cp2077-blender-car\SKILL.md'
    $installedHashBefore = (Get-FileHash -LiteralPath $installedCar -Algorithm SHA256).Hash
    Invoke-TestInstaller -Mode Install -KimiHome $driftHome -BackupDir $driftBackup -DevkitRoot $fixtureRoot -ExpectSuccess $false
    $installedHashAfter = (Get-FileHash -LiteralPath $installedCar -Algorithm SHA256).Hash
    if ($installedHashBefore -ne $installedHashAfter) {
        throw 'Drifted Kimi skill source was installed over the last good installed copy.'
    }

    Copy-Item -LiteralPath (Join-Path $repoRoot '.kimi\skills\cp2077-blender-car\SKILL.md') -Destination $carKimiFixture -Force
    Invoke-TestInstaller -Mode VerifyOnly -KimiHome $driftHome -BackupDir $driftBackup -DevkitRoot $fixtureRoot -ExpectSuccess $true

    $charCanonicalFixture = Join-Path $fixtureRoot 'skills\cp2077-blender-char\SKILL.md'
    Add-Content -LiteralPath $charCanonicalFixture -Value "`nCANONICAL-ONLY UNPORTED CHANGE`n" -Encoding ASCII
    Invoke-TestInstaller -Mode VerifyOnly -KimiHome $driftHome -BackupDir $driftBackup -DevkitRoot $fixtureRoot -ExpectSuccess $false
    Copy-Item -LiteralPath (Join-Path $repoRoot 'skills\cp2077-blender-char\SKILL.md') -Destination $charCanonicalFixture -Force

    $installedChar = Join-Path $driftHome 'skills\cp2077-blender-char\SKILL.md'
    Add-Content -LiteralPath $installedChar -Value "`nINSTALLED COPY TAMPER`n" -Encoding ASCII
    Invoke-TestInstaller -Mode VerifyOnly -KimiHome $driftHome -BackupDir $driftBackup -DevkitRoot $fixtureRoot -ExpectSuccess $false
    Invoke-TestInstaller -Mode Install -KimiHome $driftHome -BackupDir $driftBackup -DevkitRoot $fixtureRoot -ExpectSuccess $true
    Invoke-TestInstaller -Mode VerifyOnly -KimiHome $driftHome -BackupDir $driftBackup -DevkitRoot $fixtureRoot -ExpectSuccess $true

    Write-Host '[PASS] install_kimi_config.ps1 install, idempotence, preservation, canonical drift guard, verify, and rollback tests passed.'
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force
    }
}
