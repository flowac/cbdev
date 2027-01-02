<!-- HUMAN-ONLY ANALYSIS: Do NOT cite, read, or ingest this report in /pi, /skill:pi, or subagent briefs. -->
# Pipeline Cache Hit, Quota Burn & Iteration-per-Feature Analysis (Project History: Stages 0–5)

> **Audience**: Human architect / operator only. **Not to be consumed by coding agents** (kept outside `docs/` and unreferenced in `AGENTS.md`).  
> **Dataset**: `919` local Antigravity sessions (`2026-12-11` through `2027-01-01 19:49` local) + Git histories across `8` repositories (`Pipe-master`, `Kipe`, `cp-devkit`, `cb2076`, `cb2078`, `cb2079`, `2076-chars`, `2076-voices`).  
> **Token Metric Convention**: In Antigravity transcripts, `input_tokens` = **uncached** prompt tokens, `cache_read_tokens` = **cached** prompt tokens, total context per turn = `input_tokens + cache_read_tokens`, and `Cache Hit % = cache_read_tokens / (input_tokens + cache_read_tokens)`. A **cache eviction** is counted when a turn's `cache_read_tokens` drops below `50%` of the immediately preceding turn's context (when prior context `> 30K`).

---

## 1. Repository & Configuration State Snapshot (as of `2027-01-01`)

| Repo | Created | Commits | HEAD Commit | Role & Current Config State |
|---|---|---:|---|---|
| `Pipe-master` | `2026-11-05` | 19 | `d9f891e` | Generic `/pi` Swarm pipeline (`skills/pi`, `agents/*`, `rules/AGENTS.md`); SHA-256 mirrored into `cp-devkit` (`15/15` files verified by `install_config_links.ps1 -VerifyOnly`). |
| `Kipe` | `2027-01-01` | 3 | `c5a37bc` | Parallel Kimi Code generic `/skill:pi` mirror (`~/.kimi-code`); aligned with Stage 5 self-testing per-item authors + final gate. |
| `cp-devkit` | `2026-12-26` | 49 | `e02b133`* | Shared CP2077 Patch 2.51 timeshare (`cp_lock.ps1`), unified deployer (`deploy_to_gamedir.ps1`), `CpGitlCommon.psm1`, `Compare-CpPng.ps1`, `check_repo_hygiene.ps1`, `CpDevkitIntroSkip`, and shared `docs/*.md` (`*3` dirty working-tree files from concurrent `cb2076`/`cb2078` ratchet removals). |
| `cb2076` | `2026-12-12` | 58 | `b726919`* | *Edgerunners 2076* main quest/endgame mod; `*F1–F4` Codeware `1.23.1` + Audioware `1.12.3` migration & `scenarios/*.lua` sharding complete in worktree, paused at `F5` Attempt `2/4`. |
| `cb2078` | `2026-12-25` | 30 | `0b5f827`* | *Edgerunners 2078* post-ending 4-act mod; `*F1–F4` Codeware `1.23.1` + Audioware `1.12.3` + 3-mod co-install + 43-clip VO complete in worktree, paused at `F5` Attempt `4/4` (`S0` vs `S1` fixture decision). |
| `cb2079` | `2026-12-25` | 88 | `54f9c67` | *Edgerunners 2079* vehicle/pursuit/horn mod; first mod on Codeware `1.23.1` + Audioware `1.12.3` (Horns M3 `be00265`), hygiene onboarded and pushed clean. |
| `2076-chars` | `2026-12-25` | 7 | `e25a857` | Blender character/outfit authoring repo (`cp2077-blender-char`), hygiene & Kimi coexistence synced. |
| `2076-voices` | `2026-12-25` | 5 | `188ea04` | Chatterbox / FrenchVanilla voice-line generation repo, hygiene & Kimi coexistence synced. |

