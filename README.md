# cp-devkit — Cyberpunk 2077 Multi-Repo Devkit & Portable Agent Config

Single source of truth for portable Antigravity customizations (`skills/`, `agents/`, `rules/`) and shared Cyberpunk 2077 (Patch 2.51) modding infrastructure across sibling repositories (`cb2076`, `cb2078`, `cb2079`, `2076-chars`, `2076-voices`).

## Repository Layout

| Path | Purpose |
| --- | --- |
| `AGENTS.md` | Agent playbook and guardrails for maintaining `cp-devkit`. |
| `rules/AGENTS.md` | Global task routing rules for domain skills and `/pi` Swarm pipeline. |
| `agents/*.md` | Swarm stage agent role specs (`ingest`, `plan`, `red-team`, `author`, `verify`). |
| `skills/` | Managed Antigravity skills (`audio-engineering`, `cp2077-blender-car`, `cp2077-blender-char`, `git-identity-scrub`, `macos-disk-sweep`, `pi`). |
| `tools/install_config_links.ps1` | Installs, verifies, and rolls back per-item NTFS Directory Junctions from `%USERPROFILE%\.gemini\config` into `cp-devkit` (keeping `config\skills` a real directory and leaving `config\plugins` untouched). |

## Linking Antigravity Config (`tools/install_config_links.ps1`)

```powershell
# Back up existing config folders and install per-item junctions
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_config_links.ps1 -Install

# Verify all 8 junctions, all 18 managed files, and 2076-chars SKILL.md parity
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_config_links.ps1 -VerifyOnly

# Roll back junctions and restore pre-junction backup
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_config_links.ps1 -Rollback
```
