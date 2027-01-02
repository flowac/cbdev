# Cyberpunk 2077 (Patch 2.51) - REDengine Engineering Quirks & Reference

Reusable Cyberpunk 2077 Patch 2.51 engineering reference covering REDscript 1.0.5, UI/HUD layering, thread safety, physics raycasts, NPC/combat/AV/crowd lifecycles, ArchiveXL 1.29.0, WolvenKit CR2W tooling, rigging/workspots, Wwise audio buses, opt-in Codeware 1.23.1 + Audioware 1.12.3 integration, and dev-only CET 1.39 harness rules.

---

## 1. Vanilla 2.51 Source & Archive Layout

| Path | Contents & Modding Relevance |
| --- | --- |
| `<GameDir>/archive/pc/content/basegame_3_nightcity.archive` | Compiled Night City world data, including `base\worlds\03_night_city\_compiled\default\03_night_city.poimappins` (and `03_night_city.mappins`) plus `.streamingsector` files. **Note:** `.poimappins` lives here, NOT in `basegame_4_gamedata.archive`. |
| `<GameDir>/archive/pc/content/basegame_4_gamedata.archive` | `base\journal\cooked_journal.journal` (all vanilla quest/POI/contact journal paths), `.questphase`, `.community`, NCPD hustle definitions, and workspot assets. |
| `<GameDir>/archive/pc/ep1/ep1_2_gamedata.archive` | Phantom Liberty gameplay data (does not contain `.poimappins` or `cooked_journal.journal`). |
| `<GameDir>/tools/redmod/scripts/` | Official 2.51 REDscript `.script` sources - authoritative class and method signatures. |
| `<GameDir>/tools/redmod/tweaks/{base,ep1}/gameplay/static_data/database/` | Base-game and EP1 `.tweak` records (note the vanilla filename typo `prevenetion_system.tweak`). |

### REDscript 1.0.5 Cache Layout
- REDscript 1.0.5 writes compiled output to `<GameDir>/r6/cache/final.redscripts.modded` + `final.redscripts.ts` rather than always creating a `final.redscripts.bk` backup file.
- An unmodified `<GameDir>/r6/cache/final.redscripts` (matching the vanilla 2.51 SHA-256) is the authoritative vanilla script bundle when `.bk` is absent. Never treat `.modded` as a vanilla cache input.

---

## 2. REDscript 1.0.5 Static & Compiler Rules

1. **Zero `persistent let` on `ScriptableSystem`**: Persist mod state in `QuestsSystem` facts (`GetFact`/`SetFact`) rather than `persistent` fields on scriptable systems.
2. **Zero `new` on RED4 `struct` Types**: Never use `new` on `Vector2/3/4`, `EulerAngles`, `Quaternion`, `WorldPosition`, `WorldTransform`, `MountingSlotId`, `AIPositionSpec`, `MappinData`, `ListChoiceHubData`, `ListChoiceData`, `SimpleScreenMessage`, `inkMargin`, `HDRColor`, etc. Using `new` on a struct triggers REDscript 1.0.5's blocking `"REDscript migration"` popup. Declare `let s: StructName;` and assign fields directly. Bind struct return values to locals before reading fields.
3. **Public Enums Only**: Always declare `public enum`.
4. **No Mixed `wref<T>` / `ref<T>` Ternaries**: REDscript 1.0.5 rejects mixing `wref<T>` and `ref<T>` in a single ternary (`TYPE_ERR`). Assign to a `ref<T>` local and branch with `if !IsDefined(local)`.
5. **Abstract `inkBorder`**: `inkBorder` is `importonly abstract` - never call `new inkBorder()`.
6. **16-Bit Bytecode Jump Offset Limit**: REDscript 1.0.5 uses 16-bit relative branch offsets inside a single function body. Keep giant monolithic UI renderers (e.g., multi-popup ECU/console screens) split into per-popup or per-section helper functions so branches never overflow during compilation.

---

## 3. UI, `GetGameInstance()`, HUD Layering & World-Space Computers

1. **Invalid Bare `GetGameInstance()` Contexts**:
   - Bare `GetGameInstance()` returns an invalid/null instance inside `MenuScenario_*`, `CreditsGameController`, `inkHUDGameController.OnInitialize()`, `HUDProgressBarController.OnInitialize()`, and `inkLogicController`.
   - Resolve `GameInstance` via `this.GetPlayerControlledObject().GetGame()`, `playerPuppet.GetGame()` inside `OnPlayerAttach(playerPuppet)`, `userData` markers, or by passing telemetry from the owning `inkGameController`.
2. **Full-Screen HUD Overlay Root**:
   - Capture the HUD root primarily in `@wrapMethod(BaseSubtitlesGameController) OnPlayerAttach(playerPuppet)` (with a fallback in `healthbarWidgetGameController.OnUpdateHealthBarVisibility()`), walking up parent widgets (up to 16 hops) so overlays mount on the topmost full-screen HUD layer root. Never overwrite an established full-screen root with an unparented (`hops == 0`) widget.
3. **`QuestTrackerGameController` Lifecycle**:
   - During save load, `OnInitialize()` can run before `this.m_player` attaches, while `ScriptableSystem.OnRestored()` runs *after* `OnInitialize()`. Register `wref<QuestTrackerGameController>` and `QuestsSystem` listeners lazily in `OnPlayerAttach`, `OnInitialize`, and `UpdateTrackerData`.
   - Never null the tracked controller reference in `OnRestored()` (only in `OnAttach()`, `OnDetach()`, and `OnUninitialize()`).
   - Attach custom widgets to `m_questTrackerContainer` (never `m_ObjectiveContainer`), with explicit top margins to clear `m_QuestTitle`. Never call `JournalManager` synchronously inside tracker updates (avoids native mutex deadlock).
4. **Native Computer OS Tabs & World-Space Clicks**:
   - Inject tabs via `@wrapMethod(ComputerControllerPS) GetMenuButtonWidgets()` (cloning `pkgs[0]` and inserting before `"internet"`), reorder async-spawned buttons in `ComputerMainLayoutWidgetController.OnMenuButtonWidgetSpawned` via `ReorderChild`, and coordinate window transitions via `ResolveWindowClose()` + `Show*` wraps.
   - `ComputerInkGameController.OnUninitialize()` already exists in vanilla -> use `@wrapMethod`.
   - World-space computer clicks (mouse + gamepad) require `evt.IsAction(n"click") || evt.IsAction(n"click_devices") || evt.IsAction(n"tap")` plus `!this.IsInteractivityBlocked()` bound to rendered `inkRectangle` hit targets (`SetInteractive(true)`, children `SetInteractive(false)`), NOT bare `inkCanvas`. `PlaySound` exists only on `inkLogicController`/`inkGameController`.
