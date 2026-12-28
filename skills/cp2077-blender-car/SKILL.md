---
name: cp2077-blender-car
description: End-to-end Blender (bpy / MCP) + WolvenKit CLI workflow for authoring Cyberpunk 2077 (Patch 2.51) custom vehicle visual mods — reusable wheel packs, CrystalCoat-compatible widebody kits, spoilers, diffusers, automated steer/bump wheel-arch clearance gates, and Patch 2.51-safe CR2W archive packing. Use for any CP2077 car visual mod, rim, bodykit, or spoiler task.
---

# Cyberpunk 2077 (Patch 2.51) Custom Car Visual Mod Authoring Skill

Follow this playbook whenever creating, refining, visually verifying, importing, or packing custom *Cyberpunk 2077* vehicle rims, spoilers, widebody kits, or aero parts in Blender + WolvenKit CLI.

## 1. Non-Negotiable Safety, Hygiene & Timeshare Rules
1. **100% Vanilla + Scratch Geometry Only:** Never import or derive from Nexus Mods or third-party meshes/textures. Extract vanilla donor `.mesh`/`.app`/`.ent`/`.rig` from `<GameDir>` into `%TEMP%\<project>_blender_work\donors\` (read-only) and author all custom parts procedurally in reproducible `bpy` scripts.
2. **Blender MCP Safety:** Never call `bpy.ops.wm.read_factory_settings()` (kills the MCP server). Clear scenes by removing objects/collections/orphan datablocks.
3. **Host Timeshare (`tools/cp_lock.ps1` -> `../cp-devkit/tools/cp_lock.ps1`):**
   - Prefer headless `blender.exe --background --python <script.py>` under `-LockProfile blender_headless_cpu` for batch parametric builds & renders (zero GPU/desktop contention with live game tests in sibling repos).
   - For interactive `blender_blender` MCP sessions, acquire `cp_lock.ps1 hold -LockProfile blender_mcp_session -Worktree "." -AcquireTimeoutSeconds 600 -MaxRunSeconds 900` and release immediately when done (respects `HUMAN_PAUSE` exit `20` and Option 1 direct-launch unmanaged `Cyberpunk2077.exe` + 30s post-exit human cooldown exit `21`; CPU-only `blender_headless_cpu` and `wkit_export_import` run unimpeded).
   - Wrap all WolvenKit CLI operations in `cp_lock.ps1 run -LockProfile wkit_export_import -Worktree "<Worktree>" -AcquireTimeoutSeconds 600 -MaxRunSeconds 2400` (use `2400` for full 100+ file multi-chassis `CarMods` packs because 144-file packs already hit `1800s`; `900`–`1200` is sufficient for small/incremental runs — always prefer incremental/SHA-256 cached GLB imports such as `-ReusePackedMeshes` so single-mesh tweaks do not re-import unchanged assets) using PowerShell array syntax `& .\tools\cp_lock.ps1 run ... -Command @("powershell.exe", ...)`. Never nest `cp_lock.ps1 run` inside an active `hold`.
4. **Strict Temp & Git Hygiene:** Keep donors, `.blend`, `.glb`, and CR2W JSONs strictly in `%TEMP%`. Commit only `bpy` scripts, `< 2 MB` QA PNGs, docs/catalogs, strictly 7-bit ASCII (no UTF-8 BOM) `tools/*.ps1`, and round-trip verified `.archive` + `.xl` deliverables with zero local paths, usernames, personal emails, or secrets.

## 2. Step-by-Step Authoring Pipeline

### Phase A — Donor Extraction & Exact Rig Measurement
1. Unbundle the target vehicle's `.ent`, `.app`, `.rig`, `ext01_body_01.mesh`, `ext02_*` bumpers/hood/trunk, all door panels (`door_*_a/b/c`), and wheel/tire meshes (`v_standard2_archer_quartz__ext01_wheel_fl_02.mesh` + `tire_fl_01.mesh` for standard 4-lug/tuner rims) into `%TEMP%\<work>\donors\`.
2. Export donor `.mesh` files to `.glb` via **`WolvenKit.CLI.exe export <files...> -o <glb_dir> -gp "<GameDir>"`** (`export` requires `-gp`; `import` forbids `-gp`!) and serialize `.app`, `.ent`, `.rig`, and donor paint `.mesh` files to JSON. Note: Phantom Liberty (`ep1`) vehicles like Hozuki live in `archive\pc\ep1\ep1_2_gamedata.archive`.
3. Measure exact `Base`-local coordinates from the `.rig` (remember: `Base` bone has a non-zero `Z` offset such as `+0.270 m` on MaiMai or `+0.400 m` on Galena/Hozuki; offset all sub-parts by `bone_pos - Base_pos` in Blender, and ALWAYS mount preview bumpers on **`bumper_front_b` / `bumper_back_b`**, never `_a`!).

### Phase B — Reusable Wheel Pack Pattern (Single Static Mesh -> All 4 Corners)
1. Author rims as **0-bone static meshes** in the vanilla Archer Quartz wheel envelope:
   - Spin axis: local **`X`**; outboard face: **`-X`** (`X in [-0.272, +0.024 m]`); bead/lip radius **`R_bead = 0.267 m`**, **`R_lip = 0.299 m`** (flush inside vanilla `tire_fl_01.mesh`).
   - Do **not** include brake calipers (they live on separate non-spinning vanilla components).
   - Right-side vehicle slots (`FR`/`BR`) are pre-rotated `180 deg` around `Z` in the `.ent`/`.rig`, so one single `.mesh` works on all 4 corners and scales across vehicles via `.app` `visualScale`!
2. For widebody stance, adjust `localTransform.Position.x.Bits` (`1 m = 131072` ticks) on **both** `wheel_*` and `tire_*` components in the custom `.app` (e.g., MaiMai stock `+0.090 m` (`11796`) -> widebody `+0.048 m` (`6291`) = `+42 mm` outward track per side).
3. **Two-Piece Free-Spinning Spinners (`cb2079_spinner_{fl,fr,bl,br}`):** Mount the recessed barrel (`X_drum >= -0.176 m`, `R_bore = 0.255 m`) on `wheel_*` and the `(0,0,0)`-pivoted spinner face (`R_max <= 0.244 m`, `X_max <= -0.205 m`, audited `>= 6 mm` radial / `>= 8 mm` axial across `0..360 deg`) on non-spinning `vehicle_slots :: brake_{front,back}_{left,right}`. Always compute exact `SE(3)` slot delta from `.rig` + `.ent` (`break_front_left` is `-0.080 m` from `wheel_front_left`, `swingarm_back_left` is `+0.001 m` from `wheel_back_left`, and right-side `brake_*_right` slots are **unrotated**, requiring `Yaw = 180 deg` + negated X `Bits` and right-side REDscript quaternion `(0, +sin(a/2), cos(a/2), 0)`).

### Phase C — Body-Hugging Widebody, Aero & Spoilers
1. **Body-Raycasted Overfenders:** Build a `BVHTree` over combined donor `body + bumpers + doors`, raycast inward along the arch angle to sample `x_body(theta)`, apply 2-pass neighbor smoothing, tuck inner flange `sec[0]` `-28 mm` inside the body skin, flare `+65 mm` outward, and keep arch outer crown below the fender/hood beltline so it never floats.
2. **CrystalCoat Paint Inheritance:** Put painted overfenders/ducktail faces on material slot 0 (`urban_04` or chassis's `player_01` paint slot) and pack UV0 into a solid-paint region of the donor body `mlmask` (e.g., `u in [0.08, 0.24], v in [0.58, 0.74]`). Put matte carbon, billet metal, titanium rivets/exhausts, and emissives on slots `1..N`.
3. **Mandatory `±30 deg` Steer x `+10 cm` Bump Clearance Gate:** In `bpy`, transform the front wheel + tire across all 6 `(steer in [-30°, 0°, +30°]) x (bump in [0 cm, +10 cm])` poses at widebody track offset and assert minimum BVH clearance `>= 10 mm` against the overfender before exporting.
4. **UV, Submesh Split & Tangents Export Gate (Critical!):**
   - Split every multi-material mesh by `material_index` into separate Blender objects named **`submesh_00_LOD_1`, `submesh_01_LOD_1`, ...** (1 material per object — a single multi-material object collapses to 1 CR2W chunk!).
   - Triangulate every submesh (`bmesh.ops.triangulate`), keep `<= 2` UV layers (`UVMap`, `UVMap_1`), export via `bpy.ops.export_scene.gltf(..., export_tangents=True)`, and **assert every exported glTF submesh stays `< 58,000` vertices** (REDengine/WolvenKit enforces a hard 16-bit `65,535` vertex-index cap per submesh *after* glTF UV/sharp-normal splitting; catching overflow inside Blender takes ~5s instead of failing 8 minutes into WolvenKit import with exit `3`).
   - For engine-bay toggle props (e.g. `cb2079_ecu_laptop`), place feet on `Z = 0` facing `+Y`, add as `entMeshComponent` with `isEnabled = 0`, `LODMode = AlwaysVisible`, bound to `vehicle_slots :: Base` with exact per-chassis engine-bay `Position`/`Orientation`.

### Phase D — Mandatory Visual QA Gate
Render and **visually inspect directly** (`read_file`) before packing:
- `wheels_pack_render.png`: 2x2 close-ups of each rim seated inside the vanilla tire (zero bead gap).
- `<chassis>_<kit>_turnaround.png`: 2x2 `Front | 3/4 | Side | Back` turnaround with full donor body + bumpers + lower doors (`_a/_b/_c`) + spaced wheels.
- `<chassis>_<kit>_clearance.png`: 2x2 close-ups of `+30°/+10cm` steer-bump, `-30°/+10cm` steer-bump, and rear 3/4 wing/ducktail/diffuser fitment.
- Keep every committed PNG `< 2 MB`.

### Phase E — Patch 2.51 CR2W Import, Crash Guards & Round-Trip Verification
1. Import GLBs with **`WolvenKit.CLI.exe import <file.glb> -o <out_dir> -k` WITHOUT `-gp`** over a matching 0-bone donor template `.mesh`.
2. Patch every custom `.mesh` JSON:
   - Clear **`preloadLocalMaterialInstances = @()`**, **`preloadExternalMaterials = @()`**, **`externalMaterials = @()`** (prevents `Cyberpunk2077.exe+0xDA3207` OOB crash).
   - For painted parts, clone the exact `multilayer_vehicle_destruction.mi` local material instance (preserving `CoatLayerMin = -1`, `CoatLayerMax = 21`) from vanilla donor `body_01.mesh`.
   - For carbon/metal/emissive slots, build clean **`engine\materials\metal_base.remt`** (NEVER `base\materials\metal_base.remt`, which does not exist and renders 100% invisible!) local material instances with explicit `BaseColor`/`Metalness`/`Roughness` (`engine\textures\small_white.xbm`), `Normal` (`engine\textures\small_flat_normal.xbm`), and `Emissive` (`engine\textures\small_white.xbm` when emissive) texture refs.
3. Patch every custom `.app` JSON (cloned from `player_01`):
   - **Strip `entAppearanceProxyMeshComponent`**, zero `proxyMesh.DepotPath`, and clear `parametersBuffer.parameterBuffers = @()` (prevents baked proxy z-fighting).
   - Set **`LODMode = "AlwaysVisible"`**, **`forceLODLevel = 0`**, **`autoHideDistance = 120`** on all custom `.mesh` components (both `components[i]` and `compiledData.Data.Chunks[i]`).
   - Allocate fresh `parentTransform` `HandleId`/`HandleRefId` pairs (`> maxHandleId + 100`) bound to `vehicle_slots :: Base`, assign unique 64-bit CRUIDs, and rebuild `CruidDict`, `resolvedDependencies`, and `entVisualControllerComponent.appearanceDependency`.
4. Patch the target `.ent` preserving **100% of vanilla appearances** and appending custom appearances. Enforce the hard Patch 2.51 **`<= 235` total component budget** per `VehicleObject` (`.ent` + `.app` + ArchiveXL `resource: patch:` combined must stay below REDengine's 256-slot `TStaticArray<IComponent*, 256>` limit to avoid `Cyberpunk2077.exe+0x181043A` spawn AV; see `../cp-devkit/docs/REDENGINE_251_QUIRKS.md` §10).
5. Write valid ArchiveXL 1.29.0 `.xl` (`resource: scope:` named scope lists) and pack via `WolvenKit.CLI pack`.
6. **Mandatory Round-Trip Verify:** Unpack the packed `.archive`, re-serialize every `.mesh`, `.app`, and `.ent` to JSON, and assert all crash guards, CrystalCoat fields, proxy stripping, LOD0 flags, and appearance counts pass `N/N`.