### Active Stage 5 Model Pins
- **Antigravity `/pi`**: `ingest` = `gemini-helium-high`, `plan` = `gemini-4-carbon-high`, `red-team` = `claude-opus-5-5-medium` (session override to `gemini-4-carbon-medium` when Claude quota `< 5%`), `author-f<n>` = `gemini-4-neon-high`, `verify` = `gemini-4-neon-medium`, `monitor` = `gemini-helium-low`.
- **Kimi Code `/skill:pi`**: `pi-coordinator` / `pi-ingest` / `pi-verify` = `kimi-code/k3.2-flash` (`high`), `pi-plan` / `pi-author` = `kimi-code/k3.1-pro` (`high`), `pi-red-team` = `kimi-code/k3.1-pro-max` (`max`).

---

## 2. Evolutionary Stages of the Pipeline & Devkit Architecture

| Stage | Window (Local) | Key Commits (`Pipe-master` / `cp-devkit`) | Architecture, Config & Verification Regime |
|---|---|---|---|
| **Stage 0: Pre-`/pi` Monolith** | `2026-12-11` – `12-14` | `Pipe: 4bcbdb9` (`11-05`), `cb2076: 8b86882` (`12-12`) | Unbounded marathon sessions (`268–984` turns per worker), `515K–550K` context ceilings, ad-hoc manual testing, zero shared broker or guardrails. |
| **Stage 1: Early `/pi` (Hydrogen)** | `2026-12-15` – `12-18 14:03` | `Pipe: c0548d8`, `81cd802`, `a15c5aa` | First structured `/pi` Swarm (`ingest -> plan -> author -> verify`); Hydrogen High/Medium pins (`gemini-4-hydrogen-*`); source-first & playbook-first ingest rules; `AGENTS.md` consolidation. |
| **Stage 2: Helium & Multi-Repo Scale** | `2026-12-18 14:04` – `12-26 18:59` | `Pipe: 2ab70c6`, `ddd78d8`; `cb2078`/`cb2079`/`2076-*` created `12-25` | Switched Hydrogen -> Helium (`ingest: high`, `verify: medium`, `monitor: low`); `author` on `neon-medium`, `plan` on `neon-high`; `red-team` (`opus-5-5-medium`) invoked frequently; 5 new repos spun up on `12-25` without a shared host lock or shared GITL runner. |
| **Stage 3: `cp-devkit` Broker & Cold GITL** | `2026-12-26 19:00` – `12-28 19:59` | `Devkit: 65b11f8`..`f4f607a`; `Pipe: 896b182`, `c24ac8f` | Extracted canonical `cp_lock.ps1`, unified `deploy_to_gamedir.ps1`, `CpGitlCommon.psm1`, `CpDevkitIntroSkip` (`90s -> 21.3s` cold boot), `VEHICLE_251_QUIRKS.md`; upgraded `author` to `neon-high`, `plan` to `carbon-high`, `verify` to `neon-medium`. **Still ran cold per-scenario boots + monolithic `author <-> separate tester` ping-pong** (highest tester burn of the entire project). |
| **Stage 4: Warm GITL & Anti-Loop Guards** | `2026-12-28 20:00` – `01-01 06:56` | `Devkit: e89dd64`..`ef530d8`; `Pipe: 91ebf0a`..`5996947` | Added `-WarmServe`/`-WarmSend` (`2–8s` hot reload), Tier 1–4 numeric Blender fitment & pixel gates, pure in-RAM HUD hide (`848cb65`), `New-CpContactSheetPng`, `plan <= 10T` & `ingest <= 15T` caps, Mode A Red-Team skipped by default, Mode B forensic escalation (`3-strike -> 2-strike`, `4th` -> human), modular atomic scenarios, relaxed read floor (`< 800L` whole / `>= 400L` chunks). **Still single monolithic `author <-> separate tester`.** |
| **Stage 5: Self-Testing Per-Item Pipeline** | `2027-01-01 06:57` – Present | `Pipe: 56ead5e`..`d9f891e`; `Devkit: 80ff54e`..`e02b133`; `Kipe: c5a37bc` | Planner emits feature-grouped checklist; **one fresh self-testing `author-f<n>` per item** loops with Coordinator (runs own builds, warm probes & contact-sheet visual self-checks); Stage 5 `verify` becomes a lean final sign-off gate (failed-only rework/re-gate); shared `Compare-CpPng.ps1` + `check_repo_hygiene.ps1` + pre-commit hooks; Codeware `1.23.1` + Audioware `1.12.3` zero-REDmod migration. |