5. **Scrollable In-World Conversations (`UIInteractions.DialogChoiceHubs`)**:
   - Always write `ActiveChoiceHubID` and `SelectedIndex` to the `UIInteractions` blackboard **before** writing `DialogChoiceHubs` (`ToVariant(hubsData)`), and wrap `InteractionUIBase.OnDialogsData` + `dialogWidgetGameController` so native `DialogVisualizerLogic` does not wipe injected hubs. Reserve disjoint hub ID ranges per mod.
6. **Engine-Bay ECU Modal (`ShardNotificationController`), Custom Hood Prompts & Stock 3D Prop Pattern**:
   - **`ShardNotificationController` Visibility, Root Layout & Live-World Backdrop**: `shard_notification.inkwidget` uses `UltraHD_3840_2160` virtual resolution and a centered root. Explicitly force `GetRootWidget()` and `GetRootCompoundWidget()` to `SetVisible(true)`, `SetOpacity(1.0)`, `SetScale(Vector2(1.0, 1.0))`, `SetAnchor(inkEAnchor.Fill)`, `SetAnchorPoint(Vector2(0.0, 0.0))`, `SetMargin(0,0,0,0)`, `SetTranslation(0,0)`, and set `SetAnchor(inkEAnchor.TopLeft)` + `SetAnchorPoint(Vector2(0.0, 0.0))` on the custom `inkCanvas` and all children while hiding only non-custom vanilla children. Use `PushGameContext(UIGameContext.ModalPopup)` / `PopGameContext(UIGameContext.ModalPopup)` + `data.useCursor = true` WITHOUT `RequestNewVisualState(n"inkModalPopupState")` when keeping the live 3D engine bay visible behind the modal (`inkModalPopupState` blacks out the 3D world when vanilla blur is hidden). Handle `OnInitialize` + `OnPlayerAttach` ordering idempotently, and self-heal stale/orphaned `PopupsManager` tokens if no live controller is mounted.
   - **CRITICAL `Cyberpunk2077.exe+0xAA6312` (`NULL+0x14` in `GetLocalizedText`) Crash Guard — `ShardNotificationController.OnInitialize` Null-`UserData` & Native ArchiveXL Prompts**:
     - **Verified Dump Root Cause**: Calling `tok.TriggerCallback(null)` on an in-flight `inkGameNotificationToken` before `shard_notification.inkwidget` finishes mounting asynchronously (e.g., when a physical `R` keypress fires both `PlayerPuppet.OnAction(n"Reload")` and `Choice2` on the same frame and a 0ms self-healing token guard cancels `tok1` mid-spawn) detaches `ShardReadPopupData` `UserData`. On the next tick, `ShardNotificationController.OnInitialize()` reads `null` from `GetUserData(n"ShardReadPopupData")`; falling through to `wrappedMethod()` crashes vanilla `CodexUtils.GetShardTextString(m_data.isCrypted, m_data.text)` inside native `GetLocalizedText` at `Cyberpunk2077.exe+0xAA6312` (`RAX=0x0` reading `0x14`).
     - **3 Mandatory Guards**: (1) Make modal-open entry points idempotent when already open or spawn in-flight; (2) Require a `>= 2.0s` sim-time pending grace window before self-healing a controller-less `PopupsManager` token (and explicitly initialize `data.title = ""`, `data.text = ""`, `data.isCrypted = false`); (3) In `ShardNotificationController.OnInitialize()`, if `!IsDefined(data)`, **NEVER** call `wrappedMethod()` — set an `m_abortedNullData = true` flag, hide the root widget, return `false`, and skip `wrappedMethod(...)` in `OnPlayerAttach`, `OnUninitialize`, and `OnRelease` when aborted.
     - **Native Prompt Best Practice**: Never `@wrapMethod(interactionItemLogicController) SetLabel(data: script_ref<InteractionChoiceData>, ...)`. Instead, cook a native ArchiveXL `onscreens.json` LocKey (zero `*_VO_*` keys), reference `LocKey#<Key>` in TweakXL `Interactions.*` and `SetUpProperty_Bool`, override `GetTweakDBChoiceRecord()` / `GetTweakDBChoiceID()`, and override `ProcessRPGAction(gameInstance, opt gameplayRoleComponent)` on custom `ActionBool` subclasses to call `CompleteAction(gameInstance)` directly (bypassing nonexistent `DeviceAction.<ClassName>` TweakDB lookups and empty `m_costComponents[0]` indexing), falling back to `PersistentID.ExtractEntityID(this.GetPersistentID())` if `GetRequesterID()` is invalid.
   - **Stock Player-Car 3D Props (`*_player_01` `.ent` Redirect)**: To attach custom 3D props/lights to stock player vehicles without touching NPC/crowd traffic or spawning runtime entities, generate a single-appearance `*_stock.app` (stock wheels/tires, zero aero, stripped `AppearanceProxyMesh`, rebuilt `CruidDict`/`resolvedDependencies`/`AppearanceVisualController`) and redirect **only** the `*_basic_player_01` entry in the vehicle `.ent` (never override vanilla multi-appearance `*_basic.app`).

---

## 4. Thread Safety, Global-Namespace Requests & Teardown

1. **`redDispatcher` Multi-Threaded `NPCPuppet` Hooks**:
   - `NPCPuppet.OnGameAttached`, `OnPostInitialize`, `OnAppearanceChangeFinishEvent`, and `OnGodModeChanged` execute concurrently on `redDispatcher*` worker threads during population streaming.
   - **Never** mutate `ScriptableSystem` fields/`DynArray`s/`wref` arrays or call `DelaySystem` inside those hooks (corrupts `DynArray` headers and `RefCount` slabs -> `0xC0000005`). Run a pure read-only fast filter (`GetRecordID()`, `IsVendor()`) and marshal mutations onto the main thread via `sys.QueueRequest(req)`.
2. **Global-Namespace `ScriptableSystemRequest` RTTI Rule**:
   - Native `ScriptableSystem::QueueRequest` resolves `"On" + req.GetClassName()` in C++. Any `ScriptableSystemRequest` declared inside a `module ...` block gets a module-prefixed RTTI name and silently drops. Always declare `ScriptableSystemRequest` subclasses in a **global-namespace** `.reds` file with NO `module` header.
3. **`PreventionSpawnSystem.OnSpawnFinished` `TransactionSystem` Hazard**:
   - A newly spawned NPC's `gameInventory+0xF0` pointer is still NULL inside `OnSpawnFinished` (`0xC0000005`). Defer `TransactionSystem` calls (`GetItemDataByTDBID`, `GiveItem`, `AddItemToSlot`) via a `DelayCallback` (`~0.35s`) that re-checks `IsDefined(npc) && npc.IsAttached() && !npc.IsDead()`.
