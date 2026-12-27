# cp-devkit — Agent Playbook

`cp-devkit` is the canonical single source of truth for portable Antigravity customizations (`skills/`, `agents/`, `rules/`) and shared Cyberpunk 2077 (Patch 2.51) modding tooling across sibling workspaces (`cb2076`, `cb2078`, `cb2079`, `2076-chars`, `2076-voices`).

## Guardrails
- **PowerShell 5.1 & 7-bit ASCII**: All `tools/*.ps1` and `tools/*.psm1` files MUST be strictly 7-bit ASCII (zero bytes `> 0x7F`) and Windows PowerShell 5.1-compatible (`Set-StrictMode -Version Latest`, `$ErrorActionPreference = 'Stop'`, no PS 7+ syntax).
- **Per-Item Config Junctions**: Manage `%USERPROFILE%\.gemini\config\{rules,agents}` and ONLY our 6 managed subdirs under real directory `%USERPROFILE%\.gemini\config\skills\` via `tools/install_config_links.ps1`. Never junction `config\skills` as a whole and never touch `config\plugins`. Always remove junctions with `cmd /c rmdir` after confirming the `ReparsePoint` attribute (never `Remove-Item -Recurse`).
- **Standalone `2076-chars` Parity**: Whenever `skills/cp2077-blender-char/SKILL.md` changes, keep `../2076-chars/skills/cp2077-blender-char/SKILL.md` byte-identical (verified by `install_config_links.ps1 -VerifyOnly`).
- **Git Identity & Privacy**: Preserve `sha256` Git object format, commit as `Alan <6239170+flowac@users.noreply.github.com>`, and never commit local usernames, absolute `C:\Users\<name>\` paths, Steam userdata IDs, personal emails, or `.env*` files.
