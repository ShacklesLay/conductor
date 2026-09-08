# Conductor for Claude Code

A Claude Code **plugin** port of [Conductor](../README.md). Same protocol — one clean master
session, dependency-aware interactive branches, a dirty explainer sidecar, an explicit merge
gate — but rebuilt around Claude Code's native harness so the rules are **enforced**, not just
suggested.

The original (on `main`) is a Codex skill that relies on the model following `SKILL.md`. This
version leans on the harness:

| Conductor need | Claude Code mechanism |
| --- | --- |
| Master never sees a branch's raw history | branches are **separate sessions** (separate context windows) + the SessionStart hook injects only the right context |
| Master never bulk-reads code/web into itself | **PreToolUse read-firewall** → delegate to the built-in **Explore** subagent / `cd-research` |
| No merge without an approved report | `cd-merge-verify` + fail-closed `registry.py finalize-merge` |
| A branch can't corrupt master records | **PreToolUse branch-write-guard** |
| Human view never drifts from state | **PostToolUse** renders `branch-map.md` from `registry.json` |
| Distilled state survives long sessions | **PreCompact** staleness nudge |
| The judgment (routing, waves, what-to-merge) | the `conductor-cc` **skill** |

## The mental model

You only ever type into the **master**. A branch is a **separate session you open and drive
directly**; the master can't see its history and inherits only the final completion report.
Subagents are throwaway reading instruments (Explore / cd-research) and one-shot helpers
(`cd-merge-verify`), never branches.

```
master tab                              branch tab (you drive it directly)
  /conductor-cc:cd-branch  ─ writes brief ─▶ .conductor/branches/CD-001/brief.md
                                          /conductor-cc:cd-bind CD-001   (restores brief + ledger + wip)
                                          …direct, messy work…
                                          /conductor-cc:cd-complete ─▶ completion-report.md
  /conductor-cc:cd-merge CD-001 ◀─ reads ONLY the report ─┘  (cd-merge-verify gates it)
```

## Install (local dev)

```bash
claude plugin validate ./claude-code
claude --plugin-dir ./claude-code
```

Then, in a project: `/conductor-cc:cd-init` to make the current session the master.

## Commands

`/conductor-cc:cd-init` · `/conductor-cc:cd-branch "<title>" --role <r> --wave <n>` · `/conductor-cc:cd-enter <id>` → `/conductor-cc:cd-bind <id>`
(in the new tab) · `/conductor-cc:cd-status [--unlock|--lock]` · `/conductor-cc:cd-complete` (in the branch) ·
`/conductor-cc:cd-merge <id>` (in the master) · `/conductor-cc:cd-notify <id> "<msg w/ pointer>"` (any session → a LIVE peer:
one-way, pointer-preferred — short pointer-less notes pass, long dumps require a real commit / on-disk path, and a missing live
pane hard-fails. Delivery goes through `cd-tmux.sh deliver <branch-id>`, which resolves the pane, refuses one that is not a
live agent or is not sitting at an empty composer, injects, then reads the target's own screen back — its exit code is the
verdict, so a message that never arrived cannot be reported as sent. Attempts that passed the gate are appended to
`.conductor/notify-log.jsonl`. Durable facts still go through INVARIANTS / graduated docs, not notify).

## State (`.conductor/` in the project)

`registry.json` (source of truth) · `branch-map.md` (rendered) · `master-snapshot.md`
(active/unresolved context only) · `branches/CD-NNN/{brief,wip,ledger,completion-report,merge-record}.md` ·
`bindings/<session-id>.json` (gitignored) · immutable `snapshots/merges/CD-NNN.md`.

Per-branch durable state is split by lifecycle: **`wip.md`** is the volatile control-state
snapshot — `cd-refresh` prunes it to current state on every refresh — while **`ledger.md`** is
the branch's **append-only** evidence ledger (run-produced scores / measurements / decisions /
ruled-out configs). `cd-refresh` **never prunes or touches `ledger.md`**, so evidence that cost
a run to produce can't be lost to a refresh. Both are restored when present and created on
demand; old branches without a `ledger.md` keep working (it's created the first time evidence
is appended). Because the two files need not be updated together, restore treats `wip.md` as a
checkpoint and reconciles it against newer ledger entries rather than assuming it is current.

## Status

v0.1 — the full master→branch→complete→merge loop, read-firewall, and merge gate. Wave-planning
(`cd-dispatch`), `cd-research`, and the macOS auto-open-tab helper are planned next. See
[`docs/`](../docs) for the design and the implementation plan.