4. **`ScriptableSystem.OnDetach()` Native Teardown Crash (`NULL+0x60` Spinlock AV)**:
   - During `OnDetach()` (Main Menu, save reload, or exit), `PreventionSpawnSystem`, `VehicleSystem`, and `MountingFacility` are already tearing down.
   - **Never** call `PreventionSpawnSystem.RequestDespawn*`, `CancelSpawnRequest`, `TogglePreventionActive`, `ClearStrategyPreCheckRequests`, or `VehicleSystem.ResetChaseManager` inside `OnDetach()`. Only cancel tracked `DelaySystem` timers, unregister listeners, clear local tracking state, and touch `UserSettings`/`QuestsSystem` if needed.

---

## 5. Physics Raycasts, Indoor Teleports & Overflow-Safe `GameTime`

1. **`QueryFilter` Ground Raycast Pattern**:
   - Use `SyncRaycastByQueryFilter` with `staticOnly = false` and groups `Static`, `Terrain`, `PlayerBlocker`, `Collider` (hits terrain meshes that `World Static` `staticOnly = true` misses):
   ```swift
   let filter: QueryFilter;
   QueryFilter.AddGroup(filter, n"Static");
   QueryFilter.AddGroup(filter, n"Terrain");
   QueryFilter.AddGroup(filter, n"PlayerBlocker");
   QueryFilter.AddGroup(filter, n"Collider");
   let didHit: Bool = sqs.SyncRaycastByQueryFilter(top, bottom, filter, trace, false, false) && TraceResult.IsValid(trace);
   ```
2. **Indoor vs Outdoor Raycast Discipline**:
   - Outdoor teleports may use wider vertical sweeps (`+4.0m..-12.0m`, sky fallback `+40.0m..-50.0m`), but indoor and multi-tier street locations MUST use tight probes (`+1.5m..-3.0m` for props, `+2.0m..-3.0m` for teleports, zero `+40m` sky ray) so actors and loot never snap onto upper floors or overpasses.
3. **Overflow-Safe Multi-Day `GameTime` Cooldowns**:
   - Store expiration as separate `Days` and `SecondsOfDay` `QuestsSystem` facts (`expDay = GameTime.Days(now) + N`, `expSec = Hours*3600 + Minutes*60 + Seconds`) and compare `(nowDay < expDay || (nowDay == expDay && nowSec < expSec))` to avoid `Int32` overflow.
4. **District Detection**:
   - Query `PreventionSystem.GetCurrentDistrict().GetDistrictRecord()` and walk `ParentDistrict()` up to 2 hops (3 levels) for district/sub-district classification (e.g. Badlands vs Night City, or strict apartment interiors).

---

## 6. NPCs, Combat, Mortality, Prevention, AVs & Crowd Disposal

1. **Attitude Isolation & Selective Aggro**:
   - Call `att.SetAttitudeGroupUnsavable(n"...")`, `AISquadHelper.LeaveAllSquads(npc)` (prevents `HelpAlly()` aggro bleed), and `att.SetAttitudeTowards(peer, EAIAttitude.AIA_Neutral)`. Escalate with `AIA_Hostile` + `TargetTrackingExtension.InjectThreat(npc, player, 1.0)` + `NPCStatesComponent.AlertPuppet(npc)`.
2. **NPC Quickhacks & Sandevistan**:
   - Queue `HackTargetEvent` directly onto `player` (gating on `!StatusEffectSystem.ObjectHasStatusEffect(player, t"AIQuickHackStatusEffect.BeingHacked")`).
   - `SetIndividualTimeDilation` / `UnsetIndividualTimeDilation` are `GameObject` / `gamePuppet` methods (not `TimeSystem`). Ensure the NPC TweakXL record includes `Ability.HasSandevistanTier1..3`.
3. **Silent Corpse Spawn**:
   - `DisableKillReward(true)` -> `SetIsDefeatMechanicActive(false)` -> `Kill(null, true, false)` -> `GetVisibleObjectComponent().Toggle(false)` yields an ambient body with zero XP, zero wanted stars, and zero civilian panic.
4. **`LootManager.SpawnItemDrop` Always Returns `false` in 2.51**:
   - `SpawnItemDrop` spawns the 3D world item while returning `false`. Never fall through to a duplicate fallback on `false`.
5. **Resurrection & `ScriptedPuppetPS` Limits**:
   - `SendResurrectEvent` on a dead ragdolled corpse produces a dead-AI T-pose/ragdoll zombie. Reset `ScriptedPuppetPS` (`SetIsDead`/`SetWasIncapacitated`/`SetIsIncapacitated(false)` + clear death status effects + restore `Health`) **before** `wrappedMethod()` in `NPCPuppet.OnGameAttached` on revisit/reload.
6. **Safe-Zone Weapon Unlock**:
   - Wrapping `DefaultTransition` alone does not unlock firearms in safe zones; also wrap `EquipmentSystemPlayerData.CheckWeaponAgainstGameplayRestrictions` and `WeaponReadyListenerTransition`, while excluding `Berserk`/`Braindance`/`CyberspacePresence`/`VehicleScene`.
7. **`PreventionSpawnSystem` ~60-65m Non-Combat Despawn Bubble**:
   - Non-combat `RequestUnitSpawn` NPCs further than ~60-65m from the player are silently despawned without firing `OnDeath`. Keep quest targets within ~40-60m of the trigger anchor, isolate their `EntityID` in `DespawnCallback`, and track last position/HP for respawn recovery.
8. **Non-MaxTac AV Spawning & QuickHacks**:
   - `RequestAVSpawnAtLocation` is hardcoded for `Vehicle.max_tac_av*` records (crashes C++ on other AVs).
   - `RequestChaseVehicle` on an `AVObject` triggers a 120s watchdog deadlock (`VehicleEarlyInit` requires `WheeledObject`).
   - Bare `worldEntityNode` AVs leave `GetRecord() == NULL` (crashes `VehicleComponent::OnGameAttached`).
   - **Verified Pattern**: Spawn via ArchiveXL `worldPopulationSpawnerNode` (`isVehicle = 1`, `alwaysSpawned = "true"`, `spawnOnStart = 1`, parked underground at `Z = -45.0`), capture in `VehicleObject.OnGameAttached` via a global-namespace `ScriptableSystemRequest`, animate with `TeleportationFacility.Teleport`, and park underground on cleanup. For AV quickhacks, call `ExposeQuickHacks(true)` in `VehicleComponentPS.GetQuickHackActions`, run `FinalizeGetQuickHackActions` once, then `action.SetActive()`.