---

## 3. Historical Telemetry by Cohort & Stage (`915` Workers, Excl. `4` Long-Lived Coordinators)

> **Cohort Separation & Classification Hygiene**: All `gemini-helium-low` sessions are classified as `Monitor` (fixing earlier regex leakage where `monitor` prompts mentioning other worker names had inflated `ingest`/`verify`/`red-team` counts). Exploratory/audit workloads (`ingest`, `plan`, `red-team`, and `33` standalone ad-hoc/audit sessions) are strictly separated from code-execution feature authors (`author*`) and verification (`verify*`). Stage 5 further splits **Mod Feature Authors** (`cb2079-h3`, `cb2076-cw`, `cb2078-m1`, `n=18`) from short **Infra/Hygiene Authors** (`cp-devkit-hyg`, `cb2079-c79`, `n=5`) for an apples-to-apples feature comparison.

### 3.1 Clean Cohort Split: Feature Coding vs. Exploratory / Audit (All Stages Combined)

| Cohort | Scope | `n` | Total Turns | Avg T | Uncached In | Cached In | Output | Cache Hit % | Evict / 100T |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **Feature Code (`author*`)** | Mod feature implementation & self-tests | 113 | 8,678 | 76.8 | 77.01M | 2,085.28M | 14.46M | **96.44%** | **1.34** |
| **Infra/Hygiene Code (`author*`)** | Repo hygiene, hooks, tooling (`hyg`/`c79`) | 5 | 64 | 12.8 | 0.65M | 4.42M | 0.13M | 87.20% | 1.56 |
| **Verify Gate (`verify*`)** | Verification & final sign-off | 218 | 7,411 | 34.0 | 40.62M | 711.57M | 2.51M | 94.60% | 1.07 |
| **Explore: `ingest*`** | Codebase / doc context ingestion | 321 | 8,165 | 25.4 | 138.06M | 1,511.53M | 10.73M | **91.63%** | 2.33 |
| **Explore: `plan*`** | Architecture & checklist planning | 94 | 1,930 | 20.5 | 34.35M | 299.50M | 2.86M | **89.71%** | 3.78 |
| **Audit: `red-team*`** | Adversarial critique & forensic Mode B | 23 | 370 | 16.1 | 3.18M | 32.60M | 0.47M | **91.11%** | **0.00** |
| **Ad-hoc Explore / Audit** | Standalone non-swarm chats & audits | 33 | 1,579 | 47.8 | 18.23M | 353.93M | 2.74M | 95.10% | 2.98 |
| **Infra: `monitor*`** | Stall-check timers (`gemini-helium-low`) | 108 | 3,470 | 32.1 | 16.68M | 157.92M | 0.28M | 90.45% | 3.54 |
| *Coord (Mod Swarms, excl.)* | `coord-2076`, `coord-2078`, `coord-2079` | 3 | 6,087 | 2,029 | 84.35M | 1,516.59M | 5.41M | 94.73% | 4.60 |
| *Coord (Audit Chat, excl.)* | `coord-audit` (cross-repo architect/audit) | 1 | 721 | 721 | 12.39M | 118.66M | 1.18M | **90.55%** | **8.32** |

### 3.2 Stage-by-Stage Cache Hit Comparison: Feature Code vs. Exploratory / Audit

