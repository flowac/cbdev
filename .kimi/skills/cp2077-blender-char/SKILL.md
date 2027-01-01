---
name: cp2077-blender-char
description: End-to-end Blender MCP + WolvenKit workflow and battle-tested engineering patterns for authoring Cyberpunk 2077 custom characters, heads, facial cyberware, kitbashed hair cards, tailored outfits, UV-baked textures, and hard-surface exoskeletons with zero-stretch ragdoll skinning.
---

# Cyberpunk 2077 Character & Outfit Authoring (Blender MCP + WolvenKit)

A practical playbook distilled from live Blender 5.x + `i_scene_cp77_gltf` + WolvenKit CLI production runs. All techniques use **100% vanilla CP2077 donor meshes + procedural `bpy`/`bmesh`/NumPy scripts**.

> **Kimi runtime notes:** This is the Kimi-specific copy under `cp-devkit/.kimi`; the Antigravity skill and standalone `2076-chars` copy remain separate. Use `Read` for files and images and `Bash` for shell commands. Relative `../cp-devkit` references are resolved from the CP2077 workspace root.

## Recommended Relative Workspace Layout

```text
./
├── glb/          # Extracted vanilla donor GLBs (head, hairs, outfits, mecha)
├── scripts/      # Reproducible Python build scripts (one per asset/character)
├── blend/        # Versioned .blend checkpoints
├── out_glb/      # Exported CP2077-ready GLBs
├── out_tex/      # Baked 1024x1024 UV albedo PNGs (for .xbm conversion)
└── renders/      # Multi-angle turnaround sheets for visual QA
```

Pass the game directory via CLI parameter/env var (`GAME_DIR`) rather than hardcoding paths.

---

## 1. Blender MCP & CP2077 Export Essentials

1. **Safe Scene Reset (Never Reset Factory Settings):**
   Never call `bpy.ops.wm.read_factory_settings()` — it disables the MCP server and CP2077 addon. Remove objects, non-root collections, and orphan datablocks (`meshes`, `armatures`, `materials`, `cameras`, `lights`, `curves`, `images`) manually.
   - **Host Timeshare (`../cp-devkit/tools/cp_lock.ps1`):** Acquire `..\cp-devkit\tools\cp_lock.ps1 hold -LockProfile blender_mcp_session -Worktree "." -AcquireTimeoutSeconds 600 -MaxRunSeconds 900` for interactive Blender MCP sessions (respects `HUMAN_PAUSE` exit `20` and Option 1 direct-launch unmanaged `Cyberpunk2077.exe` + 30s post-exit human cooldown exit `21`); use `-LockProfile blender_headless_cpu` for batch `--background` runs and `-LockProfile wkit_export_import` for WolvenKit CLI jobs (both run unimpeded during human play). Never nest `cp_lock.ps1 run` inside an active `hold` lease.
2. **Coordinate System:**
   - `+Y` = Front, `-Y` = Back, `+Z` = Up.
   - `+X` = Character's **Right** (viewer's left in Front render).
   - `-X` = Character's **Left** (viewer's right in Front render).
3. **CP2077 GLB Export (`bpy.ops.export_scene.cp77_glb`):**
   - **Max 2 UV channels:** Trim `while len(m.data.uv_layers) > 2` and rename to `UVMap` and `UVMap_1` to prevent `No TEXCOORD channel remains for 'Float2'` errors.
   - **Submesh naming:** Name exported meshes sequentially `submesh_00_LOD_1`, `submesh_01_LOD_1`, … matching material slot order in the target template `.mesh`.
   - **Shape keys on clothing:** Remove shape keys (`obj.shape_key_remove(kb)`) on vanilla garments before modifying `bmesh` vertices; otherwise Blender keeps evaluating original shape-key coordinates.
   - **Strip stale donor weights:** Always strip `bm.verts.layers.deform` from donor `bmesh`es before `bm.to_mesh(me)` when building new vertex groups; leftover donor group indices silently alias onto newly created groups.

---

## 2. Heads, Faces & Hard-Surface Facial Cyberware

- **Preserve Vanilla Basehead Topology (`h0_000_pwa_c__basehead` / `pma`):**
  Never sculpt or retopologize from scratch — doing so breaks the JALI facial rig, eye blinks, lipsync, UV0/UV1 skin maps, and neck seamfix. Apply smooth analytical displacement fields multiplied by:
  - Neck-seam lock: `w_neck = smoothstep(1.540, 1.575, z)`
  - Eye-socket protection around `(|x| = 0.031, y = 0.056, z = 1.690)`
  - Apply the **exact same vertex deltas** to every `shape_keys.key_blocks` entry and to brows/eyelashes/makeup overlays.
