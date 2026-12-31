[CmdletBinding()]
param(
    [switch]$Install,
    [switch]$VerifyOnly,
    [switch]$Rollback,
    [string]$ConfigDir = (Join-Path $env:USERPROFILE '.gemini\config'),
    [string]$BackupDir = (Join-Path $env:LOCALAPPDATA 'cp_broker\config_backup_pre_junction'),
    [string]$DevkitRoot = '',
    [string]$PipeMasterRoot = ''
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
$ConfigDir = [IO.Path]::GetFullPath($ConfigDir).TrimEnd('\')
$BackupDir = [IO.Path]::GetFullPath($BackupDir).TrimEnd('\')
if ([string]::IsNullOrWhiteSpace($PipeMasterRoot)) {
    $resolvedPipeRoot = Join-Path (Split-Path -Parent $DevkitRoot) 'Pipe-master'
} else {
    $resolvedPipeRoot = $PipeMasterRoot
}
$resolvedPipeRoot = [IO.Path]::GetFullPath($resolvedPipeRoot).TrimEnd('\')

$ManagedRelPaths = @(
    'rules',
    'agents',
    'skills\audio-engineering',
    'skills\cp2077-blender-car',
    'skills\cp2077-blender-char',
    'skills\git-identity-scrub',
    'skills\macos-disk-sweep',
    'skills\pi'
)

function Test-IsReparsePoint {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        return $false
    }
    $attrs = [IO.File]::GetAttributes($Path)
    return (($attrs -band [IO.FileAttributes]::ReparsePoint) -ne 0)
}

function Remove-JunctionOnly {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-IsReparsePoint -Path $Path)) {
        throw "Refusing to rmdir non-reparse path: $Path"
    }
    & cmd.exe /c "rmdir `"$Path`"" | Out-Null
    if ($LASTEXITCODE -ne 0 -or (Test-Path -LiteralPath $Path)) {
        throw "Failed to remove junction: $Path (exit=$LASTEXITCODE)"
    }
}

function New-DirJunction {
    param(
        [Parameter(Mandatory = $true)][string]$LinkPath,
        [Parameter(Mandatory = $true)][string]$TargetPath
    )
    $parent = Split-Path -Parent $LinkPath
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    & cmd.exe /c "mklink /J `"$LinkPath`" `"$TargetPath`"" | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-IsReparsePoint -Path $LinkPath)) {
        throw "Failed to create junction: $LinkPath -> $TargetPath (exit=$LASTEXITCODE)"
    }
}

