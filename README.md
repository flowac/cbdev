# cp-devkit — Cyberpunk 2077 Multi-Repo Devkit & Portable Agent Config

Single source of truth for portable Antigravity customizations (`skills/`, `agents/`, `rules/`), parallel Kimi Code domain additions (`.kimi/`), and shared Cyberpunk 2077 (Patch 2.51) modding infrastructure across sibling repositories (`cb2076`, `cb2078`, `cb2079`, `2076-chars`, `2076-voices`). Antigravity and Kimi installations coexist and use separate runtime directories.

## Repository Layout

| Path | Purpose |
| --- | --- |
| `AGENTS.md` | Agent playbook and guardrails for maintaining `cp-devkit`. |
| `rules/AGENTS.md` | Global task routing rules for domain skills and `/pi` Swarm pipeline. |
| `agents/*.md` | Antigravity Swarm stage agent role specs (`ingest`, `plan`, `red-team`, `author`, `verify`). |
| `.kimi/` | Canonical Kimi-only domain skill copies and mergeable domain rules; installed separately into `~/.kimi-code`. The generic Kimi `pi-*` pipeline comes from `../Kipe/`. |
| `skills/` | Managed Antigravity skills (`audio-engineering`, `cp2077-blender-car`, `cp2077-blender-char`, `git-identity-scrub`, `macos-disk-sweep`, `pi`). |
| `docs/TIMESHARE_ARCHITECTURE.md` | OS-kernel multi-agent host timeshare & resource-broker specification (`%LOCALAPPDATA%\cp_broker`). |
| `docs/REDENGINE_251_QUIRKS.md` | Reusable Cyberpunk 2077 Patch 2.51 REDscript, UI/HUD, thread-safety, ArchiveXL, WolvenKit, rigging, audio, and CET engineering reference. |
| `docs/VEHICLE_251_QUIRKS.md` | Companion Patch 2.51 vehicle drivetrain, wheel/tire/spinner CR2W & TweakXL schemas, pursuit/roadblock/time-dilation, and 256-component `VehicleObject` limit reference. |
| `tools/cp_lock.ps1` | Canonical OS-kernel (`FileShare.None` + Win32 Job Object) FIFO lock broker, Option 1 autodetect + 30s cooldown, pre-acquire reconciler, and lease runner. |
| `tools/deploy_to_gamedir.ps1` | Canonical unified content-hashed mod deployment helper (`-Uninstall`, `-IncompatibleModNames`, `-RemoveIncompatibleMods`, Option 1 guards, per-mod markers). |
| `tools/init_vanilla_cache.ps1` | Populates and verifies the immutable `%LOCALAPPDATA%\cp_broker\vanilla_251_cache` for offline REDscript compilation. |
| `tools/test_cp_lock.ps1` | Self-contained, sandboxed offline test suite for `cp_lock.ps1`, `deploy_to_gamedir.ps1`, `init_vanilla_cache.ps1`, and sibling repo shims. |
| `tools/CpGitlCommon.psm1` | Shared PS 5.1 GITL helper module (`CpGitlNativeV1` Win32 focus/Space/capture, broker paths, atomic JSON, managed-game records, hang check, fail-closed `HUMAN_SAVE_GUARD` save-journal recovery, backup pruning). |
| `tools/install_config_links.ps1` | Installs, verifies, and rolls back per-item NTFS Directory Junctions + `skills.json` discovery manifest from `%USERPROFILE%\.gemini\config` into `cp-devkit` (keeping `config\skills` a real directory and leaving `config\plugins` untouched). |
| `mods/IntroSkip/` | Standalone zero-dep Patch 2.51 intro, engagement, loading-prompt, and startup-only popup skip mod (`CpDevkitIntroSkip.reds` + `CpDevkit_IntroSkip.archive`). |
| `tools/build_intro_skip.ps1` | Builds `mods/IntroSkip/archive/pc/mod/CpDevkit_IntroSkip.archive` (29 strictly one-shot boot video overrides from a deterministic 364 B 1-frame `KB2j` sliced from vanilla `dummy_720x405.bk2`) with round-trip SHA-256 verification. |
| `tools/install_intro_skip.ps1` | Thin typed wrapper around `tools/deploy_to_gamedir.ps1` to install or `-Uninstall` `CpDevkitIntroSkip` safely with Option 1 human-activity guards. |
| `tools/verify_intro_skip_live.ps1` | Live cold-boot (`--launcher-skip` only, zero Space presses) and save-load GITL verification helper for `CpDevkitIntroSkip`. |

## Linking Antigravity Config (`tools/install_config_links.ps1`)

```powershell
# Back up existing config folders and install per-item junctions
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_config_links.ps1 -Install

# Verify all 8 junctions, all 18+ managed files, 2076-chars SKILL.md parity, ../Pipe-master 2-way parity, and /pi generic-boundary scan
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_config_links.ps1 -VerifyOnly

# Roll back junctions and restore pre-junction backup
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_config_links.ps1 -Rollback
```

## Parallel Kimi Code Layout (`~/.kimi-code`)

Kimi and Antigravity run side by side:

- Antigravity reads `~/.gemini/config` and the existing `skills/`, `agents/`, and `rules/` junctions.
- Kimi reads `~/.kimi-code`. Its generic `pi` pipeline and `pi-*` roles are installed from `../Kipe/`; this repo's `.kimi/` supplies only `cp2077-blender-car`, `cp2077-blender-char`, and the domain-rules block.
- `tools/install_kimi_config.ps1` copies skills, preserves unrelated skills and the generic `../Kipe` header in `~/.kimi-code/AGENTS.md` (merging only its marked block), and never writes to `.gemini`. Install `../Kipe` (`tools/install_kipe.ps1 -Install`) and this domain layer in either order; each preserves the other's `AGENTS.md` section.
- **Canonical skill drift guard:** `-VerifyOnly` (and pre-install checks on `-Install`) requires each `.kimi/skills/<name>/SKILL.md` to match canonical `skills/<name>/SKILL.md` after stripping its single `> **Kimi runtime notes:**` block and normalizing `read_file` -> `Read` and `@verify` -> `pi-verify`. `tools/test_kimi_config.ps1` includes negative drift tests on a temp fixture copy.
- **Kimi `pi` flow:** Fresh per-item `pi-author` workers implement `F1..Fn` items, self-test atomic `Accept` probes, and self-check contact sheets first; `pi-verify` runs once all items are `DONE` as the final sign-off gate (`Gate` checks, final sign-off suite, test-diff audit, adversarial visual QA, and re-gates of failed/affected items plus invalidated sign-off scenarios while carrying forward unaffected passes).

```powershell
# Install and verify Kimi domain skills and managed rules
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_kimi_config.ps1 -Install
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_kimi_config.ps1 -VerifyOnly

# Offline install/idempotence/preservation/rollback tests under %TEMP%
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\test_kimi_config.ps1

# Roll back only what the Kimi installer originally backed up
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_kimi_config.ps1 -Rollback
```

After installation, start a new Kimi session or run `/reload`, then use `/skill:cp2077-blender-car`, `/skill:cp2077-blender-char`, and `/skill:pi`.