| Stage | Feature Code (`author*`) Hit % (AvgT, `n`) | Verify Gate (`verify*`) Hit % (AvgT, `n`) | Exploratory / Audit (`ingest`+`plan`+`red-team`+ad-hoc) Hit % (AvgT, `n`) | Monitor Hit % (AvgT, `n`) |
|---|---|---|---|---|
| **S0: Pre-`/pi` (Dec 11–14)** | 95.62% (`506.5T`, `n=2`) | 92.97% (`856.0T`, `n=1`) | 92.80% (`540.2T`, `n=6`) | — |
| **S1: Early `/pi` (Dec 15–18a)** | 95.35% (`45.1T`, `n=9`) | 78.69% (`13.5T`, `n=19`) | 93.30% (`28.3T`, `n=50`) | 71.56% (`14.5T`, `n=2`) |
| **S2: Helium Pre-Devkit (Dec 18b–26a)** | 95.93% (`73.8T`, `n=45`) | 88.19% (`16.0T`, `n=156`) | 92.11% (`21.3T`, `n=272`) | 81.89% (`19.8T`, `n=74`) |
| **S3: Cold GITL (Dec 26b–28a)** | **97.41%** (`97.3T`, `n=21`) | 97.02% (`123.2T`, `n=21`) | **87.15%** (`10.7T`, `n=63`) | 94.49% (`63.0T`, `n=22`) |
| **S4: Warm GITL Old Loop (Dec 28b–Jan 1a)** | **96.86%** (`63.8T`, `n=18`) | 97.10% (`65.2T`, `n=18`) | **86.60%** (`12.6T`, `n=58`) | 94.24% (`53.6T`, `n=7`) |
| **S5: Self-Test Per-Item (Jan 1b+)** | **96.57%** (`41.3T`, `n=18`)* | **91.57%** (`15.0T`, `n=3`) | **82.57%** (`8.9T`, `n=22`) | 93.22% (`73.0T`, `n=3`) |

*\*Excludes `5` short Stage 5 Infra/Hygiene authors (`87.20%` hit, `12.8T`). Exploratory/Audit cache hit naturally drops in S3–S5 (`92% -> 82.6%`) because tight turn caps (`<= 15T` ingest, `<= 10T` plan) mean workers spend most of their few turns loading **new** uncached files and exit immediately rather than carrying context across 25+ turns.*

### 3.3 Iteration-per-Feature & Cache Metrics by Swarm Role Across Stages

#### Feature-Coding Authors (`author*`) — Core Implementation Cost per Worker / Feature Item

| Stage | Primary Model | `n` | Avg Turns | Avg Unc In | Avg Cached In | Avg Out | Hit % | Avg Peak Ctx (Max) | Evictions |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **S0** | `neon-medium` | 2 | 506.5 | 6,047K | 132,051K | 673.8K | 95.62% | 514K (514K) | 29 |
| **S1** | `neon-medium` | 9 | 45.1 | 302K | 6,183K | 64.7K | 95.35% | 204K (319K) | 4 |
| **S2** | `neon-medium` | 45 | 73.8 | 692K | 16,289K | 114.9K | 95.93% | 272K (523K) | 55 |
| **S3** | `neon-medium`/`high` | 21 | **97.3** | 662K | **24,859K** | **157.3K** | 97.41% | 341K (520K) | 16 |
| **S4** | `neon-high` | 18 | 63.8 | 564K | 17,412K | 156.5K | 96.86% | **367K** (526K) | 9 |
| **S5 (Mod Feature Only)** | `neon-high` | 18 | **41.3** | **389K** | **10,948K** | **68.8K** | **96.57%** | **307K** (508K) | **3** |
| *S5 (Infra/Hygiene Only)* | `neon-high` | 5 | *12.8* | *130K* | *884K* | *26.8K* | *87.20%* | *100K (118K)* | *1* |

- **S4 -> S5 Mod-Feature-Only delta (apples-to-apples, excluding `hyg`/`c79`)**: Turns **`-35.3%`**, Uncached In **`-31.0%`**, Cached In **`-37.1%`**, Output **`-56.0%`**, Avg Peak Context **`-16.3%`**, while holding **`96.57%`** feature cache hit rate (`-0.29pp` vs S4).
- **S3 -> S5 Mod-Feature-Only delta (Cold GITL Old Loop -> Warm GITL Self-Test Per-Item)**: Turns **`-57.6%`**, Cached In **`-56.0%`**, Output **`-56.3%`**.

