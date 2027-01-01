<!-- cp-devkit Kimi domain rules: begin -->
## CP2077 Kimi Domain Routing

- **Vehicle visual mods (`cp2077-blender-car`):** For Cyberpunk 2077 rims, wheels, tires, spinners, widebody kits, spoilers, aero parts, or WolvenKit vehicle `.mesh`/`.app`/`.ent` work, invoke the `cp2077-blender-car` skill and read `../cp-devkit/docs/REDENGINE_251_QUIRKS.md` plus `../cp-devkit/docs/VEHICLE_251_QUIRKS.md` before editing. Read the workspace `AGENTS.md` and applicable fitment, live-harness, and architecture docs. For pipeline work, invoke `/skill:pi` and give `pi-coordinator` only the document paths relevant to that stage.
- **Character and outfit mods (`cp2077-blender-char`):** For heads, facial cyberware, hair, outfits, UV baking, or hard-surface exoskeletons via Blender MCP, invoke the `cp2077-blender-char` skill and read the workspace `AGENTS.md`, `docs/BLENDER_CHAR_STEERING.md`, `../cp-devkit/docs/REDENGINE_251_QUIRKS.md`, and timeshare guidance as applicable.
- **Timeshare and verification:** Follow `tools/cp_lock.ps1`, `%LOCALAPPDATA%\cp_broker`, `AGENTS.md` save-journal rules, numeric-first fitment gates, and atomic live probes. `pi-verify` handles visual QA; `pi-author` never reads QA screenshots.
- **Parallel layouts:** Antigravity uses `~/.gemini/config` and `../cp-devkit/{skills,agents,rules}`. Kimi uses `~/.kimi-code` and `../cp-devkit/.kimi`. Use only the paths for the current runtime. Pipeline workers are the installed `pi-*` custom agents; `@author` and `@verify` in older documents are role labels routed by `pi-coordinator`.
<!-- cp-devkit Kimi domain rules: end -->