- **Masked Actors — Never Delete the Biological Nose:**
  Keep the basehead nose intact and widen the mask nose bridge slightly to conceal it cleanly. Deleting/flattening the basehead nose creates visible hollow gaps at grazing camera angles if the mask rim shifts.
- **Hard-Surface Masks & Multi-Optic Implants:**
  - Model directly around an imported basehead `BVHTree` so cheek/jaw contours sit flush.
  - Skin rigid lower-face masks to `Head` (`1.0`).
  - Use `EDGE_SPLIT` (36°) for crisp faceted anime/cyberware shading and assign separate submeshes/material slots for main shell, recessed panel seams/vents, and metallic fastener pins.
  - For multi-optic implants, align the center optic level with the biological eye and blend flesh-tone borders around the housing.

---

## 3. Hair Kitbashing, Hood Clearance & `.hp` Profiles

- **Kitbash Vanilla Hair Cards:**
  CP2077 hair uses anisotropic alpha-tested cards, not solid meshes. Combine vanilla hair donors (`hh_043` modern bob for sleek straight bobs/blunt bangs, `hh_081` wispy bangs, `hh_106` pigtails, etc.) by separating connected vertex islands (`get_connected_islands(bm)`).
- **Avoid Fragile Custom `dyng_*` Rigs:**
  Strip donor `dyng_*` bones from the hair armature and skin cleanly to `Head`, `Neck1`, and `Neck` (100% `Head` above `Z = 1.565`, smooth falloff to `Neck1`/`Neck` below). Remove unused `hair_dangle` components in the target `.app`.
- **Mirroring Hair Islands Safely:**
  To flip bang sweep direction or fill sparse temple gaps, mirror `v.co.x = -v.co.x` and **immediately reverse face winding** (`bmesh.ops.reverse_faces`) so normals stay outward.
- **Straight Horizontal vs. Swept Bangs:**
  Clamp lower bang tips onto a clean horizontal plane (`Z ≈ 1.708–1.712` for eyebrow-clearing mini-bangs, `Z ≈ 1.694–1.698` for full eyebrow-skimming blunt bangs) and keep cheek curtains snug above `Z = 1.65` to avoid temple holes.
- **Hood-Fitted Hair Cage (Zero Clipping, Zero Baldness):**
  Import the actual hood mesh into Blender, raycast outward from skull center `C = (0, -0.020, 1.655)` across an `(elev, azim)` grid against `skull_bvh` and `hood_bvh`, take a conservative 3×3 min of `r_hood` / max of `r_skull`, and sandwich covered hair strictly in `[r_skull + 4 mm, r_hood - 12 mm]` while keeping front face-aperture bangs untouched.
- **Custom `.hp` Hair Profiles:**
  Patch a vanilla `CHairProfile` (`sampleCount = 127`) with custom `gradientEntriesRootToTip` and `gradientEntriesID` stops bound via `_master__long_bright.mi` for crisp multi-tone anime splits (e.g., pastel lilac crown → ice-blue mid → mint-cyan tips, or luminous pale blonde).

---

## 4. Garments, Form-Fitting Suits & Tailored Coats

### Measured Female Basebody Landmarks (`t0_000_wa_base__full`)
Always re-measure on your active donor, but these baseline landmarks prevent common alignment bugs:
- **Neck cylinder:** centered at `(0.0, -0.048..-0.056)`, radius `r ≈ 0.050 m`; chin starts `Z ≈ 1.57–1.58`.
- **Forearms (`submesh_09`):** angle ~40° forward (`|x|` up to `0.445`, `y ∈ [-0.083, +0.164]`). Build sleeves/cuffs along the arm axis or directly from vanilla `submesh_08 + submesh_09` — never slice with constant-X planes (causes cuff ruffles).
- **Knees/Calves (`submesh_04` / `05` / `06`):** leg centerline shifts outward/rearward (`|x| ≈ 0.144, y ≈ -0.078` at knee → `|x| ≈ 0.165, y ≈ -0.095` at ankle). Raycasting leggings from a hardcoded thigh `X` flips knee normals inside-out and clips!
- **Crotch split:** `Z ≈ 0.940`; natural high waist: `Z ≈ 1.10–1.15`; underbust cropped hem: `Z ≈ 1.18–1.22`.