9. **Vehicle Unmount, `SceneTier` & `MenuScenario_FinalBoards`**:
   - Always wrap `SceneTier1Data` inside `SceneTier` (`tier.SetTierData(tierData)`) for `PSMPostponedParameterScriptable(n"SceneTier")`.
   - `PlayerPuppet.Kill` blocks CR2W `questSwitchToScenario_NodeType`. To trigger `MenuScenario_FinalBoards`, unmount the player first (`ForceBrakesUntilStoppedOrFor`, `WorkspotGameSystem.UnmountFromVehicle`, `IMountingFacility.Unmount` instant, reset `PlayerStateMachine` vehicle blackboard), then keep V alive at `1%` HP + `Invulnerable` + `block_death_menu = 1`.
10. **Reversible `CrowdDensity` & Crash-Free Ambient Crowd Disposal**:
    - Patch 2.51 defines **two** `CrowdDensity` `ConfigVarListName` vars (`/graphics/performance` and legacy `/gameplay/performance`). Snapshot both (`orig + 1`) before throttling to `0` (`Low`) and restore on exit, `OnRestored()`, and teardown-safe `OnDetach()`.
    - Vanilla REDscript has no `Entity.Dispose()`; use `EntityGameInterface.Destroy(ent.GetEntity())` on the main thread strictly for verified `IsCrowdVehicle()` / `IsCrowd()` entities. Before destroying a crowd vehicle, verify all occupants are crowd, unmount cleanly, and destroy occupants first.

---

## 7. ArchiveXL 1.29.0, WolvenKit, Rigging, Mappins & Audio

1. **ArchiveXL 1.29.0 `Extension.cpp:247` `ResolveNodeRef` Bug**:
   - `ResolveMappinReference()` discards the return value of `ResolveNodeRef` on `gameJournalQuestMapPin`, breaking `#...` references.
   - **Verified Fix**: Author quest pins as **`gameJournalQuestMultiMapPin`** with a 1-element registered `GlobalNodeIDPathRegistry` reference (e.g. `[ "#mq033_the_star" ]`) and direct world `(X, Y, Z)` coordinates in `offset`. ArchiveXL resolves `offset` directly with `0.00m` drift.
2. **Non-Variant `worldStreamingSector` `variantIndices` Trap**:
   - For non-variant sectors (`variants = @()`, `numNodeRanges = 1`), always set `variantIndices = @(0)` (never `@(0, 0)`), and assert `persistentNodes.Count == N && variantNodes.Count == 0` in round-trip checks. Never pack multi-district props into a single fabricated `rldGridCell`.
3. **CR2W Journal & POI Details**:
   - Journal `fileEntryIndex`: `q203`/`q204` use `3`; `q115` uses `2`.
   - `03_night_city.poimappins` `journalPathHash` is **Murmur3_32 (seed `0x5EEDBA5E`)** over the `/`-separated journal path in `cooked_journal.journal`. WolvenKit serializes CR2W JSON keys alphabetically (`"entries"` before `"id"`).
4. **Petite Rigging (`woman_small.rig`) & Takedown Workspots**:
   - Vanilla `woman_small.rig` has 0 ragdoll/parts/IK/retargets and T-poses on lethal stealth takedowns. Custom petite combat rigs must copy `ragdollDesc` (scaled `0.85`), `ragdollNames`, `parts`, `ikSetups`, `retargets`, and `rigExtraTracks` from `woman_base.rig`, AND add exact-rig `finalAnimsets[]` entries to all 23 enemy takedown/disposal `.workspot` files (no `retargets` fallback).
5. **Hair, Custom `.ent`/`.app`, `preloadLocalMaterialInstances` OOB Crash & Recoloring**:
   - Never drop `hair_dangle` on `dyng_*`-skinned hairs (causes hair to vanish at `< 3m`). Set `autoHideDistance >= 50`, `LODMode = AlwaysVisible`, and `forceLODLevel = 0` on LOD0-only custom meshes.
   - Bind `.app` root components directly to the `.ent`'s real animated `root` (`controlBinding="AnimationControllerComponent"`) with zero fake `*_root` components, strip `AppearanceProxyMesh`, clear `parametersBuffer.parameterBuffers`, zero `meshProxy`, and rebuild `CruidDict`, `resolvedDependencies`, and `AppearanceVisualController`.
   - **`CMesh.preloadLocalMaterialInstances` OOB Crash (`Cyberpunk2077.exe+0xDA3207`)**: Whenever replacing or appending `localMaterialBuffer.materials` on an imported/patched `.mesh`, always clear `preloadLocalMaterialInstances = @()` and `preloadExternalMaterials = @()`, and assert in round-trip checks that any non-empty `preloadLocalMaterialInstances` array covers every local `materialEntries[i].index` (leaving a shorter stale preload array causes out-of-bounds `0xC0000005` crashes).
   - Solid pastel `.mlsetup`: Layer 0 cotton template with Layers `1..N` `opacity = 0`.