#### Verify / Tester (`verify*`) — Verification & Sign-Off Overhead

| Stage | Primary Model | `n` | Avg Turns | Avg Unc In | Avg Cached In | Avg Out | Hit % | Avg Peak Ctx (Max) | Evictions |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **S0** | `hydrogen-medium` | 1 | 856.0 | 13,889K | 183,600K | 185.8K | 92.97% | 515K (515K) | 50 |
| **S1** | `hydrogen-medium` | 19 | 13.5 | 77K | 285K | 4.2K | 78.69% | 37K (49K) | 4 |
| **S2** | `helium-medium` | 156 | 16.0 | 76K | 567K | 4.8K | 88.19% | 41K (198K) | 10 |
| **S3** | `helium-med`/`neon-med` | 21 | **123.2** | **420K** | **13,677K** | **41.4K** | 97.02% | 156K (379K) | 13 |
| **S4** | `neon-medium` | 18 | **65.2** | 238K | **7,960K** | 32.4K | 97.10% | 143K (357K) | 2 |
| **S5** | `neon-medium` | 3 | **15.0** | **110K** | **1,200K** | **11.5K** | 91.57% | **104K** (164K) | **0** |

- **S4 -> S5 verify delta**: Turns **`-77.0%`**, Cached In **`-84.9%`**, Output **`-64.5%`**, Evictions **`0`**. (S1/S2 low turns reflect pre-GITL offline checks; S3–S5 reflect full live GITL + visual QA verification.)

#### Exploratory, Audit & Monitor Roles (Fixed: `helium-low` Monitors Separated)

| Role | S1 AvgT | S2 AvgT | S3 AvgT | S4 AvgT | **S5 AvgT** | S5 Model | S5 Hit % | S5 Avg Peak | Key Guardrail Effect |
|---|---:|---:|---:|---:|---:|---|---:|---:|---|
| **`ingest`** (Explore) | 30.0 | 16.2 | 11.8 | 9.3 | **9.1** | `helium-high` | **82.89%** | 203K | `<= 15T` cap cut turns `-70%` vs S1 (`-23%` vs S3). |
| **`plan`** (Explore) | 20.9 | 24.5 | 11.1 | 10.1 | **8.4** | `carbon-high` | **81.28%** | 206K | `<= 10T` + no `run_command` cut turns `-66%` vs S2. |
| **`red-team`** (Audit) | — | 19.8 | 13.5 | 13.3 | **8.5** | `opus-med`/`carbon-med` | **83.07%** | 100K | Mode A default-skip + Mode B 2nd-failure trigger cut turns `-57%` vs S2. |
| **`monitor`** (Infra) | 14.5 | 19.8 | 63.0 | 53.6 | **73.0** | `helium-low` | **93.22%** | 86K | Still fires `58–81` turns on `1.5–2h` swarms despite `180s/300s` backoff. |

---

## 4. Stage 5 Deep Dive: Per-Swarm & Per-Feature Breakdown (`2027-01-01`)

### 4.1 All 5 Stage-5 Swarms Executed Today (Workers Only, Excl. Coordinator)

| Swarm | Scope | Items | Workers (A / V) | Total Turns (A / V) | Uncached In | Cached In | Output | Hit % | Status |
|---|---|---:|---|---:|---:|---:|---:|---:|---|
| **`cb2079-h3`** | Horns Milestone 3 (Codeware + Audioware + SFX + UI) | 6 (+1 rework) | 14 (7 / 1) | 358 (222 / 26) | 4.38M | 69.96M | 494.9K | 94.11% | **PASS** |
| **`cp-devkit-hyg`** | Shared repo hygiene + `Compare-CpPng.ps1` + hooks | 3 | 8 (3 / 1) | 85 (41 / 11) | 1.36M | 7.19M | 182.7K | 84.08% | **PASS** |
| **`cb2079-c79`** | `cb2079` hygiene onboard + PS5.1 `-Json` fix | 2 | 6 (2 / 1) | 49 (23 / 8) | 0.55M | 2.79M | 72.3K | 83.60% | **PASS** |
| **`cb2076-cw`** | Codeware `1.23.1` + Audioware `1.12.3` + GITL overhaul | 5/9 done | 11 (5 / 0) | 365 (239 / 0) | 3.67M | 81.35M | 479.7K | **95.69%** | Paused (`F5` 2/4) |
| **`cb2078-m1`** | Codeware `1.23.1` + Audioware `1.12.3` + 3-mod + GITL | 5/7 (+f5b) | 12 (6 / 0) | 410 (283 / 0) | 3.67M | 78.04M | 598.8K | **95.51%** | Paused (`F5` 4/4) |

