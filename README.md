# Conductor

[English](README.md) | [中文](README.zh-CN.md)

![Clean master](https://img.shields.io/badge/master-clean-2ea44f)
![Dirty sidecar](https://img.shields.io/badge/dirty_sidecar-welcome-f9c74f)
![Interactive branches](https://img.shields.io/badge/branches-interactive-3b82f6)
![Orca tabs + tmux](https://img.shields.io/badge/runtime-Orca_%2B_tmux-06b6d4)
![Single source](https://img.shields.io/badge/commands-single_source-f97316)
![Explicit merge gate](https://img.shields.io/badge/merge-explicit_only-ef4444)
![Antigravity + Codex + Claude](https://img.shields.io/badge/engines-Antigravity_%2B_Codex_%2B_Claude-8b5cf6)

> **This is a fork.** Conductor started as [Jinghao67/conductor](https://github.com/Jinghao67/conductor)
> — a tool-agnostic *protocol* for keeping long AI projects sane. This repository
> ([ShacklesLay/conductor](https://github.com/ShacklesLay/conductor)) has since diverged
> substantially: it is now a **multi-engine, single-source, Orca-first (with tmux fallback)**
> orchestration system supporting **Antigravity CLI (`agy`, default)**, **Codex**, and Claude Code.
> If you read the upstream README expecting a Trellis integration and a `conductor.yaml` registry,
> note that this fork **replaced both**. See [What this fork changed](#what-this-fork-changed).

Conductor is a **context-hygiene and interactive-branch-orchestration** layer for long-running
AI work. It keeps one **master session** clean — holding only goals, constraints, the branch
registry, decisions, and approved summaries — while the messy work (exploration, implementation,
research, review, learning) happens in separate **interactive branch sessions** you can actually
enter and steer. Branch context only returns to the master through a **completion report** and a
**user-approved merge**.

Think of a long project as an orchestra. You and the master session stay at the podium with the
score. Each branch plays its own part in its own tmux pane; a deliberately **dirty explainer
sidecar** absorbs the questions and false starts that would otherwise poison the master context;
and only the passages worth keeping get written back into the score.

## Why Conductor

Most AI workflows do not fail because the model cannot do the work. They fail because everything
lands in one overloaded conversation: requirement interviews, exploratory branches, implementation
detail, failed attempts, long explanations, review notes, final process docs. Once the master
thread is polluted, you can no longer see the project.

Conductor gives each of those a dedicated place, and enforces the boundaries with harness hooks
(not just prose the model is asked to follow).

## What this fork changed

Relative to upstream, this fork is not a cosmetic patch — the coordination substrate and the
engine story are different:

| Area | Upstream | This fork |
| --- | --- | --- |
| **Persistence / registry** | `conductor.yaml` + optional Trellis `task.json.meta.conductor` | A single machine-readable `.conductor/registry.json`, rendered to a human `branch-map.md` by [`registry.py`](claude-code/scripts/registry.py). No `conductor.yaml`, no Trellis coupling. |
| **Trellis** | First-class integration (parent/child tasks, `implement.jsonl`/`check.jsonl`) | **Dropped.** Trellis is treated as an external task-runner; the master `PreToolUse` guard actively refuses to run `trellis`/`task.py` in the master session and routes the work to a branch. |
| **Branches** | Conceptual "user-enterable sessions" | Real **Orca terminal tabs** in the current workspace by default (`--here`, via [`cd-orca.py`](claude-code/scripts/cd-orca.py); `--workspace <name>` groups by topic, `--worktree` opts into file isolation with `.conductor/` linked). Inter-branch messaging uses `orca orchestration send` mailbox (no PTY injection); live `cd-status --all` and persistent `.conductor/federation.yaml` support 10–20+ parallel branches across sub-conductors. Offline tmux fallback notes live in [`docs/legacy-tmux.md`](docs/legacy-tmux.md). |
| **Engines** | Claude Code adapter *or* Codex skill, driven separately | **One master, mixed engines.** A single master orchestrates **Antigravity CLI (`agy`, default)** and **Codex (`codex`)** (plus Claude Code); the registry carries an `engine` field; all engines share one branch-context source of truth. See [`antigravity/README.md`](antigravity/README.md) & [`codex/README.md`](codex/README.md). |
| **Commands** | Two hand-maintained command sets that can drift | **Single source.** `commands-src/cd-<x>.{body.md,meta.yaml}` → [`sync-commands.sh`](sync-commands.sh) generates Claude slash-commands, Codex skills, and Antigravity skills (`antigravity/skills/`). Generated files carry an `AUTO-GENERATED … DO NOT EDIT` header. See [`commands-src/README.md`](commands-src/README.md). |
| **Enforcement** | Protocol rules in prose | Live hooks plus an engine-neutral lifecycle core: `SessionStart` injects/rebinds verified branch context; `PostToolUse` reconciles completion reports; `registry.py` atomically begins/aborts/finalizes merges; `PreToolUse` protects master records and immutable archives. |
| **Docs governance** | A README + a review checklist | A "graduation" docs system (`docs/`): one source-of-truth tree with categories, dated snapshots, and a `docs_tool.py` linter. See [`docs/README.md`](docs/README.md). |

The **protocol** (clean master, interactive branches, dirty explainer, dependency-aware waves,
explicit merge gate) is inherited from upstream and still holds. The **machinery** underneath it
was rebuilt.

## Mental model

| Piece | What it holds | Why |
| --- | --- | --- |
| **Clean master** (`[CD-MAIN][master]`) | Goals, constraints, branch registry, confirmed decisions, risks, approved summaries. | You can always return to the project overview without digging through execution noise. Broad/external reads here are firewalled — delegate them to a branch or a research subagent. |
| **Secretary** (`[CD-S01][secretary]`) | Cross-branch & federated patrol (`cd-status --all`), `[DECISION_NEEDED]` decision queue, approved directive relay. | Supervises 10–20+ parallel branches without cluttering the master. Exempt from read-firewall; hard write-locked off business code & master records by PreToolUse hooks. |
| **Interactive branch** (`[CD-001][W1][role]`) | One bounded task, in its own Orca tab (same workspace by default), seeded with a brief. | You can enter, question, and steer each branch — parallelism is governed by write-ownership & resource conflict domains, not an arbitrary cap. |
| **Dirty explainer** (`[CD-E01][sidecar]`) | Long explanations, background learning, "I don't fully get this yet" questions. | Learn freely without contaminating the master. It may read across sessions on demand, but is non-authoritative and never merges by default. |
| **Dispatch** (`[CD-DISPATCH][routing]`, optional) | "Should we open a session? parallel or serial? which wave next?" | Keeps session-planning meta-debate out of the master. |
| **Wave plan** | Which branches can run now vs. must wait on a prerequisite. | Work starts in the right order instead of pretending every branch is parallel. |
| **Merge gate** | A branch returns only through an independently verified completion report and immutable short archive. | The active snapshot stays small; closed history remains durable without entering every session. |

## Repository layout

```text
.
├── README.md / README.zh-CN.md      # this file (EN authoritative) + zh mirror
├── commands-src/                    # ⭐ SINGLE SOURCE for every cd-* command
│   ├── cd-<x>.body.md               #   engine-neutral instructions
│   ├── cd-<x>.meta.yaml             #   frontmatter + per-engine preamble + path substitution
│   └── README.md                    #   single-source SOP (read before editing any command)
├── sync-commands.sh                 # generator: commands-src/ → claude commands + codex skills
├── claude-code/                     # Claude Code adapter (directory-source plugin, live-loaded)
│   ├── .claude-plugin/plugin.json
│   ├── commands/cd-*.md             #   AUTO-GENERATED from commands-src/ — do not hand-edit
│   ├── hooks/hooks.json
│   ├── scripts/                     #   the ONE canonical script home (registry.py, cd-tmux.sh,
│   │                                #   session-start.sh, branch-context.sh, *-nudge.sh, guards)
│   └── skills/conductor-cc/         #   the conductor-cc protocol skill + reference templates
├── antigravity/                     # Antigravity CLI (agy) adapter (default engine + Orca tabs)
│   ├── README.md                    #   hooks + skills setup
│   ├── lib-agy.sh                   #   non-blocking camelCase JSON stdin parser + role resolver
│   ├── session-start.sh             #   agy SessionStart hook (injectSteps)
│   ├── pretooluse-guard.sh          #   agy PreToolUse firewall (ask on pass, deny on block)
│   ├── posttooluse-sync.sh          #   agy PostToolUse sync + report_ready transition
│   ├── stop-wip-nudge.sh            #   agy Stop hook → wip checkpoint nudge
│   └── skills/                      #   Antigravity skills: conductor + cd-* (AUTO-GENERATED)
├── codex/                           # Codex engine adapter (secondary engine)
│   ├── README.md                    #   install + measured gotchas + merge lifecycle
│   ├── session-start.sh             #   codex SessionStart hook → injects branch context
│   ├── stop-wip-nudge.sh            #   codex Stop hook → wip checkpoint nudge
│   ├── pretooluse-mergegate.sh      #   codex immutable merge-archive guard
│   └── posttooluse-sync.sh          #   completion report → report_ready
├── skills/                          # Codex skills: conductor (protocol) + cd-* (AUTO-GENERATED)
│   └── cd-*/ , conductor/
├── scripts/
│   ├── install.sh                   # installs the codex skills into $CODEX_HOME/skills
│   ├── install-codex-hooks.sh       # idempotently appends Conductor hooks into $CODEX_HOME/hooks.json
│   └── install-agy.sh               # installs agy skills + merges conductor into ~/.gemini/config/hooks.json
└── docs/                            # graduation docs system (design, install, checklist, tooling)
    ├── DESIGN.zh.md                 #   architecture + the real .conductor/ model
    ├── AI_INSTALL.zh.md             #   hand-the-install-to-an-AI guide
    ├── REVIEW_CHECKLIST.zh.md
    └── README.md / INDEX.md / docs_tool.py
```

The **runtime state** (registry, briefs, wip/ledger, completion reports) does not live here — it
lives in each consuming project's `.conductor/` directory, created by `/conductor-cc:cd-init`.

## Install

Full, reproducible steps — including the one plugin-cache gotcha that silently breaks hooks —
are in **[`docs/AI_INSTALL.zh.md`](docs/AI_INSTALL.zh.md)**. The short version:

### Claude Code (the primary path)

`conductor-cc` is a **directory-source plugin**: Claude Code live-loads the slash-commands from
`claude-code/commands/`, so there is no per-command install step.

```bash
claude plugin validate ./claude-code
claude --plugin-dir ./claude-code
```

Then, inside a project, run `/conductor-cc:cd-init` to make the current Claude Code session the
Conductor master.

> ⚠ **Hooks are loaded from the install cache, not the source.** Editing a hook under
> `claude-code/scripts/` or `claude-code/hooks/` does **not** take effect until it is synced into
> the plugin cache (`<config>/plugins/cache/…/conductor-cc/<ver>/`). Commands live-render from
> source; hooks do not. [`docs/AI_INSTALL.zh.md`](docs/AI_INSTALL.zh.md) shows the correct wiring
> (and the symlink-the-cache-to-source fix).

### Codex skills

Codex discovers skills from a machine-level root, so the Codex side needs an install step:

```bash
bash scripts/install.sh    # installs `conductor` + every cd-* skill into $CODEX_HOME/skills
```

Then start a **new** Codex session (skills are cataloged at session start) and drive it with the
`$conductor` protocol skill, or use the individual `$cd-*` commands.

### Codex branch adapter (multi-engine branches)

The two steps above let an agent *drive* Conductor. This is different: it lets a **codex-driven
pane run as a branch** under a master, so one master can orchestrate a mix of Claude Code and
Codex branches. It is a one-time, machine-level hook install (codex reads hooks from the codex
home, not the repo). See **[`codex/README.md`](codex/README.md)** for the steps and measured
gotchas. Once installed:

```text
/conductor-cc:cd-enter <branch-id> codex             # ChatGPT subscription (default)
/conductor-cc:cd-enter <branch-id> codex api         # custom API provider
```

Codex backend selection is portable: `chatgpt` selects the built-in ChatGPT/OpenAI login route
and `api` selects a user-defined `model_provider`. The legacy `aigw` token remains accepted as a
compatibility alias for `api`, but the conductor interface does not depend on any particular
gateway or deployment name.

`cd-enter` checks both required Codex hooks (`SessionStart` and `PostToolUse`) before it spawns a
Codex pane and warns if either is missing.

## Core protocol

Conductor follows a few hard rules (engine-neutral — enforced by hooks where the harness allows):

1. The master session owns global context only.
2. Conductor creates visible branch cards before opening real sessions.
3. Every session must have a stable title, purpose card, expected output, and return condition.
4. Branch sessions are interactive threads (real tmux panes), not one-shot background agents.
5. Branches receive only a brief, approved summaries, explicit file references, and messages in their own thread.
6. Branches are not assumed parallel; Conductor plans dependency-aware waves before opening threads.
7. The dispatch session handles session-planning debate and returns only final routing decisions to the master.
8. Completion reports are generated only after the user confirms branch completion.
9. Proposed global decisions receive an explicit `accepted/rejected/deferred/needs_user`
   disposition. User confirmation is the default; a project convention may explicitly delegate
   low-risk acceptance to the master.
10. Explainer branches default to no merge, even though the explainer may read across all session contexts on demand.
11. `master-snapshot.md` contains only active constraints and unresolved items; closed merge
    records are deterministic immutable files under `.conductor/snapshots/merges/`.

## Session naming

Conductor uses stable titles so the thread list stays navigable:

```text
[CD-MAIN][master] Project control room
[CD-DISPATCH][routing] Branch planning
[CD-E01][sidecar][explainer] Dirty questions
[CD-001][W1][task] First confirmed branch
```

Do not put mutable status (`active`, `done`, `blocked`) in the title — status belongs in the
branch map and Today View. Replace `task` / `First confirmed branch` with the real role and
purpose from the confirmed branch card. Later branches such as `[CD-002][W1][review] Risk check`
start as planned cards, not open sessions; a card becomes a session only after the user confirms it.

## Documentation

- [`docs/DESIGN.zh.md`](docs/DESIGN.zh.md) — architecture, the real `.conductor/` model, state machine, waves, multi-engine.
- [`docs/AI_INSTALL.zh.md`](docs/AI_INSTALL.zh.md) — install (hand it to an AI, or do it yourself), including the plugin-cache gotcha.
- [`commands-src/README.md`](commands-src/README.md) — how to change a command (single-source SOP).
- [`codex/README.md`](codex/README.md) — the Codex engine adapter and its measured gotchas.
- [`docs/README.md`](docs/README.md) — the graduation docs governance system.

## Fork status & license

This is OpenMOSS's internal working fork of [Jinghao67/conductor](https://github.com/Jinghao67/conductor),
used to orchestrate long-running research projects. Licensed under **MIT** (see [`LICENSE`](LICENSE)),
matching upstream: the original author's copyright notice is retained and the fork's modifications are
added under the same MIT terms.
