# Multi-Agent Host Timeshare Architecture (`cp_broker`)

Portable v2 specification for safely running multiple AI coding agents and human sessions on a single Windows workstation hosting **Cyberpunk 2077 (Patch 2.51)**, **Blender MCP**, **WolvenKit**, and local GPU/TTS workloads across all sibling repositories (`cp-devkit`, `cb2076`, `cb2078`, `cb2079`, `2076-chars`, `2076-voices`, and future projects).

Canonical tooling (`tools/cp_lock.ps1`, `tools/deploy_to_gamedir.ps1`, `tools/init_vanilla_cache.ps1`, `tools/test_cp_lock.ps1`, `tools/CpGitlCommon.psm1`) lives in `cp-devkit\tools\`. Mod repos (`cb2076`, `cb2078`, `cb2079`) ship thin, typed, zero-`Push-Location` forwarding shims in `tools\` resolving `..\..\cp-devkit\tools\` so callers can invoke `.\tools\cp_lock.ps1`, `.\tools\deploy_to_gamedir.ps1`, or `.\tools\init_vanilla_cache.ps1` locally with identical `workspace:<hash>` identity and repo-specific defaults, while GITL runners import `..\..\cp-devkit\tools\CpGitlCommon.psm1` for shared Win32 focus/Space/capture, broker state, and fail-closed `HUMAN_SAVE_GUARD` save-journal recovery primitives.

---

## 1. Resource Contention Tiers

| Tier | Resources | Sharing Policy |
| --- | --- | --- |
| **Tier A (Fully Parallel)** | Independent `git worktree` directories, offline REDscript `scc_lib.dll` compiles against `%LOCALAPPDATA%\cp_broker\vanilla_251_cache\`, CPU-only archive/JSON builders, static linters | Parallel across distinct worktrees (`workspace:<hash>` serializes only same-worktree mutations). |
| **Tier B (Serialized, Headless)** | `gpu_exclusive` (VRAM-heavy local inference / TTS / GPU renders), `wolvenkit_export`, `git_backup_mirror` | Strictly 1 active holder per resource via OS-kernel lock + FIFO queue. |
| **Tier C (Exclusive Interactive / Singleton)** | `desktop_ui` (foreground window / `SendInput` / screen capture), `blender_mcp` (localhost socket + viewport), `game_runtime` (`<GameDir>`, `<SavedGames>`, Steam 1091500, `Cyberpunk2077.exe`) | Strictly 1 active holder; protected by `HUMAN_PAUSE`, unmanaged-process detection, and pre-acquire reconciler. |

---

## 2. Global `%LOCALAPPDATA%\cp_broker\` Layout

```text
%LOCALAPPDATA%\cp_broker\
  HUMAN_PAUSE                           # P0 human-priority sentinel file (exit 20)
  locks\<resource>.lock                 # OS-kernel FileMode.OpenOrCreate + FileShare.None
  queue\<resource>\
    <utcTicks20>_<pid>_<creationTicks>_<guid8>.ticket
  holders\<resource>.json               # {profile, worktree, pid, creation_ticks, started_utc, cmd_summary}
  state\managed_game.json               # {pid, start_time_utc_ticks, start_time_utc, exe_path, run_id, last_alive_utc_ticks}
  state\human_activity.json             # schemaVersion: 1 Option 1 unmanaged game / cooldown state
  state\last_managed_exit.json          # schemaVersion: 1 last managed game exit & save settle ticks
  state\warm_gitl_session.json          # schemaVersion: 1 active single-lease warm GITL session state
  state\warm_ipc\req_*.json             # FIFO warm client requests (written only by -WarmSend/-StopWarm)
  state\warm_ipc\res_*.json             # FIFO warm server responses (written only by -WarmServe)
  saves\active_save_journal.json        # schemaVersion: 1 global crash-recovery journal (+ optional runMaxEndUtcTicks, stagedSlotDirs)
  saves\backups\<runId>.zip             # pre-run volatile save backup zip
  vanilla_251_cache\
    scc_lib.dll                         # immutable Patch 2.51 compiler DLL (read-only)
    final.redscripts.bk                 # immutable vanilla script bundle (read-only)
    version.json                        # pinned SHA-256 hashes + source_name metadata
    dep_scripts\                        # optional offline scc_lib dependency cache (seeded by opting-in mods)
      Codeware\                         # redscript-1.0.5-normalized Codeware 1.23.1 .reds (GetInnerNode shim)
      Audioware\                        # redscript-1.0.5-normalized Audioware 1.12.3 .reds (+ Event\ subfolder)
      dep_scripts_manifest.json         # pinned versions, DLL SHA-256 hashes & applied offline shims