### Form-Fitting Leggings, Bodysuits & Cropped Tops
- **Build Tight Leggings from Welded Vanilla Body Chunks (Zero Ragdoll Kinking or Ankle Gaps):**
  Shrinkwrapping baggy sweatpants (`l1_004`) opens unwelded crotch seams and leaves dropped-crotch artifacts. Instead, merge vanilla `submesh_02..06`, **immediately strip `bm.verts.layers.deform`** before `bm.to_mesh()` (otherwise concatenated chunks keep mismatched raw group indices, scrambling >80% of vertices into `>4` groups!), weld border seams (`remove_doubles`, `dist = 0.0025`), slice razor-straight waistband and ankle hems with `bmesh.ops.bisect_plane`, tuck the bottom ankle hem `~3 cm` cleanly inside the sneaker/boot collar (`Z = 0.068` with `+0.5 mm` radial push), push outward `+3.4 mm` on thighs/calves (tapering top 10 mm rim down to `+1.0 mm` against skin), and smooth-bridge the inner crotch outside `pelv_bvh`.
- **Core-Bone Weight Collapse & Template Pruning (Eliminates Floating Sleeves & Stray Fingertip/Head Leaks):**
  - Vanilla `t0_000_wa_base__full.glb` weights 75–90% of arm/leg vertices onto flat root-level deformation helper bones (`*_mscl_JNT`, `l_SHL_0_JNT`, `l_Wrist_*`, `l_thigh_*`, `l_calf_*`), and vanilla templates like `l1_004_wa_pants__sweatpants.mesh` retain stray `LeftHandIndex3`/`Head`/`Spine3` entries in `boneNames`.
  - When transferring weights to custom sleeves or pants:
    1. Strip `bm.verts.layers.deform` before `bm.to_mesh()` and call `dst_obj.vertex_groups.clear()` before assigning fresh weights.
    2. Collapse all muscle helper bones cleanly onto the exact core `woman_base` bones (`Spine*`, `Left/RightShoulder/Arm/ForeArm` for boleros/jackets; strictly the 10 lower-body bones `Hips, Spine, Spine1, Spine2, Left/RightUpLeg, Left/RightLeg, Left/RightFoot` for pants/leggings).
    3. Enforce strict left/right side isolation (`|x| > 0.155` on sleeves; `Z < 0.88` on legs), ramp ankle cuff weights smoothly from `LeftLeg`/`RightLeg` into `0.72 LeftFoot`/`RightFoot` across `Z = 0.068..0.155`, run 5–6 passes of topology-aware Laplacian weight smoothing, cap to `<= 4` groups per vertex, and normalize (`sum == 1.0`).
    4. Prune unused bone entries from the WolvenKit template `.mesh` (`boneNames`, `boneRigMatrices`, `boneVertexEpsilons` in lockstep) before `WolvenKit.CLI import -k`.
    5. **Post-export Pose Mode verification:** CP2077 `.mesh` GLBs import with flat unparented bones — temporarily parent the core hierarchy in `edit_bones` *after* exporting the GLB so you can lower arms `-46°` at her sides and flex knees `-75°` / ankles `±35°` to visually confirm zero sleeve detachment, zero knee kinking, and zero ankle gaps.
- **Tucking Multi-Layer Garments:**
  When layering tights under micro-shorts (or bodysuits under coats), taper the inner garment's radial offset smoothly inside the outer layer (`+1.4 mm` under `+3.8 mm`) and hide fully covered body chunks via `chunkMask`.
- **Cropped Hoodies & Sleeve Color Bands:**
  Use `bmesh.ops.bisect_plane` strictly on torso geometry (`|x| < 0.22`) for a razor-straight cropped hem. For clean sleeve rings perpendicular to angled A-pose arms, measure distance along the true arm axis `arm_s = (|x| - 0.20) * 0.72 + (1.42 - z) * 0.69` rather than world `Z`.

### Symmetric Zipped Long Coats & Tailored Collars
- **Pick Symmetric Donors:**
  Inspect vanilla coat symmetry before editing. Asymmetric combat coats (e.g., `t2_128_takemura`) have one-sided chest flaps, asymmetric lower lining flaps, and shoulder tabs. Use symmetric full-length donors (`t2_101_wa_jacket__long_coat`) when building symmetric zipped coats with native leg skinning.
- **Native Front Zip-Closure (No Pasted Center Slabs):**
  Measure the donor's front opening `edge_x(z)` and smoothly pull its *own* left and right front panels shut to `X = 0` above the crotch (`Z >= 0.94`, with `+1.2–1.4 cm` overlap safety behind a flush 3D center zipper submesh), leaving `Z < 0.94` open naturally into symmetric coat tails.