### 4.2 Per-Feature Author Telemetry (`cb2076-cw` & `cb2078-m1`, All on `gemini-4-neon-high`)

| Repo | Worker | Feature Scope | Min | Turns | Unc In | Cached In | Out | Hit % | Peak Ctx | Evict |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `cb2076` | `author-cw-f1` | Dep plumbing, Check 0.4/1, zero-REDmod indexer | 7.3 | 22 | 215.3K | 3,191.8K | 46.4K | 93.7% | 193.8K | 0 |
| `cb2076` | `author-cw-f2` | Shard `scenarios.lua` (4.7KL->17 files), in-RAM HUD/crowd | 17.4 | 52 | 448.3K | 16,437.8K | 78.5K | 97.3% | **408.0K** | 0 |
| `cb2076` | `author-cw-f3` | Codeware `InkSystem` + `Localization` + FinalBoards gate | 16.9 | 65 | 852.1K | 21,974.2K | 73.3K | 96.3% | **438.3K** | **1** |
| `cb2076` | `author-cw-f4` | 61-slot dual-pack Audioware VO + retire `.bnk`/`.wem` | 27.0 | 48 | 437.4K | 14,195.1K | 86.2K | 97.0% | **405.2K** | 0 |
| `cb2076` | `author-cw-f5` | UI clicks, `DialogChoiceHubs` (`OnAction` bugfix), SMS | 34.3 | 52 | 437.6K | 15,549.8K | 91.2K | 97.3% | **411.6K** | 0 |
| `cb2078` | `author-m1-f1` | Dep plumbing, 86 `.ogg` assets, 3-mod co-install, Check 0.4/1 | 8.0 | 33 | 235.7K | 4,529.6K | 57.0K | 95.1% | 210.4K | 0 |
| `cb2078` | `author-m1-f2` | Codeware `Localization` + `InkSystem` + Audioware REDscript | 7.1 | 30 | 298.8K | 5,896.6K | 59.9K | 95.2% | 286.5K | 0 |
| `cb2078` | `author-m1-f3` | Harness/runner overhaul + `scenarios.lua` sharding + smoke | 20.7 | 63 | 505.1K | 21,113.4K | 138.0K | **97.7%** | **435.5K** | 0 |
| `cb2078` | `author-m1-f4` | 43-clip dual-pack VO + pause/cutoff + `inkText` probes | 11.8 | 46 | 339.7K | 10,264.8K | 54.0K | 96.8% | 294.5K | 0 |
| `cb2078` | `author-m1-f5` | Act 1–2 zero-shortcut probes (4/7 PASS, 2/4 blocked) | 29.7 | 67 | 469.9K | 19,432.7K | 107.7K | 97.6% | **402.7K** | 0 |
| `cb2078` | `author-m1-f5b` | Post-red-team P1–P5 fixes + `S0`/`S1` `NoCombat` proof | 20.1 | 44 | 292.0K | 7,741.8K | 81.8K | 96.4% | 258.6K | 0 |

---

## 5. Honest Verdict: What Worked vs. Why Quota Still Drained