```

Resource names containing colons (e.g. `workspace:<sha256_16>`) are sanitized to `workspace_<sha256_16>` on disk.

---

## 3. Canonical Global Lock Order (1..7) & Profiles

All multi-lock acquisitions MUST follow strict ascending global index order **hierarchically**: a caller only enqueues a ticket for resource `k` **after** holding `FileShare.None` locks on every required resource `< k`. This guarantees deadlock freedom without global coordinator processes.

| Index | Resource Key | Purpose |
| --- | --- | --- |
| `1` | `git_backup_mirror` | Serializes backup/mirror Git operations. |
| `2` | `workspace:<sha256_16>` | Serializes builds/edits within a single worktree path. |
| `3` | `desktop_ui` | Exclusive desktop focus, cursor/keyboard input, and screen capture. |
| `4` | `blender_mcp` | Exclusive Blender GUI / MCP socket ownership. |
| `5` | `game_runtime` | Exclusive `<GameDir>`, `<SavedGames>`, and `Cyberpunk2077.exe` execution. |
| `6` | `gpu_exclusive` | Exclusive GPU VRAM budget (`nvidia-smi` gated). |
| `7` | `wolvenkit_export` | Exclusive WolvenKit export/import workspace lock. |

### Built-In Lock Profiles (`-LockProfile`)

| Profile | Acquired Locks | Default `-MinVramMiB` |
| --- | --- | --- |
| `offline_verify` | `[2]` | `0` |
| `archive_build` | `[2]` | `0` |
| `blender_headless_cpu` | `[2]` | `0` |
| `wkit_export_import` | `[2, 7]` | `0` |
| `tts_gpu_gen` | `[2, 6]` | `4000` |
| `blender_mcp_session` | `[2, 3, 4, 6]` | `1500` |
| `gitl_live_test` | `[2, 3, 5, 6]` | `4500` |
| `git_backup` | `[1, 2]` | `0` |

---

## 4. OS-Kernel Locking, PID-Reuse Safety & Job Objects

1. **Zero-Stale-Lock Kernel Guarantee**: Locks are held via `[IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')`. If a holder crashes or is terminated with `TerminateProcess`, the Windows kernel automatically closes the file handle and releases the lock.
2. **PID-Reuse-Safe Ticket Pruning**: Each queue ticket embeds the waiter's `(pid, creation_ticks)` from Win32 `GetProcessTimes`. Before assuming an earlier ticket is dead, waiters call `OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION = 0x1000, false, pid)`:
   - `ERROR_ACCESS_DENIED (5)` means the process is **alive** (never pruned).
   - `ERROR_INVALID_PARAMETER (87)` means the process is dead (pruned).
   - A valid handle with `GetExitCodeProcess != 259 (STILL_ACTIVE)` or mismatched `CreationTime` ticks is dead/reused (pruned).
3. **Win32 Job Object (`KILL_ON_JOB_CLOSE`)**: `cp_lock.ps1 run` launches payloads via `CreateProcessW(..., CREATE_SUSPENDED)` with `STARTF_USESTDHANDLES` (preserving redirected stdout/stderr pipes) and MSVCRT-quoted `StringBuilder` command lines, assigns the process to an unnamed Job Object with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`, and resumes it. If `-MaxRunSeconds` expires or `cp_lock.ps1` exits, the entire child/grandchild process tree is terminated deterministically before locks are released.
4. **Self-Deadlock Guard (`CP_LOCK_HELD_RESOURCES`) & Timeout Propagation (`CP_LOCK_MAX_RUN_SECONDS`)**: `run` exports its held resource keys (`CP_LOCK_HELD_RESOURCES`), broker root (`CP_LOCK_BROKER_ROOT`), and `-MaxRunSeconds` (`CP_LOCK_MAX_RUN_SECONDS` when `> 0`) to child processes. Nested `cp_lock.ps1 run` invocations skip already-held resources and exit `2` if they attempt to acquire any lock outside the parent lease.

---

## 4.5. Option 1 Zero-Daemon Direct-Launch Autodetect & 30s Post-Exit Cooldown

Humans can launch `Cyberpunk2077.exe` directly (zero `REDlauncher` dependency and zero background daemon required). Any `cp_lock.ps1` profile touching `game_runtime`, `desktop_ui`, OR `gpu_exclusive` (`gitl_live_test`, `blender_mcp_session`, `tts_gpu_gen`) enforces `Test-HumanGameActivity` at **three** points — pre-queue (before creating a `.ticket`), inside every FIFO spin-loop iteration (immediately cleaning its ticket and exiting `21` if the human launches mid-wait), and inside `Invoke-PreAcquireReconcile` (never bypassed by `-Skip Reconcile`):

1. **Live Unmanaged Process Check (Exit `21`)**: Any running `Cyberpunk2077` process whose `(pid, creation_ticks)` does not match valid `state\managed_game.json` is human-owned. The broker atomically records `state\human_activity.json` (`last_source = "process"`, `cooldown_until_utc_ticks = now + CooldownSeconds`, default `30s`) and exits `21` without interfering.
2. **Recorded Post-Exit Cooldown (Exit `21`)**: If `state\human_activity.json` has `cooldown_until_utc_ticks > now`, the broker exits `21` so Steam Cloud sync finishes cleanly after the human exits.
3. **Zero-Daemon Fallback (Exit `21`)**: Catches unobserved human play that ended `< CooldownSeconds` ago by scanning non-staged `<SavedGames>` entries (excluding `^ManualSave-9\d\d$`, checking newest inner file mtime + `user.gls*`) and `Steam\userdata\<id>\1091500\remotecache.vdf`. Step 3 is skipped while a verified managed game process is running, and when `0` processes are running (including immediately after a crash or `TerminateJobObject`), writes within `Max(managedSettleTicks, managedGame.last_alive_utc_ticks) + 5s` are attributed to the managed run (preventing post-crash self-poisoning). All teardown paths write `last_managed_exit.json` **before** deleting `managed_game.json` so queued waiters never observe an attribution gap.
4. **CPU-Only Parallelism**: Profiles `offline_verify`, `archive_build`, `blender_headless_cpu`, `wkit_export_import`, and `git_backup` bypass human-game/cooldown blocking and run unimpeded.
5. **Status Surfacing**: `cp_lock.ps1 status [-Json]` exposes `unmanaged_game_running`, `unmanaged_game_pids`, `human_cooldown_active`, `human_cooldown_remaining_sec`, and `human_activity`, and remains strictly side-effect-free when no unmanaged game is active.

---

## 5. Pre-Acquire Reconciler & Safety Gates

Executed after acquiring the required locks and before running/holding the workload:

1. **`HUMAN_PAUSE` (Exit `20`)**: Checked before and during queue wait and before payload launch.
2. **Option 1 Human-Game & Cooldown Safety (`game_runtime`, `desktop_ui`, `gpu_exclusive`, Exit `21`)**:
   - Checked pre-queue, in every FIFO spin-loop poll, and inside `Invoke-PreAcquireReconcile` (never bypassed by `-Skip Reconcile`).
   - Any running `Cyberpunk2077` process NOT matching `%LOCALAPPDATA%\cp_broker\state\managed_game.json` `(pid, start_time_utc_ticks)` is treated as human-owned -> records `human_activity.json` and exits `21` without touching it.
   - For `game_runtime` only, a matched orphaned managed process is terminated strictly by `(pid, start_time_utc_ticks)` (along with `REDEngineErrorReporter`/`CrashReporter` when targeting `Cyberpunk2077`), awaited, cleared from `managed_game.json`, and recorded in `state\last_managed_exit.json`.
3. **Fail-Closed Global Save-Journal Replay, Human-Save Guard & Backup Rotation (`game_runtime`, 0 running game procs, Exit `23` on validation failure)**:
   - When `-SavedGamesDir` is omitted/blank, `cp_lock.ps1` resolves `%USERPROFILE%\Saved Games\CD Projekt Red\Cyberpunk 2077` if it exists (never overriding an explicit non-empty value); if still blank or mismatched against `active_save_journal.json`, replay fails closed exit `23` without mutating saves.
   - Validates `schemaVersion == 1`, exact normalized `savedGamesDir` match, and `stagedSlotDir` direct-child `^ManualSave-9\d\d$` match.
   - **Human-Save Guard (`HUMAN_SAVE_GUARD`, Exit `23`)**: On unwitnessed orphaned journal replay, refuses volatile save deletion and backup-zip overwrite (leaving human saves, `backupZipPath`, and `active_save_journal.json` untouched) if: (a) `human_activity.json` has `last_seen_unmanaged_utc_ticks >= runStartUtcTicks`, (b) any non-staged non-volatile save (e.g. `ManualSave-0..899`) has an inner file/dir modified `> runStartUtcTicks`, (c) `runMaxEndUtcTicks > 0` and any volatile save has an inner file/dir modified `> runMaxEndUtcTicks`, or (d) `last_managed_exit.json` matches `journal.runId` and any volatile save was modified `> exit_utc_ticks + 5s`.
   - Extracts `backupZipPath` into a unique temp directory and validates zip-slip safety + non-empty entries **before** deleting any file in `<SavedGames>`.
   - Removes post-run volatile saves matching `^(AutoSave|QuickSave|PointOfNoReturnSave|EndGameSave)-\d+$` (excluding `preExistingVolatileSaves`, comparing newest inner file mtime), deletes `stagedSlotDir` plus any strict-child `^ManualSave-9\d\d$` entry in optional additive `stagedSlotDirs`, restores the verified backup, deletes `active_save_journal.json`, updates `last_managed_exit.json` (`saves_settled_utc_ticks`), and rotates `<BrokerRoot>\saves\backups\*.zip` non-recursively to keep the newest `-KeepBackupZips` (default `8`) while protecting any zip referenced by an active journal.
   - When `0` game processes are running and no live `warm_gitl_session.json` server is active, cleans stale `warm_gitl_session.json` / `warm_ipc\*.json`, purges leftover `<GameDir>\bin\x64\plugins\cyber_engine_tweaks\mods\Edgerunners207*Dev` and `_cpdevkit_introskip_cetstash_*` directories (preserving non-Edgerunners CET mods), and cleans stale `gitl_{cmd,result,req,res,screenshot_req,screenshot_ack,input_req,input_ack}.json` in any custom non-`Edgerunners207*Dev` `-CetHarnessDir`.
4. **Steam Conflict / Update Dialog Check (`game_runtime`, Exit `23`)**: `EnumWindows` scans visible top-level windows for Steam Cloud Sync Conflict or Steam Update dialogs (relevant whenever `Steam\userdata\<id>\1091500\remotecache.vdf` is present).
5. **Patch 2.51 Version Check (`game_runtime`, Exit `23`)**: When `-GameDir` is omitted/blank, `cp_lock.ps1` resolves `$env:CP2077_DIR` or the default Steam install path if present (failing closed exit `23` if still missing), then compares `<GameDir>\bin\x64\Cyberpunk2077.exe` SHA-256 against `vanilla_251_cache\version.json`.
6. **Desktop Probe (`desktop_ui`, Exit `23`)**: `SetProcessDPIAware()`, `OpenInputDesktop` + `CloseDesktop`, `GetForegroundWindow()`, and an 8x8 pixel `CopyFromScreen` non-black probe (any R/G/B >= 10). For profiles that also hold `game_runtime` (`gitl_live_test`), this probe first runs `Test-CpForegroundUipiBlocked -ConfirmRetryMs 100` (`CpGitlCommon.psm1`) and fails fast (exit `23`, `UIPI_FOREGROUND_BLOCKED`) if a foreign foreground window is UIPI-elevated above the caller.
7. **VRAM Probe (`gpu_exclusive`, Exit `23`)**: Queries `nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits` and verifies free VRAM >= `-MinVramMiB`.

---

## 6. Immutable Patch 2.51 Vanilla Cache (`tools/init_vanilla_cache.ps1`)

- Offline verification compiles REDscript against `%LOCALAPPDATA%\cp_broker\vanilla_251_cache\` (`scc_lib.dll`, `final.redscripts.bk`, `version.json`).
- Because REDscript 1.0.5 writes compiled output to `final.redscripts.modded` + `final.redscripts.ts` (and may not create `final.redscripts.bk`), `init_vanilla_cache.ps1` prefers `r6\cache\final.redscripts.bk` when present and otherwise accepts `r6\cache\final.redscripts` **only** when its SHA-256 matches the pinned vanilla 2.51 hash (never copying `.modded` or `.ts`).
- Cached binaries are stored read-only and recorded with `source_name` and SHA-256 digests in `version.json`. Re-initialization clears read-only attributes cleanly before atomic replacement.
- **Optional `dep_scripts\` Offline Dependency Cache (`Codeware`, `Audioware`, `dep_scripts_manifest.json`):** Opting-in mods that depend on Codeware `1.23.1` + Audioware `1.12.3` (e.g. `cb2079`, via `tools/sync_dep_scripts.ps1`) atomically seed `vanilla_251_cache\dep_scripts\{Codeware,Audioware,dep_scripts_manifest.json}` from pinned release extracts, applying REDscript `1.0.5` normalizations (`Codeware.Global.reds:42198` `GetInnerNode` return type and `Callback.reds:10` / `Codeware.reds:62` array-literal locals) strictly to the staged copies while leaving pristine zips/extracts untouched. Offline verifiers that depend on Codeware/Audioware copy `dep_scripts\` recursively (preserving `Audioware\Event\`) into their isolated temp `scc_lib.dll` compile workspace and fail closed if the cache is absent; zero-dep mods (`cb2076`/`cb2078`) never require `dep_scripts\`.

---

## 7. Guarded Game-Directory Deployment (`tools/deploy_to_gamedir.ps1`)

- Validates `-ModFolderName`, `-CetModName`, and `-ArchivePrefix` strictly against `^[A-Za-z0-9_]+$` and verifies all mirror destinations lie strictly under `<GameDir>\r6\scripts\`, `<GameDir>\r6\tweaks\`, `<GameDir>\r6\audioware\`, or `<GameDir>\bin\x64\plugins\cyber_engine_tweaks\mods\`.
- Enforces broker pre-deploy guards (honoring `-BrokerRoot` / `$env:CP_LOCK_BROKER_ROOT` / `%LOCALAPPDATA%\cp_broker`, `-SavedGamesDir`, `-CooldownSeconds 30`): blocks on `HUMAN_PAUSE` (exit `20`), blocks while `$GameProcessName` is running (exit `21`, updating `human_activity.json` if unmanaged), and blocks during active post-exit human cooldown or unobserved recent non-staged save writes outside `last_managed_exit.json` settle window (exit `21`).
- Computes a deterministic `content_sha256` across the mod payload (including `r6\audioware\<ModFolderName>` when present) and skips all I/O (`DEPLOY_SKIPPED`) only when the per-mod marker `<GameDir>\.cp_deployed_marker_<ModFolderName>.json` matches (`content_sha256`, `mod_folder_name`, `archive_prefix`, `cet_mod_name`, `include_cet_dev_harness`) **and** every expected destination directory, mirror file count, file length, and SHA-256 actually exists on disk (unless `-Force`).
- Uses `robocopy /MIR` on mod script, tweak, and optional `r6\audioware\<ModFolderName>` subfolders (when `<SourceDir>\r6\audioware\<ModFolderName>` is absent, e.g. zero-Audioware `cb2076`/`cb2078`, the `r6\audioware\` mirror is a strict no-op with zero directory creation and zero `content_sha256` impact; on `-Uninstall`, `Remove-DirectorySafe` removes `<GameDir>\r6\audioware\<ModFolderName>` after `Assert-StrictChildDir` + ReparsePoint checks) and SHA-256-diffed atomic `[IO.File]::Replace` on allowlisted `<ArchivePrefix>*.archive` and `<ArchivePrefix>*.xl` files, cleaning stale `<ArchivePrefix>*.archive` and `<ArchivePrefix>*.xl` files without touching other mods. By default (`-IncludeCetDevHarness` omitted), leaves **zero** `Edgerunners207*Dev` directories in `<GameDir>` (purging any stale ones); pass `-IncludeCetDevHarness` to stage only the active `<CetModName>` (`init.lua` + `scenarios.lua` + submodules) exclusively while purging sibling `Edgerunners207*Dev` dirs.
- Guards against incompatible mod installs (`-IncompatibleModNames`, e.g. `Edgerunners2079`) before skip/dry-run handling: emits `INCOMPATIBLE_MOD_WARNING` on stderr whenever incompatible script/tweak/CET/archive/`.xl`/marker artifacts exist in `<GameDir>`, and removes them (including the entire `*Dev` dir) only when `-RemoveIncompatibleMods` is explicitly passed without `-DryRun` (logging `INCOMPATIBLE_MOD_REMOVED` after strict child-path validation). **Note:** `-RemoveIncompatibleMods` currently inspects/removes `r6\scripts\<incompat>`, `r6\tweaks\<incompat>`, CET `<incompat>Dev`, `<incompat>*.archive`/`.xl`, and `.cp_deployed_marker_<incompat>.json`, and does **not** currently remove `r6\audioware\<incompatMod>` (only `-Uninstall` cleans `<ModFolderName>`'s `r6\audioware\` directory).

---

## 8. Single-Lease Warm GITL Sessions, Exclusive `*Dev` Lifecycle & `test_results` Pruning

- **Warm Keep-Alive (`-WarmServe` / `-WarmSend [-ReloadSave]` / `-WarmStatus` / `-StopWarm`)**:
  - For fast inner-loop scenario/Lua iteration (`~2-8s` per batch vs cold boot), launch one warm session inside a single outer `cp_lock.ps1 run -LockProfile gitl_live_test -MaxRunSeconds 900` lease (`-WarmServe [-IdleTimeoutSec 600] [-SaveFixture <Name>]`). `-WarmServe` reserves a `75s` graceful teardown margin before lease expiry and polls `HUMAN_PAUSE` every `<= 1.0s` (exiting `20` on trigger).
  - `-WarmStatus` reads `state\warm_gitl_session.json` locally (`0` IPC). `-WarmSend [-ReloadSave]` and `-StopWarm` write only `state\warm_ipc\req_*.json` and await `res_*.json`; only `-WarmServe` inside the lease touches `<GameDir>` or `<SavedGames>`.
  - **Synchronous `-StopWarm` Teardown Barrier**: `Send-CpWarmRequest -Action 'stop'` does NOT return immediately upon receiving `res_<reqId>.json` or seeing `!isLive`. It polls within its wait budget until (1) `serverPid` has exited, (2) `gamePid` has exited, (3) `warm_gitl_session.json` is removed/unowned, and (4) `active_save_journal.json` is absent or unowned by this warm session (failing closed exit `23` if both processes exited and an owned journal remains after a 1.5s settle check). `-WarmServe`'s `finally` teardown executes in strict order: `exit_game` -> `WaitForExit` -> `Stop-CpManagedCyberpunkProcess` (which re-checks exact process liveness and preserves `managed_game.json` if still alive) -> `last_managed_exit.json` before `managed_game.json` deletion -> `Invoke-CpSaveJournalRecovery` (surfacing failures as exit `23`) -> backup prune + `Edgerunners207*Dev` purge -> report + `test_results` prune -> **last**, `Clear-CpWarmIpcDir` and `Remove-CpWarmSessionRecord`. Immediately-chained `cp_lock.ps1` calls therefore never race warm teardown or trigger false `human_activity.json` / `HUMAN_SAVE_GUARD` exit `23`.
  - Warm results are tagged `"mode": "warm"` in `report.json` / `summary.json`. Binary changes (`.reds`/`.yaml`/`.archive`) require `-StopWarm`, `deploy_to_gamedir.ps1`, then a fresh `-WarmServe` or cold run. Final sign-off (`TEST_MATRIX.md` / `run_targeted_tests.ps1`) always requires a cold one-shot `-LaunchGame -ExitAfterRun` run.
  - Because REDengine 2.51 caches `<SavedGames>` directories at boot, `-WarmServe` pre-stages repo fixtures (`tools\test_saves\*`) into distinct unused `ManualSave-9xx` slots before launching `Cyberpunk2077.exe` and records all of them in `active_save_journal.json`'s additive `stagedSlotDirs` (never mutating a slot in place). Both `-ReloadSave` and cross-fixture `-WarmSend -SaveFixture` switches perform zero disk I/O and dispatch `load_save` directly against the boot-indexed slot; teardown/reconcile cleans every slot in `stagedSlotDirs`.
- **Exclusive `Edgerunners207*Dev` Staging & Teardown (`Sync-CpExclusiveCetHarness` / `Remove-CpAllDevCetHarnesses`)**:
  - `-LaunchGame` and `-WarmServe` stage `init.lua` + `scenarios.lua` strictly from the active worktree's `tools\cet_dev_harness\` and purge sibling `Edgerunners207*Dev` + `_cpdevkit_introskip_cetstash_*` folders.
  - Teardown archives `*.log` + `live_debug.txt` into the run's `test_results\<runId>\` dir and removes all `Edgerunners207*Dev` dirs after `WaitForExit` (`cp_lock.ps1` reconcile serves as crash backstop).
- **Retention Pruning (`Invoke-CpPruneTestResults`)**:
  - Runs at one-shot and warm-session teardown (never mid-session per batch), keeping the newest `10` timestamped direct-child run directories (`^20\d{6}_\d{6}(?:_[A-Za-z0-9]+)*$`, sorted by `CreationTimeUtc` desc) plus `-ProtectDirs`, skipping `ReparsePoint`s and preserving root files.
