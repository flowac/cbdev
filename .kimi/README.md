# Parallel Kimi Code Domain Additions

This directory is canonical source for Kimi-specific CP2077 domain skills and domain routing rules. It lives beside, and never replaces, Antigravity's `skills/`, `agents/`, and `rules/`.

- Antigravity runtime: `~/.gemini/config`, managed by `tools/install_config_links.ps1`.
- Kimi domain runtime: `~/.kimi-code/skills` and a marked block in `~/.kimi-code/AGENTS.md`, managed by `tools/install_kimi_config.ps1`.
- Generic Kimi pipeline runtime: `pi` and `pi-*` agents from the sibling `../Kipe` project, also installed in `~/.kimi-code`.

The two runtimes can coexist in the same repositories. In `cb2079` or another CP2077 workspace, use only the paths belonging to your current runtime.

Install, verify, test offline, or roll back from the `cp-devkit` root:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_kimi_config.ps1 -Install
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_kimi_config.ps1 -VerifyOnly
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\test_kimi_config.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\install_kimi_config.ps1 -Rollback
```