6. **RED4 `.archive` Priority, Wwise Buses & Zero-Dependency Custom Voice Architecture (Zero Audioware / Zero Codeware)**:
   - **Archive Override Priority:** ASCII-earlier `.archive` filenames win overrides; separate localization and voice overrides intentionally. Never put `*_VO_*` LocKeys inside a `*_Loc.archive` when shipping drop-in `*_Voices_<Pack>.archive` bundles because `'L' < 'V'` causes `*_Loc.archive` to shadow voice pack subtitles.
   - **Wwise Buses & `ST_Bink` Mute:** Playing any `.bk2` video sets `ST_Bink = ST_Bink_Playing` (`-204 dB` mute on `SFX_SP`/`Ambiences_SP`), while `BUS_Music_FinalBoards (0x2B4B8920)` is immune to `ST_Bink`, `ST_Loading_Screen`, `Dead_Yes`, `st_menu`, and `st_pause`. Root `vo` bus is `0x5B770C24`. Avoid `mus_e3_amb_music_play` (fired by `scn_q001_megabuilding_ambient` during loading screens) and `SND 893033778` (live in PL `q306`).
   - **Pure-Wwise HIRC Tail-Append Voice Architecture:**
     - Append 54-byte pure-2D `AkPCM` `CAkSound` objects (cloned from a verified pure-2D template, `sourceType = 2` streaming external `.wem`, `overrideBusId = 0x5B770C24` root `vo` bus, `directParentId = 0`) to a loaded Wwise `.bnk`'s `HIRC` chunk, and re-target verified dead vanilla Play actions.
     - Pair with `0x60`-aligned RIFF/WAVE `AkPCM` `.wem` files + `onscreens_voice.json` in separate drop-in `*_Voices_<Pack>.archive` bundles (zero Audioware, zero Codeware). `wwtools.dll` exports `get_wem_to_ogg_size` and `wem_to_ogg` (`1` on success, `0` on failure).
     - All character dialogue MUST route through bottom-center `ShowSubtitle(...)` mounted on the full-screen HUD layer root captured via `BaseSubtitlesGameController.OnPlayerAttach(playerPuppet)` — never toasts/banners.
   - **Scaling Beyond 24 Voice Slots Without Audioware or `eventsmetadata.json` Edits:** There is no 24-slot engine ceiling:
     - **Option A — Single-Event `CAkSwitchCntr` / RTPC Multiplexer (Unlimited Slots):** Repoint 1 verified dead vanilla `CAkEvent` to a tail-appended `CAkSwitchCntr` (HIRC type `6`) switched via a vanilla `GameParameter` (RTPC) or `SwitchGroup` (`AudioSystem.Parameter(...)` / `AudioSystem.Switch(...)`) right before firing — scales to hundreds/thousands of `.wem` IDs at `+54 B` per `CAkSound` (validate with a 2-slot GITL probe first on Patch 2.51 Wwise v150).
     - **Option B — Dead Vanilla `CAkEvent` Pool Expansion (Zero-Risk Fallback):** Harvest additional verified dead E3/temp/dev/cut `CAkEvent`s in the target bank, neutering all unshared extra actions on multi-action events to an unused sentinel ID (`+54 B` per `CAkSound`).
   - **CRITICAL Multi-Mod Co-Installation Allocation Table (`cb2076` + `cb2078` + `cb2079`):**
     All three mods MUST stay strictly disjoint on `.bnk` override, `CAkSound`/`.wem` IDs, neuter sentinel ID, `DialogChoiceHubs` IDs, and repointed dead vanilla `CAkEvent`s (verified against `audio_2_soundbanks.archive`):

     | Mod | Exclusive `.bnk` Override | `CAkSound` / `.wem` ID Range | Neuter Sentinel ID | `DialogChoiceHubs` IDs | Voice Archive Naming |
     | :--- | :--- | :--- | :--- | :--- | :--- |
     | `cb2076` | `base\sound\soundbanks\cp_music.bnk` | `207600001u .. 207699998u` | `207699999u` | `207601..207699` | `Edgerunners2076_Voices_<Pack>.archive` |
     | `cb2078` | `base\sound\soundbanks\sfx_container.bnk` | `207800001u .. 207899998u` | `207899999u` | `207801..207899` | `Edgerunners2078_Voices_<Pack>.archive` |
     | `cb2079` | `base\sound\soundbanks\radio.bnk` | `207900001u .. 207999998u` | `207999999u` | `207901..207999` | `Edgerunners2079_Voices_<Pack>.archive` |

     **Each mod MUST touch ONLY its own assigned soundbank** (`cb2076` -> `cp_music.bnk`, `cb2078` -> `sfx_container.bnk`, `cb2079` -> `radio.bnk`), never reuse another mod's `.wem`/`CAkSound`/sentinel IDs, and only repoint dead vanilla `CAkEvent`s that live inside its own assigned bank (verify via `HIRC` scan before patching).
