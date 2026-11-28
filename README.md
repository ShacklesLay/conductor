# Conductor

[English](README.md) | [中文](README.zh-CN.md)

![Orca-native](https://img.shields.io/badge/runtime-Orca--native-06b6d4)
![Antigravity + Codex + Claude](https://img.shields.io/badge/engines-Antigravity_%2B_Codex_%2B_Claude-8b5cf6)
![High Parallelism](https://img.shields.io/badge/branches-10--20%2B_parallel-3b82f6)
![Secretary Mode](https://img.shields.io/badge/secretary-CD--S01_patrol-10b981)
![Single Source](https://img.shields.io/badge/commands-single_source-f97316)
![Explicit Merge Gate](https://img.shields.io/badge/merge-hash--bound_gate-ef4444)

> **About this fork.** Conductor began as [Jinghao67/conductor](https://github.com/Jinghao67/conductor) — a tool-agnostic context-isolation protocol. This repository ([ShacklesLay/conductor](https://github.com/ShacklesLay/conductor)) is **Conductor v2**: an **Orca-native, multi-engine, federated orchestration system** built for running **10–20+ concurrent interactive branches** under one clean master and a persistent read-only **Secretary (`CD-S01`)**, supporting **Antigravity CLI (`agy`, default)**, **Codex (`codex`)**, and **Claude Code (`claude`)**.
>
> Upstream's `conductor.yaml` and Trellis integration were replaced with a plain `.conductor/registry.json` + `.conductor/federation.yaml` persistence layer and real engine lifecycle hooks.

---

## Why Conductor v2

Long-running AI engineering and research projects break down in two predictable ways:

1. **Context pollution:** requirement discussions, deep debugging, dead-end experiments, and tutorials pile into one overloaded thread until the agent loses sight of the global goal.
2. **Parallel coordination drag:** once you scale to 10–20 concurrent agent tabs across sub-projects, manually checking every tab for stalls, `ask_question` prompts, stale briefs, or merge-ready reports becomes the bottleneck.

Conductor v2 solves both with **hook-enforced boundaries** and **Orca-native runtime primitives**:

```mermaid
flowchart LR
  U["User"] --> M["[CD-MAIN][master]<br/>Clean Control Room"]
  U --> S["[CD-S01][secretary]<br/>Read-Only Patrol & Decision Queue"]
  U -.-> E["[CD-E01][explainer]<br/>Dirty Questions Sidecar"]

  M -- "/cd-branch + /cd-enter (--here)" --> B1["[CD-001] Branch Tab"]
  M -- "--workspace / --worktree" --> B2["[CD-002] Branch Tab"]
  M -. "federation.yaml" .-> SUB["Sub-Conductor<br/>well_timed/CD-019"]

  B1 -- "[DECISION_NEEDED]<br/>orca orchestration send" --> S
  B2 -- "[DECISION_NEEDED]" --> S
  SUB -- "live worktree ps" --> S

  B1 -- "/cd-complete → /cd-merge --batch<br/>isolated verify + approve-merge" --> M
```

---

## Core Architecture

### Roles & Hard Boundaries (Enforced by Hooks)

| Role | Stable Title Prefix | Purpose | Write Permissions (PreToolUse Guard) | Merge Behavior |
| --- | --- | --- | --- | --- |
| **Master** | `[CD-MAIN][master] <project>` | Control room: goals, constraints, wave plan, registry, merge adjudication | `.conductor/` only (blocks project source edits & immutable merge archives) | Source of truth |
| **Secretary** | `[CD-S01][secretary] <project>` | Persistent multi-branch & federated patrol (`cd-status --all`), collects `[DECISION_NEEDED]` queues, relays user-approved directives | **Hard write-locked** off business code, `bindings/`, and master records (only `.conductor/branches/CD-S01/`); shell commands gated by read-only [`secretary_cmd_guard.py`](claude-code/scripts/secretary_cmd_guard.py); exempt from read-firewall | Coordination only (never merges) |
| **Interactive Branch** | `[CD-001][W1][role] <purpose>` | Bounded user-interactive work session seeded with `brief.md` + `ledger.md` + `wip.md` | Full project write access + own `.conductor/branches/<id>/` (blocks master records, `report.approved`, `merge-record.md`) | User confirms → `/cd-complete` → isolated verify → `/cd-merge` |
| **Explainer** | `[CD-E01][sidecar][explainer] Dirty questions` | Tutorials, conceptual deep-dives, and low-risk mechanically verifiable sweeps | Project edits allowed when mechanically verifiable; blocks `.conductor/` master records | No merge by default (hands back pointer via `/cd-notify`) |
| **Dispatch** *(optional)* | `[CD-DISPATCH][routing] Branch planning` | Multi-turn wave/dependency planning when routing gets complex | Planning only | Returns final routing decision only |

> **No arbitrary branch cap.** Concurrency is governed by **write-ownership and compute/GPU conflict domains**, not a fixed active-branch count limit.

### Key v2 Capabilities

- **Zero-clutter Orca tabs (`--here` default):** `/cd-enter CD-NNN` opens a new tab in the **current Orca workspace** by default, avoiding sidebar sprawl at 10–20 concurrent branches. Pass `--workspace <name>` to group tabs by topic/sub-project, or `--worktree` only when overlapping edits require git worktree isolation (`.conductor/` symlinked automatically).
- **100% Orca native mailbox (zero PTY injection):** `/cd-notify` (unified with `/cd-broadcast`, supporting single target, comma lists, federated `<project>/CD-NNN`, and `--all-active`) delivers via `orca orchestration send --type status --body-file <file> --json` — asynchronous queuing, zero escaping bugs, zero `rc=7` composer collisions. Keeps the strict **size/pointer gate** (short `<=800` chars or resolvable in-repo file/commit pointer) and `.conductor/notify-log.jsonl` audit log.
- **Persistent federation + live Orca addressing:** Declare sub-conductors and sibling repos in persistent `.conductor/federation.yaml` (discovered upward, never stored in volatile `~/`). Runtime lookups query `orca worktree ps --json` directly by `(owning .conductor, leading [CD-NNN] prefix)` with title-first extraction — supporting `well_timed/CD-019`, `releases/CD-001`, and `../models/CD-007` with zero stale handle caches.
- **Live Orca-driven status (`cd-status --all`):** Joins `orca worktree ps --json` + `.conductor/registry.json` + `.conductor/federation.yaml` in one shot to display `working`/`done`/`offline`/`orphaned`, elapsed time, active tool, handle, and per-agent isolated `preview` (no manual `wip.md` YAML headers needed).
- **Proactive `[DECISION_NEEDED]` escalation:** When a background branch hits a blocking decision, `cd-tmux.sh escalate` sends a structured `--type escalation` summary (question + recommended option + impact) along a live fallback chain (`local CD-S01 → federated CD-S01 → CD-MAIN`) so background tabs never silently stall.
- **Batch merge & hash-bound verification gate (`/cd-merge --batch`):**
  - Supports `--batch CD-AAA CD-BBB` / `--all-ready` plus `--light` (Standard tier for routine cards) and `--deep` (Deep tier for framework/infra/shared-data/gate cards).
  - Read-only mechanical preflight (`merge_preflight.py`) runs **before** taking `.merge-lock`.
  - Isolated verifier subagent verifies the report; lock-bound `registry.py approve-merge <dir> <id> <sha256>` pins the exact verified `completion-report.md` SHA-256 into `report.approved`, and `finalize-merge` independently verifies that digest before writing the immutable archive under `.conductor/snapshots/merges/`.
  - `retire-branch [--prune-merged]` closes only the finished branch's pane leaf (no PTY `/exit` injection, no collateral tab closure) and prunes stale `orca-panes.json` + `bindings/`.

---

## Quick Start & Install

### 1. Antigravity CLI (`agy`, default engine)

```bash
bash scripts/install-agy.sh
```

Installs all 14 skills (`conductor` + 13 `cd-*`) into `${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/`, symlinks `scripts -> claude-code/scripts`, and non-destructively merges `.conductor` hooks into `hooks.json` (preserving `orca-status` and other existing hooks/skills). See [`antigravity/README.md`](antigravity/README.md).

### 2. Codex CLI (`codex`)

```bash
bash scripts/install.sh              # installs & validates all 14 skills into $CODEX_HOME/skills
bash scripts/install-codex-hooks.sh  # idempotently merges hooks into $CODEX_HOME/hooks.json
```

See [`codex/README.md`](codex/README.md) for Codex-specific backend options (`chatgpt` | `api`) and notes.

### 3. Claude Code (`claude`)

`claude-code/` is a directory-source plugin:

```bash
claude plugin validate ./claude-code
claude --plugin-dir ./claude-code
```

> **Note:** Claude Code caches hooks under `<config>/plugins/cache/...`; see [`docs/AI_INSTALL.zh.md`](docs/AI_INSTALL.zh.md) for syncing/symlinking the plugin cache.

---

## Command Reference

All `cd-*` commands are single-sourced from `commands-src/` and generated for Antigravity, Codex, and Claude by `./sync-commands.sh`.

| Command | Role | Purpose |
| --- | --- | --- |
| `/cd-init [project]` | Master | Scaffold `.conductor/` and bind this session as `[CD-MAIN][master]` |
| `/cd-branch "<title>" [--role r] [--wave n]` | Master | Allocate next `CD-NNN` under lock, check conflict surface, write card + `brief.md` (or `--adopt <inbox-file>`) |
| `/cd-enter <id> [agy\|codex\|claude] [--here\|--workspace NAME\|--worktree]` | Master | Focus live tab or spawn new Orca tab (default `--here` in current workspace) |
| `/cd-secretary [agy\|codex\|claude]` | Master | Open or focus the fixed `[CD-S01][secretary]` multi-branch coordinator |
| `/cd-explainer [agy\|codex\|claude]` | Master | Open or focus the fixed `[CD-E01][sidecar][explainer]` dirty-questions tab |
| `/cd-status [--all] [--json] [--unlock\|--lock]` | Any / Secretary | Live Orca + registry Today View (`--all` across `federation.yaml`) |
| `/cd-notify <target[,t2]\|--all-active> "<msg>" [--path p] [--ref h] [--decision]` | Any | Unified Orca mailbox notify/broadcast with size/pointer gate & `notify-log.jsonl` |
| `/cd-broadcast` | Master | Compatibility alias for `/cd-notify --all-active` |
| `/cd-bind <id\|secretary>` | Branch | Manual session binding fallback; enforces `[CD-NNN]` tab title & restores `brief + ledger + wip` |
| `/cd-propose [title]` | Unbound | Flow B ("discuss first, bind later"): write `.conductor/inbox/` adoption request & ring master |
| `/cd-refresh <id>` | Master | Persist `ledger.md` + prune `wip.md` → retire old tab → respawn fresh with clean context |
| `/cd-complete` | Branch | After user confirms completion, write `completion-report.md` and run `mark-report-ready` |
| `/cd-merge <id\|--batch ...> [--light\|--deep]` | Master | Preflight → isolated verify → `approve-merge` → adjudicate PGDs/invariants → immutable archive → close tab |

### Multi-Project Federation (`.conductor/federation.yaml`)

Place a persistent `.conductor/federation.yaml` in your top-level project directory (committed or on shared persistent disk — never in volatile `~/`):

```yaml
root_alias: main
projects:
  main: .
  well_timed: well_timed
  releases: releases
  models: ../models
```

Sub-conductors automatically discover this file upward, enabling `cd-status --all`, `cd-notify well_timed/CD-019 "..."`, and federation-wide `escalate` to a single live `CD-S01` secretary.

---

## Repository Layout

```text
.
├── commands-src/                 # ⭐ Single source of truth for all 13 cd-* commands
├── sync-commands.sh              # Generator (+ --check CI gate) → claude / codex / antigravity
├── claude-code/
│   ├── scripts/                  # Canonical engine-neutral core:
│   │   ├── cd-orca.py            #   Orca runtime, federation.yaml, live status, mailbox, retire
│   │   ├── registry.py           #   Atomic alloc-index, begin/approve/abort/finalize-merge
│   │   ├── merge_preflight.py    #   Lock-free mechanical preflight checker
│   │   ├── secretary_cmd_guard.py#   Single-source read-only shell allowlist for CD-S01
│   │   ├── branch-context.sh     #   Shared branch context SoT (+ [DECISION_NEEDED] discipline)
│   │   ├── secretary-context.sh  #   Shared secretary (CD-S01) charter SoT
│   │   ├── explainer-context.sh  #   Shared explainer (CD-E01) charter SoT
│   │   └── cd-tmux.sh            #   Unified CLI router (Orca-first + legacy tmux fallback)
│   ├── agents/cd-merge-verify.md # Adversarial merge-gate verifier specification
│   ├── commands/                 # AUTO-GENERATED Claude slash commands
│   └── hooks/                    # Claude Code lifecycle hooks
├── antigravity/                  # Antigravity CLI (agy) hooks + AUTO-GENERATED skills
├── codex/                        # Codex CLI hooks (session-start, mergegate, sync, stop)
├── skills/                       # Codex skills: conductor protocol + AUTO-GENERATED cd-*
├── scripts/                      # Installers: install-agy.sh, install.sh, install-codex-hooks.sh
├── tests/                        # 16 regression & E2E test suites (hooks, Orca, merge, notify)
└── docs/                         # Graduation docs SoT (DESIGN, AI_INSTALL, legacy-tmux, docs_tool.py)
```

---

## Development & Verification

After editing any command in `commands-src/` or any script/hook:

```bash
bash ./sync-commands.sh
bash ./sync-commands.sh --check
python3 docs/docs_tool.py lint
for t in tests/test-*.sh; do bash "$t"; done
for t in tests/test-*.py; do python3 "$t"; done
```

## Documentation

- [`docs/DESIGN.zh.md`](docs/DESIGN.zh.md) — design architecture, `.conductor/` state machine, waves, multi-engine model.
- [`docs/AI_INSTALL.zh.md`](docs/AI_INSTALL.zh.md) — full installation guide (including Claude plugin-cache notes).
- [`docs/legacy-tmux.md`](docs/legacy-tmux.md) — archived reference for off-Orca tmux fallback.
- [`commands-src/README.md`](commands-src/README.md) — single-source command authoring SOP.
- [`antigravity/README.md`](antigravity/README.md) · [`codex/README.md`](codex/README.md) — engine-specific hook adapters.
- [`docs/README.md`](docs/README.md) — graduation docs governance (`docs_tool.py`).

## License

OpenMOSS's working fork of [Jinghao67/conductor](https://github.com/Jinghao67/conductor), licensed under **MIT** ([`LICENSE`](LICENSE)).