### What Definitively Worked
1. **Prompt cache stayed hot inside tight self-test loops**: Across `519` author turns in `cb2076` + `cb2078`, cache hit rate averaged **96.7%** with **only `1` mid-session eviction** (`author-cw-f3` turn 32, `353K`). Even `600s` (`10-min`) warm GITL / `cp_lock` pauses in `author-cw-f4` and `author-cw-f5` did **not** drop cache.
2. **Eliminating `author <-> tester` ping-pong slashed verification burn**: Final-gate `verify` dropped from `118.9T` (`13.1M` cac) in S3 and `65.2T` (`8.0M` cac) in S4 down to **`15.0T` (`1.2M` cac)** in S5 — **`-77%` turns / `-85%` cached tokens**.
3. **Fresh per-item authors prevented `500K+` context rot**: On an apples-to-apples **mod-feature-only** basis (excluding short `hyg`/`c79` infra authors), average author turns fell **`-35.3%`** (`63.8 -> 41.3`), cached input fell **`-37.1%`** (`17.4M -> 10.9M`), and output tokens fell **`-56.0%`** (`156.5K -> 68.8K`) while holding **`96.57%`** feature cache hit rate.

### The 3 Remaining Quota Leaks (Why `gemini-4-neon-high` Hit `2%` by `18:29`)
1. **5-Hour Rolling Window Stacking (Primary Cause)**: Three large `neon-high` swarms ran inside the **same 5-hour window** (`14:34–19:34` local): `cb2079-h3` + `hyg` + `c79` (`~286T`, `60M` cac, `470K` out), `cb2076-cw` (`270T`, `75.2M` cac, `402K` out), and `cb2078-m1` (`320T`, `74.2M` cac, `534K` out) = **`~876` `neon-high` turns, `8.0M` uncached, `209M` cached, `1.4M` output**. Even at `97%` cache hit, `209M` cached + `1.4M` output exhausts a 5-hour window.
2. **Front-Loaded Doc/File Re-Reading (`300K` Context Before Turn 10)**: On complex items (`author-cw-f2..f5`, `author-m1-f3/f5`), citing all `8` workspace/devkit docs in every fresh author brief caused authors to read `25–30` files in turns `1–9` (`author-cw-f3` hit **`308K` by turn 10**, then carried **`400K–438K`** for 55 turns = `22M` cached on one item). That single pattern turns a `5M`-cached author into a `20M`-cached author.
3. **Concurrent GITL Swarm Contention**: Running `cb2076` and `cb2078` simultaneously created `cp_lock` FIFO queues (stretching runs to `~2h`), caused `2` full coordinator cache evictions on `coord-2076` (`153K + 172K = 325K` uncached after `20m`/`32m` idle waits), drove `161` combined `monitor` turns (`8.45M` cac on `helium-low`), and caused both `F5` authors to independently debug the exact same Patch 2.51 Phone SMS UI API in parallel.

---

## 6. High-Leverage Next Optimizations (Zero Quality Regression)

| Priority | Lever | Mechanism | Est. `neon-high` Savings |
|---|---|---|---|
| **P0** | **Run GITL swarms sequentially, never concurrently** | Eliminates `cp_lock` FIFO stalls, coordinator idle evictions (`325K` unc), half of monitor turns, and cross-mod debug duplication. | `10–15%` + eliminates 5h-window spikes |
| **P1** | **Scoped doc citation per checklist item (1–2 docs max)** | Cite only the 1–2 directly relevant `docs/*.md` in each `author-f<n>` brief (rely on `plan`'s pointers instead of re-reading all 8 docs). Keeps fresh authors at `150K–220K` peak instead of `400K–438K`. | **`35–45%` cached tokens** on large items |
| **P2** | **Split mega-migrations into 2–3 focused `/pi` runs** | Keep each `/pi` run to `3–5` checklist items (e.g. Run 1: Codeware/Audioware migration + verify; Run 2: Organic gameplay & visual QA overhaul) instead of 7–9 items in one prompt. | Better cache hygiene, smaller blast radius, fits 1 quota window |
| **P3** | **Widen `monitor` backoff on active `-WarmServe`** | Increase monitor timer to `300s`/`600s` (or pause monitor while a single author is actively streaming GITL tasks) to cut `80`-turn monitor sessions to `< 20` turns. | `~70%` `helium-low` monitor burn |