- **Prevent Unwelded Seam Cracks & Dirty Shoulders:**
  - Vanilla coats often have 150–200 unwelded UV-seam islands plus internal closed-torso lining and detached folded lapel overlays.
  - Delete detached folded lapel islands cleanly, trim lower-skirt inner lining below the crotch (`Z < 0.945`), and weld **only** coincident seam twins (`dist = 0.0008–0.0020 m` — never `>= 1 cm`, which collapses real faces!).
  - Compute smooth coat clearance against the smooth **basebody BVH** (`t0_000_wa_base__full`), never against a bumpy inner bodysuit with harness buckles/straps.
- **Seamless Collar Sizing (Avoiding "Neck-Brace", Rear-Shoulder Gaps & Back Holes):**
  - Measure the exact target landmark (e.g., mask chin bottom `Z`) and pre-sample `coat_pre_bvh` across all 360° at outer flange and inner shoulder-join radii (`r_flange`, `r_join`).
  - **Never clamp `z_b` below the rear-shoulder trapezius slope (`Z = 1.54–1.555` at `90°–150°` / `210°–270°`):** Doing so shrinks the collar inward *before* clearing the coat's shoulder opening (`r ≈ 0.085`), leaving a visible rear-shoulder gap. Instead, let the lower collar flange (`vf <= 0.30`) hug `coat_pre_bvh`'s exact raycast `Z` contour and tuck `vf = 0` inward along **both** `-Z` and `-radial` (`r_inward_tuck`) so steep upper-back walls completely conceal the bottom seam edge.
  - Keep inner collar lining starting at shoulder-rim height (`z >= z_join - 4 mm`) so it never pokes through the coat back, sweep the back collar taller than the front rim while sitting cleanly **inside** bob hair, and verify with a dedicated zoomed **rear-3/4 shoulder close-up**.
- **Single-Submesh Under-Garments Under Zipped Coats:**
  - Inspect vanilla donor chunk counts before pairing garments under a tight coat: full bodysuits like `t1_022_wa_full__body_suit.mesh` are single-submesh (`1 chunk/LOD`), so bulky chest/shoulder harnesses cannot be hidden via `chunkMask` without hiding the legs too. Under a fully zipped long coat, pair with dedicated waist-down fitted pants designed to tuck into tall boots (e.g., `l1_050_wa_pants__high_boots.mesh`) and hide covered torso skin via body `chunkMask`.

---

## 5. 3D-to-UV Texture Baking & True Matte Fabric PBR

- **Sharp 3D-to-UV Rasterizer:**
  Bake 1024×1024 UV albedo PNGs by rasterizing each UV triangle with barycentric-interpolated 3D world `(x, y, z)` and vertex normals, then run 3 passes of neighbor dilation bleed to prevent UV seam fringes.
- **Cylindrical UV Seam Unwrap Fix (Crucial for Leg Stripes!):**
  Place `ang = 0` (outer lateral seam) dead-center in each leg UV island and the `±π` seam on the inner leg. For any face straddling the `±π` seam (`max(u_loc) - min(u_loc) > 0.5`), shift `u_loc < 0.5` by `+1.0` inside a `0.04` UV island gutter — otherwise stretched inner-leg triangles cross `u_loc = 0.5` and overwrite outer stripes!
- **Avoid UV Overlap Bleed:**
  - Bake only the main garment submesh (never mix trim submeshes sharing UV space into the same bake).
  - Give any procedurally added geometry (collars, panels) dedicated non-overlapping UV patches, and restrict dark inner-lining masks strictly to visible interior regions (e.g., open lower skirt `z < 0.90` & `dot_out < -0.50`) so dark lining never paints smudges onto overlapping shoulder UVs.
- **Matte Woven Fabric vs. Plastic/Rubber Look:**
  - Set `Metallic = 0.0`, `Roughness = 0.90–0.94`, low specular (`0.12–0.16`), soft cloth sheen (`0.22–0.28`).
  - **Never** use macro 3D sine-wave weaves (`sin(x * 420)` creates ~1.5 cm carbon-fiber checkerboard patterns). Use clean solid matte color + ultra-fine 1-pixel UV noise (`±2 RGB`).

---

## 6. Hard-Surface Exoskeletons & Zero-Stretch Ragdoll Skinning

- **Angular Military Kitbashing:**
  Combine faceted vanilla vehicle/mech donors (Basilisk, Manticore, Surveyor, Smasher) with `EDGE_SPLIT` (36°) hard-surface normals and true hollowed 3D recessed ducts/louver vanes rather than flat emissive boxes. Separate painted metallic hardware (`orange_metal`, non-emissive) from true emissive LED slots (`glow_red`, `glow_green`).
- **Destructible Sub-Parts:**
  Export destructible modules (e.g., 4 independent thruster pods) as separate `.mesh` assets rigged rigidly to `Spine3` or `Hips` so gameplay scripts can disable/detach them individually.