function Get-NormalizedJunctionTarget {
    param([Parameter(Mandatory = $true)][string]$Path)
    $item = Get-Item -LiteralPath $Path -Force
    $t = $item.Target
    if ($t -is [Array]) {
        $t = $t[0]
    }
    if ([string]::IsNullOrWhiteSpace([string]$t)) {
        return ''
    }
    return [IO.Path]::GetFullPath([string]$t).TrimEnd('\')
}

function Get-DevkitSkillsConfigPathString {
    $skillsTarget = [IO.Path]::GetFullPath((Join-Path $DevkitRoot 'skills')).TrimEnd('\')
    $homeNorm = [IO.Path]::GetFullPath($env:USERPROFILE).TrimEnd('\')
    if ($skillsTarget.StartsWith(($homeNorm + '\'), [System.StringComparison]::OrdinalIgnoreCase)) {
        $sub = $skillsTarget.Substring($homeNorm.Length + 1).Replace('\', '/')
        return ('~/' + $sub)
    }
    return $skillsTarget.Replace('\', '/')
}

function Resolve-SkillsEntryPath {
    param([Parameter(Mandatory = $true)][string]$EntryPath)
    $p = $EntryPath.Trim()
    if ($p.StartsWith('~/') -or $p.StartsWith('~\')) {
        $rel = $p.Substring(2).Replace('/', '\')
        return [IO.Path]::GetFullPath((Join-Path $env:USERPROFILE $rel)).TrimEnd('\')
    }
    if ([IO.Path]::IsPathRooted($p)) {
        return [IO.Path]::GetFullPath($p.Replace('/', '\')).TrimEnd('\')
    }
    return [IO.Path]::GetFullPath((Join-Path $ConfigDir ($p.Replace('/', '\')))).TrimEnd('\')
}

function Invoke-Verify {
    $errors = New-Object System.Collections.Generic.List[string]

    $skillsDir = Join-Path $ConfigDir 'skills'
    if (-not (Test-Path -LiteralPath $skillsDir)) {
        $errors.Add("Missing skills directory: $skillsDir")
    } elseif (Test-IsReparsePoint -Path $skillsDir) {
        $errors.Add("skills directory must be a real directory, not a junction: $skillsDir")
    }

    $pluginsDir = Join-Path $ConfigDir 'plugins'
    $pluginsNote = 'config\plugins absent (skipped)'
    if (Test-Path -LiteralPath $pluginsDir) {
        if (Test-IsReparsePoint -Path $pluginsDir) {
            $errors.Add("plugins directory must not be a junction: $pluginsDir")
        } else {
            $pluginsNote = 'untouched config\plugins dir'
        }
    }

    # Native <skills> discovery requires skills.json pointing to real cp-devkit\skills
    # (Windows directory scanners skip ReparsePoint child entries under config\skills\*)
    $skillsJsonPath = Join-Path $ConfigDir 'skills.json'
    $expectedSkillsTarget = [IO.Path]::GetFullPath((Join-Path $DevkitRoot 'skills')).TrimEnd('\')
    if (-not (Test-Path -LiteralPath $skillsJsonPath)) {
        $errors.Add("Missing skills.json for native Antigravity skill discovery: $skillsJsonPath")
    } else {
        try {
            $sj = Get-Content -LiteralPath $skillsJsonPath -Raw | ConvertFrom-Json
            $matchedEntry = $false
            if ($null -ne $sj -and ($sj.PSObject.Properties.Name -contains 'entries') -and $null -ne $sj.entries) {
                foreach ($ent in @($sj.entries)) {
                    if ($null -ne $ent -and ($ent.PSObject.Properties.Name -contains 'path') -and -not [string]::IsNullOrWhiteSpace([string]$ent.path)) {
                        $resolvedEnt = Resolve-SkillsEntryPath -EntryPath ([string]$ent.path)
                        if ($resolvedEnt -ieq $expectedSkillsTarget) {
                            $matchedEntry = $true
                            break
                        }
                    }
                }
            }
            if (-not $matchedEntry) {
                $errors.Add("skills.json does not contain an entry resolving to '$expectedSkillsTarget': $skillsJsonPath")
            }
        } catch {
            $errors.Add("Failed to parse skills.json ($skillsJsonPath): $($_.Exception.Message)")
        }
    }

    foreach ($rel in $ManagedRelPaths) {
        $linkPath = Join-Path $ConfigDir $rel
        $expectedTarget = [IO.Path]::GetFullPath((Join-Path $DevkitRoot $rel)).TrimEnd('\')

        if (-not (Test-Path -LiteralPath $linkPath)) {
            $errors.Add("Missing junction: $linkPath")
            continue
        }
        if (-not (Test-IsReparsePoint -Path $linkPath)) {
            $errors.Add("Path is not a junction (ReparsePoint): $linkPath")
            continue
        }
        $actualTarget = Get-NormalizedJunctionTarget -Path $linkPath
        if ($actualTarget -ine $expectedTarget) {
            $errors.Add("Junction target mismatch for $rel`: actual='$actualTarget' expected='$expectedTarget'")
        }
    }

    $canonicalFiles = @(
        Get-ChildItem -LiteralPath (Join-Path $DevkitRoot 'rules'), (Join-Path $DevkitRoot 'agents'), (Join-Path $DevkitRoot 'skills') -Recurse -File
    )
    if ($canonicalFiles.Count -lt 18) {
        $errors.Add("Expected at least 18 managed files in devkit, found $($canonicalFiles.Count)")
    }

    $checkedCount = 0
    foreach ($cf in $canonicalFiles) {
        $relFile = $cf.FullName.Substring($DevkitRoot.Length + 1)
        $cfgFile = Join-Path $ConfigDir $relFile
        if (-not (Test-Path -LiteralPath $cfgFile)) {
            $errors.Add("Managed file unreadable via config link: $cfgFile")
            continue
        }
        $null = [IO.File]::ReadAllBytes($cfgFile)
        $h1 = (Get-FileHash -LiteralPath $cf.FullName -Algorithm SHA256).Hash
        $h2 = (Get-FileHash -LiteralPath $cfgFile -Algorithm SHA256).Hash
        if ($h1 -ne $h2) {
            $errors.Add("Hash mismatch for $relFile`: devkit=$h1 config=$h2")
            continue
        }
        $checkedCount++
    }

    # H6: Verify standalone 2076-chars SKILL.md parity if sibling repo exists
    $siblingCharsSkill = Join-Path (Split-Path -Parent $DevkitRoot) '2076-chars\skills\cp2077-blender-char\SKILL.md'
    $devkitCharsSkill = Join-Path $DevkitRoot 'skills\cp2077-blender-char\SKILL.md'
    $charsParityNote = '2076-chars absent (skipped)'
    if (Test-Path -LiteralPath $siblingCharsSkill) {
        $hc1 = (Get-FileHash -LiteralPath $devkitCharsSkill -Algorithm SHA256).Hash
        $hc2 = (Get-FileHash -LiteralPath $siblingCharsSkill -Algorithm SHA256).Hash
        if ($hc1 -ne $hc2) {
            $errors.Add("2076-chars SKILL.md hash mismatch: devkit=$hc1 2076-chars=$hc2")
        } else {
            $charsParityNote = '2076-chars SKILL.md parity'
        }
    }

    # H7: 2-way file-set & SHA-256 parity with sibling ../Pipe-master (when present)
    $pipeMirrorSubtrees = @(
        'agents',
        'skills\pi',
        'skills\audio-engineering',
        'skills\git-identity-scrub',
        'skills\macos-disk-sweep'
    )
    $pipeAllowedRootFiles = @(
        '.gitignore',
        'LICENSE',
        'README.md',
        'rules\AGENTS.md'
    )
    $pipeTrackedFiles = New-Object System.Collections.Generic.List[string]
    $pipeParityNote = 'Pipe-master absent (skipped)'
    if (Test-Path -LiteralPath $resolvedPipeRoot) {
        $devkitPipeMap = @{}
        $pipeMirrorMap = @{}
        foreach ($sub in $pipeMirrorSubtrees) {
            $dSub = Join-Path $DevkitRoot $sub
            $pSub = Join-Path $resolvedPipeRoot $sub
            if (-not (Test-Path -LiteralPath $dSub)) {
                $errors.Add("Missing devkit Pipe-master subtree: $dSub")
            } else {
                foreach ($f in @(Get-ChildItem -LiteralPath $dSub -Recurse -File -Force)) {
                    $relP = $f.FullName.Substring($DevkitRoot.Length + 1)
                    $devkitPipeMap[$relP.ToLowerInvariant()] = [PSCustomObject]@{ Rel = $relP; Full = $f.FullName }
                }
            }
            if (-not (Test-Path -LiteralPath $pSub)) {
                $errors.Add("Missing Pipe-master subtree: $pSub")
            } else {
                foreach ($f in @(Get-ChildItem -LiteralPath $pSub -Recurse -File -Force)) {
                    $relP = $f.FullName.Substring($resolvedPipeRoot.Length + 1)
                    $pipeMirrorMap[$relP.ToLowerInvariant()] = [PSCustomObject]@{ Rel = $relP; Full = $f.FullName }
                }
            }
        }
        $pipeMatched = 0
        foreach ($k in $devkitPipeMap.Keys) {
            $dItem = $devkitPipeMap[$k]
            if (-not $pipeMirrorMap.ContainsKey($k)) {
                $errors.Add("Pipe-master missing mirrored file: $($dItem.Rel)")
                continue
            }
            $pItem = $pipeMirrorMap[$k]
            $hd = (Get-FileHash -LiteralPath $dItem.Full -Algorithm SHA256).Hash
            $hp = (Get-FileHash -LiteralPath $pItem.Full -Algorithm SHA256).Hash
            if ($hd -ne $hp) {
                $errors.Add("Pipe-master hash mismatch for $($dItem.Rel): devkit=$hd pipe-master=$hp")
                continue
            }
            $pipeMatched++
        }
        foreach ($k in $pipeMirrorMap.Keys) {
            if (-not $devkitPipeMap.ContainsKey($k)) {
                $errors.Add("Pipe-master contains extra unmirrored file: $($pipeMirrorMap[$k].Rel)")
            }
        }
        $gitDir = Join-Path $resolvedPipeRoot '.git'
        if (Test-Path -LiteralPath $gitDir) {
            $lsOut = @(& git -C $resolvedPipeRoot ls-files)
            if ($LASTEXITCODE -ne 0) {
                $errors.Add("Failed to run git ls-files on Pipe-master: $resolvedPipeRoot (exit=$LASTEXITCODE)")
            } else {
                foreach ($line in $lsOut) {
                    if ([string]::IsNullOrWhiteSpace($line)) { continue }
                    $normRel = $line.Trim().Replace('/', '\')
                    $pipeTrackedFiles.Add($normRel)
                    $isAllowed = $false
                    foreach ($af in $pipeAllowedRootFiles) {
                        if ($normRel -ieq $af) {
                            $isAllowed = $true
                            break
                        }
                    }
                    if (-not $isAllowed) {
                        foreach ($sub in $pipeMirrorSubtrees) {
                            if ($normRel.StartsWith(($sub + '\'), [System.StringComparison]::OrdinalIgnoreCase)) {
                                $isAllowed = $true
                                break
                            }
                        }
                    }
                    if (-not $isAllowed) {
                        $errors.Add("Pipe-master contains unexpected tracked file outside allowlist: $normRel")
                    }
                }
            }
        }
        $pipeParityNote = "Pipe-master 2-way parity ($pipeMatched/$($devkitPipeMap.Count) files)"
    }

    # H8: Unconditional generic-boundary leak scan on cp-devkit /pi specs + all Pipe-master tracked files
    $boundaryTargets = New-Object System.Collections.Generic.List[object]
    $piSkillPath = Join-Path $DevkitRoot 'skills\pi\SKILL.md'
    if (Test-Path -LiteralPath $piSkillPath) {
        $boundaryTargets.Add([PSCustomObject]@{ Label = 'cp-devkit\skills\pi\SKILL.md'; Path = $piSkillPath })
    } else {
        $errors.Add("Missing /pi skill for generic-boundary scan: $piSkillPath")
    }
    $agentsDir = Join-Path $DevkitRoot 'agents'
    if (Test-Path -LiteralPath $agentsDir) {
        foreach ($af in @(Get-ChildItem -LiteralPath $agentsDir -Filter '*.md' -File)) {
            $relA = $af.FullName.Substring($DevkitRoot.Length + 1)
            $boundaryTargets.Add([PSCustomObject]@{ Label = ('cp-devkit\' + $relA); Path = $af.FullName })
        }
    } else {
        $errors.Add("Missing agents directory for generic-boundary scan: $agentsDir")
    }
    if ($pipeTrackedFiles.Count -gt 0) {
        foreach ($pfRel in $pipeTrackedFiles) {
            $pfFull = Join-Path $resolvedPipeRoot $pfRel
            if (Test-Path -LiteralPath $pfFull) {
                $boundaryTargets.Add([PSCustomObject]@{ Label = ('Pipe-master\' + $pfRel); Path = $pfFull })
            }
        }
    }

    $leakPatterns = @(
        '(?i)\b(cp2077|cyberpunk|2077|wolvenkit|redscript|red4ext|redengine|archivexl|tweakxl|codeware|audioware|cet|wwise|cr2w|cb2076|cb2078|cb2079|2076-chars|2076-voices|cp-devkit|cp_lock|cp_broker|edgerunners|crystalcoat|gitl|tweakdb|contact_sheet\w*)\b',
        '(?i)(blender-car|blender-char|3d-car|night city|patch 2\.51|blender mcp|%localappdata%|\.reds\b)',
        '(?i)[A-Z]:\\Users\\(?!<)',
        '(?i)userdata[\\/]\d{4,}'
    )
    foreach ($bt in $boundaryTargets) {
        $rawText = [IO.File]::ReadAllText($bt.Path)
        foreach ($pat in $leakPatterns) {
            $m = [regex]::Match($rawText, $pat)
            if ($m.Success) {
                $errors.Add("Generic-boundary leak in $($bt.Label)`: matched '$($m.Value)' (pattern: $pat)")
            }
        }
    }

    if ($errors.Count -gt 0) {
        foreach ($e in $errors) {
            Write-Host "[FAIL] $e"
        }
        return $false
    }

    Write-Host "[PASS] Verified $($ManagedRelPaths.Count) junctions, skills.json discovery manifest, real config\skills dir, $pluginsNote, $checkedCount managed files, $charsParityNote, $pipeParityNote, and generic-boundary scan ($($boundaryTargets.Count) files)."
    return $true
}

if ($VerifyOnly) {
    $ok = Invoke-Verify
    if (-not $ok) { exit 1 }
    exit 0
}

if ($Install) {
    foreach ($rel in $ManagedRelPaths) {
        $src = Join-Path $DevkitRoot $rel
        if (-not (Test-Path -LiteralPath $src)) {
            throw "Missing devkit source directory: $src"
        }
    }

    if (-not (Test-Path -LiteralPath $ConfigDir)) {
        New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null
    }

    $skillsDir = Join-Path $ConfigDir 'skills'
    if (Test-IsReparsePoint -Path $skillsDir) {
        throw "Refusing to install: $skillsDir is already a ReparsePoint (must be a real directory)."
    }
    if (-not (Test-Path -LiteralPath $skillsDir)) {
        New-Item -ItemType Directory -Path $skillsDir -Force | Out-Null
    }

    foreach ($rel in $ManagedRelPaths) {
        $linkPath = Join-Path $ConfigDir $rel
        $targetPath = [IO.Path]::GetFullPath((Join-Path $DevkitRoot $rel)).TrimEnd('\')
        $bakPath = Join-Path $BackupDir $rel

        if (Test-IsReparsePoint -Path $linkPath) {
            Remove-JunctionOnly -Path $linkPath
        } elseif (Test-Path -LiteralPath $linkPath) {
            if (-not (Test-Path -LiteralPath $bakPath)) {
                $bakParent = Split-Path -Parent $bakPath
                if (-not (Test-Path -LiteralPath $bakParent)) {
                    New-Item -ItemType Directory -Path $bakParent -Force | Out-Null
                }
                Copy-Item -LiteralPath $linkPath -Destination $bakPath -Recurse -Force
                Write-Host "[BACKUP] $rel -> $bakPath"
            }
            Remove-Item -LiteralPath $linkPath -Recurse -Force
        }

        New-DirJunction -LinkPath $linkPath -TargetPath $targetPath
        Write-Host "[LINK] $rel -> $targetPath"
    }

    $skillsJsonPath = Join-Path $ConfigDir 'skills.json'
    $bakSkillsJson = Join-Path $BackupDir 'skills.json'
    $bakNoSkillsJsonSentinel = Join-Path $BackupDir 'skills.json.absent'
    $desiredEntryStr = Get-DevkitSkillsConfigPathString
    $expectedSkillsTarget = [IO.Path]::GetFullPath((Join-Path $DevkitRoot 'skills')).TrimEnd('\')

    if ((-not (Test-Path -LiteralPath $bakSkillsJson)) -and (-not (Test-Path -LiteralPath $bakNoSkillsJsonSentinel))) {
        if (-not (Test-Path -LiteralPath $BackupDir)) {
            New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
        }
        if (Test-Path -LiteralPath $skillsJsonPath) {
            Copy-Item -LiteralPath $skillsJsonPath -Destination $bakSkillsJson -Force
        } else {
            [IO.File]::WriteAllText($bakNoSkillsJsonSentinel, 'absent', [System.Text.Encoding]::ASCII)
        }
    }

    $entriesList = New-Object System.Collections.ArrayList
    $inheritsVal = $null
    if (Test-Path -LiteralPath $skillsJsonPath) {
        $existingObj = Get-Content -LiteralPath $skillsJsonPath -Raw | ConvertFrom-Json
        if ($null -ne $existingObj) {
            if ($existingObj.PSObject.Properties.Name -contains 'inherits') {
                $inheritsVal = $existingObj.inherits
            }
            if (($existingObj.PSObject.Properties.Name -contains 'entries') -and $null -ne $existingObj.entries) {
                foreach ($e in @($existingObj.entries)) {
                    if ($null -ne $e -and ($e.PSObject.Properties.Name -contains 'path')) {
                        $res = Resolve-SkillsEntryPath -EntryPath ([string]$e.path)
                        if ($res -ine $expectedSkillsTarget) {
                            [void]$entriesList.Add($e)
                        }
                    }
                }
            }
        }
    }
    [void]$entriesList.Add([ordered]@{ path = $desiredEntryStr })
    $outManifest = [ordered]@{}
    if ($null -ne $inheritsVal) {
        $outManifest['inherits'] = $inheritsVal
    }
    $outManifest['entries'] = @($entriesList.ToArray())
    $jsonText = ($outManifest | ConvertTo-Json -Depth 6) + "`r`n"
    [IO.File]::WriteAllText($skillsJsonPath, $jsonText, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "[MANIFEST] $skillsJsonPath -> $desiredEntryStr"

    $ok = Invoke-Verify
    if (-not $ok) { exit 1 }
    exit 0
}

if ($Rollback) {
    if (-not (Test-Path -LiteralPath $BackupDir)) {
        throw "Backup directory not found: $BackupDir"
    }

    foreach ($rel in $ManagedRelPaths) {
        $linkPath = Join-Path $ConfigDir $rel
        $bakPath = Join-Path $BackupDir $rel

        if (Test-IsReparsePoint -Path $linkPath) {
            Remove-JunctionOnly -Path $linkPath
            Write-Host "[UNLINK] Removed junction $linkPath"
        } elseif (Test-Path -LiteralPath $linkPath) {
            Write-Host "[SKIP] $linkPath is already a real directory"
            continue
        }

        if (-not (Test-Path -LiteralPath $bakPath)) {
            throw "Missing backup source for $rel`: $bakPath"
        }
        $parent = Split-Path -Parent $linkPath
        if (-not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        Copy-Item -LiteralPath $bakPath -Destination $linkPath -Recurse -Force
        Write-Host "[RESTORE] $bakPath -> $linkPath"
    }

    foreach ($rel in $ManagedRelPaths) {
        $linkPath = Join-Path $ConfigDir $rel
        if (-not (Test-Path -LiteralPath $linkPath) -or (Test-IsReparsePoint -Path $linkPath)) {
            throw "Rollback verification failed for $linkPath"
        }
    }

    $skillsJsonPath = Join-Path $ConfigDir 'skills.json'
    $bakSkillsJson = Join-Path $BackupDir 'skills.json'
    $bakNoSkillsJsonSentinel = Join-Path $BackupDir 'skills.json.absent'
    if (Test-Path -LiteralPath $bakSkillsJson) {
        Copy-Item -LiteralPath $bakSkillsJson -Destination $skillsJsonPath -Force
        Write-Host "[RESTORE] $bakSkillsJson -> $skillsJsonPath"
    } elseif (Test-Path -LiteralPath $bakNoSkillsJsonSentinel) {
        if (Test-Path -LiteralPath $skillsJsonPath) {
            Remove-Item -LiteralPath $skillsJsonPath -Force
            Write-Host "[REMOVE] Removed $skillsJsonPath"
        }
    }

    Write-Host "[PASS] Rollback complete: all $($ManagedRelPaths.Count) config folders restored as real directories."
    exit 0
}
