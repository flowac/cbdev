[CmdletBinding()]
param(
    [switch]$Install,
    [switch]$VerifyOnly,
    [switch]$Rollback,
    [string]$KimiHome = (Join-Path $env:USERPROFILE '.kimi-code'),
    [string]$DevkitRoot = '',
    [string]$BackupDir = (Join-Path $env:LOCALAPPDATA 'cp_broker\kimi_config_backup')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($DevkitRoot)) {
    $DevkitRoot = Split-Path -Parent $PSScriptRoot
}

$modeCount = @($Install.IsPresent, $VerifyOnly.IsPresent, $Rollback.IsPresent | Where-Object { $_ }).Count
if ($modeCount -ne 1) {
    Write-Error 'Specify exactly one mode: -Install, -VerifyOnly, or -Rollback.'
    exit 2
}

$DevkitRoot = [IO.Path]::GetFullPath($DevkitRoot).TrimEnd('\')
$KimiHome = [IO.Path]::GetFullPath($KimiHome).TrimEnd('\')
$BackupDir = [IO.Path]::GetFullPath($BackupDir).TrimEnd('\')

$ManagedSkills = @('cp2077-blender-car', 'cp2077-blender-char')
$BeginMarker = '<!-- cp-devkit Kimi domain rules: begin -->'
$EndMarker = '<!-- cp-devkit Kimi domain rules: end -->'
$FragmentPath = Join-Path $DevkitRoot '.kimi\rules\AGENTS.md'
$TargetRulesPath = Join-Path $KimiHome 'AGENTS.md'

function Get-NormalizedText {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    return $Text.Replace("`r`n", "`n")
}

function Get-RelativeFileMap {
    param([Parameter(Mandatory = $true)][string]$RootPath)
    $map = @{}
    if (-not (Test-Path -LiteralPath $RootPath)) {
        return $map
    }
    foreach ($file in @(Get-ChildItem -LiteralPath $RootPath -Recurse -File -Force)) {
        $rel = $file.FullName.Substring($RootPath.Length + 1).Replace('/', '\')
        $map[$rel] = $file.FullName
    }
    return $map
}

function Test-DirectorySame {
    param(
        [Parameter(Mandatory = $true)][string]$ExpectedDir,
        [Parameter(Mandatory = $true)][string]$ActualDir
    )
    if (-not (Test-Path -LiteralPath $ExpectedDir) -or -not (Test-Path -LiteralPath $ActualDir)) {
        return $false
    }
    $expectedMap = Get-RelativeFileMap -RootPath $ExpectedDir
    $actualMap = Get-RelativeFileMap -RootPath $ActualDir
    if ($expectedMap.Count -ne $actualMap.Count) {
        return $false
    }
    foreach ($key in $expectedMap.Keys) {
        if (-not $actualMap.ContainsKey($key)) {
            return $false
        }
        $h1 = (Get-FileHash -LiteralPath $expectedMap[$key] -Algorithm SHA256).Hash
        $h2 = (Get-FileHash -LiteralPath $actualMap[$key] -Algorithm SHA256).Hash
        if ($h1 -ne $h2) {
            return $false
        }
    }
    return $true
}

function Get-MergedRules {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Existing)
    $fragment = (Get-NormalizedText -Text ([IO.File]::ReadAllText($FragmentPath))).Trim()
    $normalized = Get-NormalizedText -Text $Existing
    $beginCount = [regex]::Matches($normalized, [regex]::Escape($BeginMarker)).Count
    $endCount = [regex]::Matches($normalized, [regex]::Escape($EndMarker)).Count
    if ($beginCount -ne $endCount -or $beginCount -gt 1) {
        throw "Malformed Kimi managed rule markers in $TargetRulesPath"
    }
    if ($beginCount -eq 1) {
        $pattern = [regex]::Escape($BeginMarker) + '(?s:.*?)' + [regex]::Escape($EndMarker)
        return [regex]::Replace($normalized, $pattern, { param($m) return $fragment })
    }
    if ([string]::IsNullOrWhiteSpace($normalized)) {
        return $fragment + "`n"
    }
    return $normalized.TrimEnd() + "`n`n" + $fragment + "`n"
}

function Invoke-Verify {
    $errors = New-Object System.Collections.Generic.List[string]
    foreach ($skill in $ManagedSkills) {
        $sourceDir = Join-Path $DevkitRoot ('.kimi\skills\' + $skill)
        $targetDir = Join-Path $KimiHome ('skills\' + $skill)
        if (-not (Test-Path -LiteralPath (Join-Path $sourceDir 'SKILL.md'))) {
            $errors.Add("Missing canonical skill: $sourceDir\SKILL.md")
            continue
        }
        if (-not (Test-DirectorySame -ExpectedDir $sourceDir -ActualDir $targetDir)) {
            $errors.Add("Installed skill differs from canonical source: $skill")
        }
    }

    if (-not (Test-Path -LiteralPath $TargetRulesPath)) {
        $errors.Add("Missing Kimi rules file: $TargetRulesPath")
    } else {
        $fragment = (Get-NormalizedText -Text ([IO.File]::ReadAllText($FragmentPath))).Trim()
        $current = Get-NormalizedText -Text ([IO.File]::ReadAllText($TargetRulesPath))
        if (-not $current.Contains($fragment)) {
            $errors.Add('Managed Kimi domain rules block is missing or stale.')
        }
        if ([regex]::Matches($current, [regex]::Escape($BeginMarker)).Count -ne 1) {
            $errors.Add('Expected exactly one managed Kimi domain rules block.')
        }
    }

    if ($errors.Count -gt 0) {
        foreach ($e in $errors) {
            Write-Host "[FAIL] $e"
        }
        return $false
    }
    Write-Host "[PASS] Verified $($ManagedSkills.Count) Kimi skills and one managed Kimi rules block under $KimiHome."
    return $true
}

function Backup-Once {
    if (-not (Test-Path -LiteralPath $BackupDir)) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    }
    $rulesBackup = Join-Path $BackupDir 'AGENTS.md'
    $rulesAbsent = Join-Path $BackupDir 'AGENTS.md.absent'
    if (-not (Test-Path -LiteralPath $rulesBackup) -and -not (Test-Path -LiteralPath $rulesAbsent)) {
        if (Test-Path -LiteralPath $TargetRulesPath) {
            Copy-Item -LiteralPath $TargetRulesPath -Destination $rulesBackup -Force
        } else {
            [IO.File]::WriteAllText($rulesAbsent, 'absent', [Text.Encoding]::ASCII)
        }
    }

    foreach ($skill in $ManagedSkills) {
        $targetDir = Join-Path $KimiHome ('skills\' + $skill)
        $skillBackup = Join-Path $BackupDir ('skills\' + $skill)
        $skillAbsent = $skillBackup + '.absent'
        if (-not (Test-Path -LiteralPath $skillBackup) -and -not (Test-Path -LiteralPath $skillAbsent)) {
            $backupParent = Split-Path -Parent $skillBackup
            if (-not (Test-Path -LiteralPath $backupParent)) {
                New-Item -ItemType Directory -Path $backupParent -Force | Out-Null
            }
            if (Test-Path -LiteralPath $targetDir) {
                Copy-Item -LiteralPath $targetDir -Destination $skillBackup -Recurse -Force
            } else {
                [IO.File]::WriteAllText($skillAbsent, 'absent', [Text.Encoding]::ASCII)
            }
        }
    }
}

if ($VerifyOnly) {
    if (Invoke-Verify) { exit 0 }
    exit 1
}

if ($Install) {
    foreach ($skill in $ManagedSkills) {
        $sourceSkill = Join-Path $DevkitRoot ('.kimi\skills\' + $skill + '\SKILL.md')
        if (-not (Test-Path -LiteralPath $sourceSkill)) {
            throw "Missing canonical Kimi skill: $sourceSkill"
        }
    }
    if (-not (Test-Path -LiteralPath $FragmentPath)) {
        throw "Missing canonical Kimi rules fragment: $FragmentPath"
    }

    Backup-Once
    if (-not (Test-Path -LiteralPath $KimiHome)) {
        New-Item -ItemType Directory -Path $KimiHome -Force | Out-Null
    }
    $skillsRoot = Join-Path $KimiHome 'skills'
    if (-not (Test-Path -LiteralPath $skillsRoot)) {
        New-Item -ItemType Directory -Path $skillsRoot -Force | Out-Null
    }
    foreach ($skill in $ManagedSkills) {
        $sourceDir = Join-Path $DevkitRoot ('.kimi\skills\' + $skill)
        $targetDir = Join-Path $skillsRoot $skill
        if (Test-Path -LiteralPath $targetDir) {
            Remove-Item -LiteralPath $targetDir -Recurse -Force
        }
        Copy-Item -LiteralPath $sourceDir -Destination $targetDir -Recurse -Force
    }

    $existingRules = ''
    if (Test-Path -LiteralPath $TargetRulesPath) {
        $existingRules = [IO.File]::ReadAllText($TargetRulesPath)
    }
    $mergedRules = Get-MergedRules -Existing $existingRules
    [IO.File]::WriteAllText($TargetRulesPath, $mergedRules, (New-Object Text.UTF8Encoding($false)))

    if (Invoke-Verify) { exit 0 }
    exit 1
}

if ($Rollback) {
    if (-not (Test-Path -LiteralPath $BackupDir)) {
        throw "Backup directory not found: $BackupDir"
    }
    $rulesBackup = Join-Path $BackupDir 'AGENTS.md'
    $rulesAbsent = Join-Path $BackupDir 'AGENTS.md.absent'
    if (Test-Path -LiteralPath $rulesAbsent) {
        if (Test-Path -LiteralPath $TargetRulesPath) {
            Remove-Item -LiteralPath $TargetRulesPath -Force
        }
    } elseif (Test-Path -LiteralPath $rulesBackup) {
        $rulesParent = Split-Path -Parent $TargetRulesPath
        if (-not (Test-Path -LiteralPath $rulesParent)) {
            New-Item -ItemType Directory -Path $rulesParent -Force | Out-Null
        }
        Copy-Item -LiteralPath $rulesBackup -Destination $TargetRulesPath -Force
    } else {
        throw 'No rules backup marker found; refusing rollback.'
    }

    foreach ($skill in $ManagedSkills) {
        $targetDir = Join-Path $KimiHome ('skills\' + $skill)
        $skillBackup = Join-Path $BackupDir ('skills\' + $skill)
        $skillAbsent = $skillBackup + '.absent'
        if (Test-Path -LiteralPath $skillAbsent) {
            if (Test-Path -LiteralPath $targetDir) {
                Remove-Item -LiteralPath $targetDir -Recurse -Force
            }
        } elseif (Test-Path -LiteralPath $skillBackup) {
            if (Test-Path -LiteralPath $targetDir) {
                Remove-Item -LiteralPath $targetDir -Recurse -Force
            }
            Copy-Item -LiteralPath $skillBackup -Destination $targetDir -Recurse -Force
        } else {
            throw "No skill backup found for $skill; refusing rollback."
        }
    }

    foreach ($skill in $ManagedSkills) {
        $targetDir = Join-Path $KimiHome ('skills\' + $skill)
        $skillBackup = Join-Path $BackupDir ('skills\' + $skill)
        $skillAbsent = $skillBackup + '.absent'
        if (Test-Path -LiteralPath $skillAbsent) {
            if (Test-Path -LiteralPath $targetDir) {
                throw "Rollback left unexpected skill: $targetDir"
            }
        } elseif (-not (Test-DirectorySame -ExpectedDir $skillBackup -ActualDir $targetDir)) {
            throw "Rollback verification failed for $skill"
        }
    }
    if (Test-Path -LiteralPath $rulesAbsent) {
        if (Test-Path -LiteralPath $TargetRulesPath) {
            throw "Rollback left unexpected rules file: $TargetRulesPath"
        }
    } else {
        $restoredHash = (Get-FileHash -LiteralPath $TargetRulesPath -Algorithm SHA256).Hash
        $backupHash = (Get-FileHash -LiteralPath $rulesBackup -Algorithm SHA256).Hash
        if ($restoredHash -ne $backupHash) {
            throw 'Rollback rules hash verification failed.'
        }
    }

    Write-Host "[PASS] Rolled back Kimi domain skills and rules under $KimiHome."
    exit 0
}
