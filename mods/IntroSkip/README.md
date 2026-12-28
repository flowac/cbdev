# CpDevkitIntroSkip - Standalone Zero-Dep Intro & Startup Popup Skip (Patch 2.51)

Standalone, zero-extra-dependency Cyberpunk 2077 (Patch 2.51) mod that skips:
- All **29** strictly one-shot cold-boot intro videos (4 company bumpers, main intro, all 19 epilepsy warning locales, post-splash broadcast, 4 logo splashscreens)
- Save-load recap videos AND the post-load `"PRESS SPACE TO CONTINUE"` prompt on `CONTINUE` and `LOAD GAME` (clears initial loading screen IDs via `SetNextInitialLoadingScreen(0ul)`, suppresses `LoadBackgroundWidget` recap preloads in `OnSaveMetadataReady`, guards `OnAnimReadyForLoadingSkipEvent` against double-fire, and switches save loads to the clean Fast Travel loading screen via `inkSetNextLoadingScreenEvent` / `inkLoadingScreenType.FastTravel` -> zero recap video, zero loading-icon flicker, zero Space prompt)
- The Engagement Screen ("Press Space / Breaching") UI bypass
- Automatic startup-only popups (EULA, Pitch, Telemetry, Patch Notes notification, GOG/MYREWARDS auto-open, Emporium one-time popup, Modio startup outdated-mods / terms prompts, non-forced Expansion popup)

## Explicitly Preserved
- Main menu animated background & alpha layers (`main_menu_splash_screen-alpha.bk2`, `main_menu_splash_screen-solid.bk2`, `cp_bg_alpha_faded.bk2`)
- All looping loading screens (`standard_loading_screen.bk2`, `splash_logo.bk2`, `loading_screen_03..13*.bk2`) so the top-right loading/saving spinner never flickers at 30 Hz
- In-world TV bumpers and Phantom Liberty `ep1\movies\*`
- All manual user popup clicks: GOG/MYREWARDS button, game version / patch notes button, Emporium features button, expansion banner click, and save-load Modio update prompts (`bIsForLoadingASave == true`)
- Vanilla `UpdateLaunchCounter()` and `OnCloseInitializeUserScreen()` lifecycle

## Dependencies, Launch Options & Compatibility
- **Required**: `REDscript 1.0.5+` (zero `Codeware`, `ArchiveXL`, `TweakXL`, or `CET` dependency)
- **Steam / GOG Launch Options (Required for zero-Space cold boot)**:
  ```text
  --launcher-skip -skipStartScreen
  ```
  `--launcher-skip` bypasses REDlauncher. `-skipStartScreen` is **required** to bypass C++'s internal cold-boot Engagement gate (without `-skipStartScreen`, REDengine C++ blocks Main Menu input until Space is pressed). Once at the Main Menu, `CpDevkitIntroSkip` suppresses all 29 boot videos, suppresses all startup popups, and auto-skips save-load recaps & `"PRESS SPACE TO CONTINUE"` on `CONTINUE` and `LOAD GAME` with zero Space presses.
- **Co-install safe**: Isolated to `r6/scripts/CpDevkitIntroSkip/` and `archive/pc/mod/CpDevkit_IntroSkip.archive`; co-installs cleanly alongside `Edgerunners2076`, `Edgerunners2078`, and `Edgerunners2079`.

## Build, Install & Uninstall

```powershell
# 1. Build CpDevkit_IntroSkip.archive from vanilla dummy_720x405.bk2 (364 B 1-frame KB2j, 29 one-shot boot paths + SHA-256 round-trip check)
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\tools\build_intro_skip.ps1 -GameDir "<GameDir>"

# 2. Preview install (dry run)
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\tools\install_intro_skip.ps1 -GameDir "<GameDir>" -DryRun

# 3. Install into <GameDir> (atomic SHA-256 sync + per-mod marker + Option 1 human-activity guards)
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\tools\install_intro_skip.ps1 -GameDir "<GameDir>"

# 4. Uninstall cleanly without touching any other mods
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\tools\install_intro_skip.ps1 -GameDir "<GameDir>" -Uninstall
```

## Live Cold-Boot + CONTINUE Verification

Run under `tools\cp_lock.ps1` (`gitl_live_test` profile) to test a continuous `--launcher-skip -skipStartScreen` -> Main Menu -> `CONTINUE` -> real loading screen (with 3-frame `load_burst_1..3.png` capture) -> live 3D gameplay session with zero Space presses:

```powershell
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\tools\cp_lock.ps1 run `
  -LockProfile gitl_live_test -Worktree "<Worktree>" -GameDir "<GameDir>" -SavedGamesDir "<SavedGames>" `
  -AcquireTimeoutSeconds 600 -MaxRunSeconds 900 `
  -Command powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\tools\verify_intro_skip_live.ps1 -GameDir "<GameDir>"
```
