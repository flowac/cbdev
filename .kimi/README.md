# Parallel Kimi Code Domain Additions

This directory is canonical source for Kimi-specific CP2077 domain skills and domain routing rules. It lives beside, and never replaces, Antigravity's `skills/`, `agents/`, and `rules/`.

- Antigravity runtime: `~/.gemini/config`, managed by `tools/install_config_links.ps1`.
- Kimi domain runtime: `~/.kimi-code/skills` and a marked block in `~/.kimi-code/AGENTS.md`, managed by `tools/install_kimi_config.ps1`.
- Generic Kimi pipeline runtime: `pi` and `pi-*` agents from the sibling `../Kipe` project (`../Kipe/tools/install_kipe.ps1`), also installed in `~/.kimi-code`. Both installers preserve the other's `AGENTS.md` section, so either install order works.

The two runtimes can coexist in the same repositories. In `cb2079` or another CP2077 workspace, use only the paths belonging to your current runtime.

## Canonical skill parity and Kimi flow

- **Parity rule:** Each `.kimi/skills/<name>/SKILL.md` must match canonical `skills/<name>/SKILL.md` once its single `> **Kimi runtime notes:**` blockquote block is stripped and canonical `read_file` -> `Read` and `@verify` -> `pi-verify` tokens are normalized. Edit canonical `skills/` and mirror substantive changes into `.kimi/skills/` in the same change so `install_kimi_config.ps1` does not report canonical skill drift. (This directory never writes to canonical `skills/` itself.)
- **Kimi `pi` roles:** Fresh `pi-author` workers (one per `F<n>` checklist item, or 1-item compact contract on `well-scoped`) self-test atomic `Accept` probes via `Bash` and self-check contact sheets first (`Read`). Once every item is `DONE`, `pi-verify` is the final sign-off gate (`Gate` checks, final sign-off suite, test-diff audit, and adversarial visual QA) with failed-only rework and re-gating.

Install, verify, test offline, or roll back from the `cp-devkit` root:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_kimi_config.ps1 -Install
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_kimi_config.ps1 -VerifyOnly
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\test_kimi_config.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_kimi_config.ps1 -Rollback
```