- **Component-Tagged Rigid Skinning (Eliminates Ragdoll Stretching):**
  1. **Never use world-space box cutoffs** (`if |x| > 0.44 and z > 0.90`) for mechanical arms/hands — lower forearm/wrist/finger vertices fall through to `Spine2`/`Hips` and stretch across the torso under ragdoll.
  2. **Never split an offset rigid mechanical arm across `Arm` / `ForeArm` / `Hand`:** A rigid cyber-arm offset 20–30 cm from the human elbow/wrist pivot will tear open by 40+ cm when the joint bends 70° in ragdoll.
  3. **Tag every rigid assembly via a `bmesh` int vertex layer (`bone_tag`)** before `bm.to_mesh(me)` (automatically preserved as `Mesh.attributes["bone_tag"]` across `EDGE_SPLIT`), strip all donor `bm.verts.layers.deform`, and map each tag to **one single bone**:
     - Shoulder cowls → `LeftArm` / `RightArm`
     - Entire mechanical arm/wrist/hand + forearm blade-shields → `LeftForeArm` / `RightForeArm`
     - Hip thruster nacelles, pelvis, drop-keel, ab pistons → `Hips`
     - Dorsal monoliths, back chassis, hydraulics → `Spine3`
     - Leg exo plates → `LeftUpLeg`/`RightUpLeg`, `LeftLeg`/`RightLeg`
  4. **Mandatory Automated Ragdoll Stress Test:**
     In the export script, pose `Spine2`, `Spine3`, `Left/RightArm`, `ForeArm`, `Hand`, and legs to extreme multi-axis angles (`±55°–75°`), evaluate the depsgraph mesh, and assert:
     - `stale_groups == 0`
     - `unweighted_verts == 0`
     - `max_edge_stretch == 1.000` across every rigid submesh!

---

## 7. WolvenKit Import, Packing & QA Checklist

1. **Import GLBs (Flag Hygiene!):**
   - Run `WolvenKit.CLI import <file.glb> -o <out_dir> -k` with the matching vanilla template `<file.mesh>` staged beside `<file.glb>` in `<out_dir>`.
   - **Do NOT pass `-gp` / `--gamepath` to `WolvenKit.CLI import`** — `import` treats extra flags as positional input paths and fails (`Input path does not exist`). Reserve `--gamepath <GAME_DIR>` strictly for `WolvenKit.CLI export` (e.g., `.xbm` → `.png`).
2. **Material, Submesh & Texture Wiring:**
   - Inspect the exact submesh count and order inside every exported `.glb` before wiring the patcher so multi-slot assets (e.g., 2-slot leotard + crimson trim, 2-slot shorts + leggings, 2-slot coat + zipper, 5-slot exoskeleton) match 1:1 with `materialEntries` and `chunkMaterials`.
   - Convert baked 1024×1024 PNGs to `.xbm` textures and bind via **`engine\materials\metal_base.remt`** (NEVER `base\materials\metal_base.remt`, which does not exist and renders 100% invisible in-game!) with explicit `BaseColor`/`Metalness`/`Roughness` (and `Emissive` when emissive) texture refs (`engine\textures\small_white.xbm` or custom `.xbm`) plus `Normal` (`engine\textures\small_flat_normal.xbm`), using `BaseColorScale = (1,1,1,1)`, `MetalnessScale = 0.0`, `RoughnessScale = 0.88–0.94` for matte cloth or `0.38 / 0.30` for satin painted metal.
   - For simple re-textured vanilla shoes/garments (4 native LODs intact), clone the vanilla `.mesh` directly and swap only the target local material index to the custom `.xbm` instead of re-importing a LOD0-only mesh.
3. **Component Visibility & `chunkMask`:**
   - Verify body `chunkMask` explicitly matches exposed skin zones across all 4 LODs (e.g., neck + bare belly + hands `0,1,2,10` for cropped hoodies; bare chest/neck/abs `0,1,2` for open-chest exoskeletons; neck + hands `1,10` for fully zipped long coats).
   - Match custom kitbashed hair's `hair_dangle` rig/animgraph to its donor family (e.g., `hh_043_wa__modern_bob_dangle_skeleton.rig` for `hh_043`-based bobs).
   - Set `LODMode = AlwaysVisible`, `ForceLODLevel = 0`, and `AutoHideDistance >= 50` on every LOD0-only custom mesh so nothing vanishes at medium distance.
4. **Verify End-to-End:**
   - Run round-trip archive unpack + CR2W schema/material/path verification and automated compile/self-test suites.
   - Visually inspect both neutral poses and ragdoll/animation states in-game.