7. **Opt-In Codeware `1.23.1` + Audioware `1.12.3` on Patch 2.51 (Zero REDmod / Zero `.bnk` Conflict):**
   - *Opt-in mods only (e.g. `cb2079`); `cb2076`/`cb2078` keep §7.6 zero-dep Wwise audio untouched (Audioware never overrides `.bnk`).*
   - **Layout, Pin & SHA-256 Pre-Flight:** Codeware `1.23.1` (`v1.23.1`) lives under `<GameDir>\red4ext\plugins\Codeware\` (`Codeware.dll`, `Scripts\*.reds` — never `r6\scripts\Codeware\`). Audioware `1.12.3` (`v1.12.3`, non-`DEV_ONLY`) installs `<GameDir>\red4ext\plugins\audioware\audioware.dll` (lowercase `audioware`) + `r6\scripts\Audioware\*.reds` (incl. `Event\{Callback,Dynamic}.reds`) and hard-depends on Codeware `.reds` (`Codeware.Localization.*`, min `1.11.1+`, TweakXL `1.10.2+`). Pin `v1.12.3` over `v1.12.0` (`v1.12.0` fails REDscript `1.0.5` with 11 errors). Zero REDmod / no `-modded`. Both DLLs have empty Win32 `VERSIONINFO` -> pre-flight MUST check exact DLL SHA-256 + `Codeware.Global.reds`/`Natives.reds`.
   - **REDscript `1.0.5` `GetInnerNode` Breakage (In-Game & Offline):** Raw upstream `Codeware.Global.reds:42198` (`GetInnerNode(index: Int32) -> script_ref<worldCookedGenericProxyMeshInnerNode>`) fails `1.0.5` with `OVERRIDE_RETURN_TYPE_MISMATCH` both in-game (aborting all script compilation) and offline vs `final.redscripts.bk`; Audioware also emits 2 `UNSAFE_ARRAY_EVALUATION` warnings (`Callback.reds:10`, `Codeware.reds:62`). Normalize `GetInnerNode` to `script_ref<worldCookedMeshInnerNode>` and hoist both array literals to typed locals via `sync_dep_scripts.ps1` / `install_audio_deps.ps1` (warn end-users against raw Codeware `1.23.1` unzips on `1.0.5`). Never redeclare `@addField(MeshComponent) visualScale` with Codeware installed (`Codeware.Global.reds:2359` owns it -> `ADD_FIELD_CONFLICT`).
   - **Manifest (`r6\audioware\<Mod>\`) & Spatial Emitter Contract:** Scans **top-level only** `.yml`/`.yaml` files (zero REDmod). Schema: required `version` (SemVer); optional `sfx`/`onos`/`voices`/`music`; entries map `<id>: <path>` or `{ file, usage?, settings? }` (`.wav/.ogg/.mp3/.flac`; `sfx` defaults to `Usage::InMemory`; `settings`: `start_time`, `start_position`, `volume` `<= 85 dB`, `panning`, `loop`, `region`, `playback_rate`, `fade_in_tween`, `affected_by_time_dilation`). Spatial playback requires `AudioSystemExt.RegisterEmitter(entityID, tagName)` per live `EntityID` before `DynamicEmitterEvent.Create(name, tag, ext)` + `obj.QueueEvent(ev)` or `PlayOnEmitter` (plain `Play` routes to non-spatial `tracks`). `AudioSettingsExt.loop = true` loops cleanly; `ev.Stop(null)` cuts only that handle (isolated from concurrent loops on the same tag), while `StopOnEmitter` cuts all instances of that event on that tag (detach/unmount fail-safe). Pause menu (`IsInMenu == true`) freezes/auto-resumes playback; `UIGameContext.ModalPopup` keeps `IsInMenu == false` so active loops and new previews play live. Emitters auto-unregister within `< 2.5 s` after entity removal (`DespawnPlayerVehicle` removes garage cars; `exEntitySpawner.Despawn` alone does not; re-check `IsRegisteredEmitter` after re-summon since `EntityID` changes).
8. **WolvenKit.CLI Best Practices**:
   - Set `DOTNET_ROOT=%LOCALAPPDATA%\Microsoft\dotnet`.
   - Always unbundle to `$env:TEMP` (read-only against `<GameDir>`).
   - Never spawn `WolvenKit.CLI.exe` per file in a loop (~1-4 s .NET cold start each); stage inputs into flat directories and run one directory-level `import` / `convert serialize` / `convert deserialize` call per stage (see `skills/cp2077-blender-car/SKILL.md` Phase E).
   - Emit/patch CR2W JSON in Python (Blender's bundled `python.exe`) instead of Windows PowerShell 5.1 `ConvertTo-Json | ConvertFrom-Json` deep-clone loops. If a large CR2W JSON must be read from PS 5.1, use a streaming C# `StreamReader` (`Add-Type`) rather than `ConvertFrom-Json`.

---

## 8. Dev-Only CET 1.39 Harness Rules

1. **Native RTTI Name**: Observe `gameuiInGameMenuGameController` (NOT bare `inGameMenuGameController`). `Game.GetSystemRequestsHandler()` exists in CET Lua; keep controller observer capture as primary.
2. **Lua <-> REDscript Boundaries**: Never call module-scoped enums/statics from Lua (expose `ScriptableSystem` instance methods; never `@addMethod` on user script classes -> `INVALID_ANN_USE`). CET 1.39 auto-injects leading `GameInstance` on REDscript instance methods. **`_G` is `nil`** in CET's sandbox (no `rawget(_G, ...)`). Value-type **`CName` and `EntityID` args** passed from Lua into user REDscript arrive default-initialized (`n"None"`, breaking Audioware calls) — pass `String` + `StringToName` and `ref<VehicleObject>` (or store `EntityID` on a `ScriptableSystem`).
3. **Save Loading, Press-Space-to-Continue & Frame-Time Hygiene**: Never let `OnQuickLoadSavesReady` overwrite `savesList`; clear `saveController = nil` on `OnUninitialize`; clamp `dt <= 0.25` in `onUpdate` so loading hitches do not expire timeouts in one tick; track post-load readiness via `EngineTime.ToFloat(Game.GetSimTime())` rather than `GetGameTimeStamp()` so time-of-day-frozen epilogue saves do not stall; wait for `UI_System.IsInMenu == false` after cross-map teleports.
4. **Hands-Free "Press Space to Continue" Dismissal (`SendInput` Scancode `0x39`)**: Cyberpunk 2077 ignores pure `VK_SPACE` (`keybd_event`) without hardware scancode or unfocused windows. Always pair `-skipStartScreen --launcher-skip` + `EngagementScreenGameController` / `InitialLoadingScreenLogicController` observers with restoring/foregrounding the game window (`ShowWindow(hWnd, SW_RESTORE)` + `SetForegroundWindow(hWnd)` + `50ms` sleep) and sending `SendInput` with hardware scancode `0x39` + `KEYEVENTF_SCANCODE` (`0x0008`), `50ms` sleep, `KEYEVENTF_SCANCODE | KEYEVENTF_KEYUP` (`0x000A`). Gate strictly on `!simAdvancing && !onMainMenu` (NEVER gate on `!inMenu` — Patch 2.51 reports `UI_System.IsInMenu == true` on the "Press Space to Continue" save-load briefing screen, so `!inMenu` silently blocks Space pulses and hangs `-WarmSend -ReloadSave` for the full timeout) across `inEngagement || inInitUser || loadingSkipReady || inInitialLoading || (AllowLoadingSkipPulse && !isPreGame)` (plus `>= 8s` boot fallback before `gitl_ready.json` exists), throttled to `>= 1.5s`, and pass `AllowLoadingSkipPulse = true` during both initial boot AND every `load_save` RPC so loading screens dismiss reliably before `isGameplayFullyReady()`.
5. **`waitGameplayReadyStep` Prerequisite & Tight Debug-Loop Hygiene**:
   - Always place `helpers.waitGameplayReadyStep("wait_ready", 0.5)` as step 1 of any showcase or spawn scenario **AND** immediately after every `PrepareShowcaseStage()` or cross-district teleport (`> 10 m`) before HUD-hide (`setHudHidden(true)`), key/mouse inputs, or vehicle `PhysicalImpulseEvent`s so the scenario does not race post-load or post-teleport streaming settle.
   - **Modular Atomic CET Scenarios & Never Re-Test Passed Sub-Parts**: Author every `scenarios/*.lua` probe as a small, modular, independently runnable atomic scenario (`1` behavior or assertion cluster per probe, selectable via `-WarmSend -Scenarios <probe>`) — NEVER bundle unrelated static visual/fitment screenshots with dynamic driving/road probes into one monolithic scenario. On any partial failure, immediately isolate ONLY the failing atomic probe on inner retries without re-running or re-capturing already-passed sub-parts/screenshots, and reserve multi-scenario sign-off suites for a single final pass once every atomic probe is green. Always pass `-SaveFixture <Name>` on cold `-LaunchGame` runs so `wait_ready` never stalls at `isPreGame=true`.
   - **Crash Triage Before Live Bisect**: On native CTD (`0xC0000005`), immediately check the crash module+offset (`report.txt` / `.dmp`) and affected vehicle component counts (`<= 235` budget) before running serial one-change live GITL bisects.
   - **Large WolvenKit Pack Timeout & Incremental Caching**: See repo `docs/TEST_MATRIX.md` and `skills/cp2077-blender-car/SKILL.md` for `-MaxRunSeconds` budgets on 100+ file multi-chassis archive builds and SHA-256 skip-unchanged / `-ReusePackedMeshes` incremental caching.
   - **CET Harness Vehicle Impulses & Quest-Vehicle Spawning**: Patch 2.51 `VehicleObject` has **no** `AddLinearImpulse` method — dispatch `PhysicalImpulseEvent.new()` via `veh:QueueEvent(evt)` instead. When spawning non-player quest/NPC vehicles (e.g., Panam's Warhorse, Judy's Van) in `scenarios.lua`, do **not** use `PreventionSpawnSystem:RequestSpawn(recId, 0, xform)` (it can return a non-nil `eid` without producing a showcase-usable vehicle); unmount any mounted test vehicle, clear police heat (`TogglePreventionSystem` / `ChangeHeatStage(Heat_0)`), re-stage with `PrepareShowcaseStage()`, and spawn via `exEntitySpawner.SpawnRecord(recId, xform)` (or `VehicleSystem` player-garage enable+spawn when applicable).
6. **Live `scenarios.lua` Hot-Reload (`loadfile`) & Warm Keep-Alive**:
   - Load `scenarios.lua` via pure `loadfile("scenarios.lua")` + `pcall(chunk)` (never `require("scenarios")` and never touching `package.loaded`, which may not be exposed in the CET per-mod sandbox). Validate `type(mod) == "table" and type(mod.build) == "function"`. On syntax/runtime load error, clear `Scenarios = nil` and record `lastScenarioLoadError` (anti-false-green: never execute stale cached scenarios) and nil-guard `Scenarios` in `onDraw`/ImGui.
   - Reload only on `onInit`, on `run_scenario` (when `rpc.activeTask == nil`), and on explicit `reload_scenarios` RPC / ImGui button (never on `ping`, to avoid frame hitches on large `scenarios.lua` files). Keep `gitl_ready.json` heartbeats fresh (`0.5s` active, `2.0s` idle), prefer live `Game.GetSystemRequestsHandler()`, and wrap `handleRpcCommand` in `pcall`.
   - Use `-WarmServe` / `-WarmSend [-ReloadSave]` / `-WarmStatus` / `-StopWarm` for fast inner-loop scenario iteration (tagged `"mode": "warm"`); final verification sign-off still requires cold one-shot `-LaunchGame -ExitAfterRun`. Every runner stages its own `Edgerunners207*Dev` exclusively from its worktree and purges all `Edgerunners207*Dev` dirs on teardown after archiving logs, followed by `Invoke-CpPruneTestResults -KeepLatestRuns 10`.
   - **Boot-Time Save-Directory Cache**: Patch 2.51 `SaveGameManager` scans `<SavedGames>` once at boot; brand-new external `ManualSave-9yy` directories created on disk after `Cyberpunk2077.exe` has launched do not appear in `OnSavesForLoadReady`. `-WarmServe` pre-stages all repo fixtures in `tools\test_saves\` into distinct `ManualSave-9xx` slots before launching (recorded in `active_save_journal.json`'s additive `stagedSlotDirs`) so both `-ReloadSave` and cross-fixture `-WarmSend -SaveFixture` swaps run with zero disk I/O and zero in-place slot mutation.

### 8.5 Gameplay-Flow GITL Verification Contract (Anti-False-Green Rules)

1. **Exercise Real Player Entrypoints**: Always test real gameplay paths — `VehicleOpenHood`/`VehicleCloseHood`, `GetHoodActions` + `ProcessRPGAction`, `PopupsManager`/`ShardNotificationController`, `UIInteractions` blackboard, live race launch/abort, and live apartment transitions — never solely getters or `*ForTest` helpers.
2. **Fail Closed**: Zero silent-skip pass paths (e.g., `"skipped_no_live_beater"`), zero unasserted telemetry locals, and abort on missing required visual-QA screenshots (`requireCapture = true`).
3. **Verify Rendered UI State**: Assert that the modal/UI controller is live, root widget is visible (`IsVisible() == true`), opacity `>= 0.95`, child count `> 0`, controls produce real state mutations, and a full close + re-open cycle succeeds with zero stuck-token latch regression.
4. **Separate Showcase Staging from Functional Hook Assertions**: Dispatch real game events rather than bypass helpers to prove hooks fire, and match camera yaw to chassis anatomy (rear-engine `-Y` such as MaiMai uses `0.0` rear-facing vs front-engine `+Y` such as Hella uses `175.0` nose-on).
5. **Surface UI/ECU/Door State in Telemetry**: Include `ecuOpen`, `ecuControllerActive`, `ecuRootVisible`, `ecuRootOpacity`, `ecuTab`, `ecuHasTargetVeh`, `hasPopupsManager`, `hubOpen`, `activeHubId`, and `activeVehHoodOpen` in `buildLiveSnapshot()`.
6. **Single-Boot Physics/Timing Sweeps & Close-Up Screenshot Hygiene (In-RAM HUD Hiding + Abort-Safe Cleanup)**:
   - **1-Reboot `.reds` Physics Circuit-Breaker & Overhang Pre-Check**: Per `/pi` policy, cap blind cold `Cyberpunk2077.exe` reboots at **1** failed attempt for `.reds` physics/PID/wheelie tuning — if unconverged, expose parameters via `*ForTest(...)` and run **one batched `-WarmSend` sweep on Attempt 2 (`0` reboots)** before baking defaults (Attempt 2 failure triggers Mode B `@red-team`). Pre-check bumper/rocker overhang offline (`atan2(z_overhang_clearance, x_axle_to_bumper)`), and run `helpers.waitGameplayReadyStep(...)` after `PrepareShowcaseStage()`, `PrepareShowcaseLotStage()`, or teleports (`> 10 m`). See [VEHICLE_251_QUIRKS.md](./VEHICLE_251_QUIRKS.md) §1 & §5.
   - For Tier 4 visual-QA close-ups, frame/crop the target part to `>= 40%` of the image and hide HUD **in RAM only (zero `UserSettings.json` writes, zero Codeware)**:
     1. **Never Mutate `/interface/hud` `UserSettings` (`ConfirmChanges()` Hazard)**: Never toggle `Game.GetSettingsSystem():GetGroup("/interface/hud")` booleans + `ConfirmChanges()` in live tests — `ConfirmChanges()` flushes `%LOCALAPPDATA%\CD Projekt Red\Cyberpunk 2077\UserSettings.json` to disk, so a CTD, `JobObject` timeout, or kill mid-capture permanently disables the human player's HUD.
     2. **In-RAM `inkHUDLayer` Root Opacity Suppression**: Expose `SetForceHiddenForCapture(hidden: Bool)` on `<Mod>HudSystem`, walking `GetParentWidget()` from `BaseSubtitlesGameController` / `MinimapContainerController` / `QuestTrackerGameController` (`m_rootHops > 0`) to the shared top-level `inkHUDLayer` root `m_rootCanvas` and calling `SetOpacity(0.0)` (restoring `1.0` on unhide and `OnDetach()`). Fail closed on `ok == true and hudSysForced == true and rootHops > 0`. Hides vanilla HUD, holocalls, subtitles, and co-installed HUDs strictly in RAM while leaving `UserSettings.json` untouched even on hard crash.
     3. **Centralized Abort/Timeout/`onShutdown` Cleanup**: Restore `SetForceHiddenForCapture(false)` and modified FPP camera offsets in `cleanupActiveTaskState()` on every exit path (normal finish, step `pcall` error, timeout, `"abort"`/`"cancel"` RPC, CET `onShutdown`) so warm sessions never stay hidden between probes.
     4. **Auto-Stitched Contact Sheets (`New-CpContactSheetPng`) & Optional `Compare-CpPng.ps1`**: On `>= 4` raw screenshots (warm or cold), `CpGitlCommon.psm1`'s `New-CpContactSheetPng` stitches labeled `< 2 MB` sheets (`contact_sheet_01.png`, ...; `<= 9` tiles/sheet, lock-free byte-stream decode, raw PNGs untouched, excluded from raw `screenshots`, listed in `report.json`'s `contactSheets`). Authors (self-check) and `@verify` MUST inspect contact sheets via `read_file` first, zooming into raw PNGs only for suspect tiles. `Compare-CpPng.ps1` is an **optional** utility only — do **not** require it in new plans or GITL harnesses (rely on `Capture-CpGameWindowPng` `IsPngFileNearBlack`, contact sheets, and deterministic numeric/geometry checks instead; full-frame 3D TAA/lighting noise flips `93–99%` of pixels on A/B diffs).
     5. **Zero-`UserSettings` CET Traffic, Crowd & NCPD Heat Suppression**: Road-staged visual-QA probes (allowlist + `probe_*` / `*showcase*`, excluding traffic/pursuit/rival) run in-RAM suppression with **zero `UserSettings.json` writes**: automatic `exEntitySpawner` wrapping + player/protected ownership/registration/occupant checks before `IsCrowdVehicle()`, player-only `Invulnerable` (`<mod>_qa_suppress`), best-effort `TogglePreventionCrowdSpawns(false)` / in-RAM `GameOptions` snapshot+restore, conditional wanted-heat clear (`heat > 0 || chasing || pursuitActive` only, `>= 1.0s` throttle) + balanced `TogglePreventionSystem(isActive = false/true, sourceName = "<mod>_qa_suppress")` hold (guarded by `not isPreGameNow()`, surfacing `qaPreventionDisabled`, `qaPreventionWasDisabled`, `qaClearedWantedCount` in `buildLiveSnapshot()`), and `0.25s` + post-teleport (`> 10m`) `TargetingSystem.GetTargetParts` (`85m`) + clean unmount + `EntityGameInterface.Destroy` sweeps — restored in `cleanupActiveTaskState()` (matching manual ImGui `Run:` launches). Pass `-ReloadSave` when switching to a traffic-dependent scenario in a warm session.
7. **1-Hit + Player-Attributed Lethal `gameHitEvent` Combat & Branch Sweeps**: Run full bot-aimed real-gun combat on **1-2 representative probes per mod** (catching stuck `NoCombat`/safe-zone/invulnerability lockouts, floor/furniture spawn clipping, and real `OnHit`/`NPCPuppet.OnDeath` hooks that `npc:Kill()` hides). For other combat probes and repeated branch/permutation sweeps, prove live firearm/weapon engagement, vulnerability, and unclipped spawn via **1 real hit**, then resolve kills with **player-attributed lethal `gameHitEvent` damage** (never `npc:Kill()`) so real `OnHit`/`OnDeath` quest/mortality hooks fire while keeping cold sign-off fast (`~3-4 min`) and free of bot-aim/furniture flakiness.
8. **1-Strike Bot-Aim Retry Cap**: Cap brittle bot-aim, NPC-movement, or furniture-LOS retries in CET combat probes at **1 failed strike**, then switch to the 1-hit + player-attributed lethal `gameHitEvent` pattern instead of burning multi-minute live aim-tuning loops.
9. **3D World-Space UI `[F]`-Zoom + Widget-Click Pattern**: For world-space `ComputerInkGameController` terminals (§3.4), engage native `[F]` device zoom first so interactivity is unblocked, assert live visible `inkRectangle` hit targets (`!IsInteractivityBlocked()`, opacity `>= 0.95`), dispatch real widget `click`/`click_devices`/`tap` actions rather than fragile raw viewport pixel coordinates, assert state mutation, and exit zoom cleanly.

---

## 9. General Offline Verification Principles

- Run static REDscript 1.0.5 guard checks (zero `persistent let`, zero struct `new`, public enums, bare `GetGameInstance()` checks, indoor raycast guards) and compile against the immutable `%LOCALAPPDATA%\cp_broker\vanilla_251_cache\` via `scc_lib.dll` (`CallingConvention.Cdecl`, `CharSet.Ansi`, UTF-8 error buffer).
- Round-trip any authored CR2W archives with `WolvenKit.CLI` to verify `persistentNodes`/`variantNodes`, `gameJournalQuestMultiMapPin` structure, and rig/workspot invariants.
- Audit GITL scenario scripts during offline review to flag getter-only or `*ForTest`-only tests on interactive features and enforce real gameplay-flow coverage.
- Never mutate `<GameDir>` or real `<SavedGames>` during offline verification.

---

## 10. Vehicle, Wheel, Pursuit & 256-Component Quirks

All vehicle-specific Patch 2.51 quirks live in [VEHICLE_251_QUIRKS.md](./VEHICLE_251_QUIRKS.md) (split out to keep every devkit doc well under `read_file`'s `46,080 B` limit):
- **§1 Drivetrain, Wheels, Runtime `visualScale`, Wheelstands & Emitter Detach** (RWD/AWD check, `.app` `slotName`, Path A1 `MeshComponent.visualScale` [zero-Codeware `@addField` vs Codeware `1.23.1+` native field], `TemporaryHide`/`tire_flat*` & `ToggleBrokenTire` guards, kinematic wheelstands, `burnt_01` wrecks, `VehicleComponent.OnGameDetach()` & Audioware emitter lifecycle)
- **§2 `[R]` Shortcut, Camera, Computer Zoom & Underglow** (`IsCrowdVehicle()` false-positive, `Utility` light bleed, flat-key `fppCameraParamSets`, `ComputerInkGameController` teardown)
- **§3 Pursuit, Roadblocks, Spike Strips & Time Dilation** (`SetWantedLevel`, Heat 2 AV guard, `ToggleBrokenTire` under `Immortal`, `LerpF(alpha,a,b)`, `INVALID_TEMP`, vehicle hops)
- **§4 Hard 256-Component `VehicleObject` Stack Limit (`0x181043A`) & ArchiveXL `.ent` Patching** (`<= 235` budget, `resource: patch:`)
- **§5 GITL Vehicle Showcase Staging & Anti-Flake Gates** (`SpawnPlayerVehicle` `Teleport` ignore, `> 60 m` LOD wheel re-snapshot, `PrepareShowcaseLotStage()` re-call, `W` park-lock wake-up, `|vf| >= 0.9` calm gate)
- **§6 Verified Patch 2.51 CET 1.39 Vehicle & Component Transform APIs** (`GetLocalPosition`/`GetLocalOrientation`/`GetLocalToWorld` & `comp.visualScale` vs missing methods, Lua raycast quirk)
