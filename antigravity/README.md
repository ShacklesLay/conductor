# Conductor Antigravity CLI (`agy`) Integration

Antigravity CLI (`agy`) is the primary Conductor engine alongside Codex (`codex`) and Orca terminal tabs.

## Architecture

- **Skills** (`antigravity/skills/cd-*` + `conductor`): generated from `commands-src/` by `./sync-commands.sh` and installed into `${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/` via `bash scripts/install-agy.sh`.
- **Hooks** (`antigravity/*.sh`): thin adapters parsing `agy`'s camelCase JSON payloads (`conversationId`, `transcriptPath`, `toolCall.args`, `terminationReason`, `continuationActive`) with a non-blocking single-object `select` + `raw_decode` stdin reader, delegating to the engine-neutral core in `claude-code/scripts/`.
- **Coexistence with Orca**: `scripts/install-agy.sh` merges only the top-level `"conductor"` key into `${AGY_CONFIG_DIR:-$HOME/.gemini/config}/hooks.json`, leaving `"orca-status"` and any other existing hooks/skills untouched.

## Hook Lifecycle

| Event | Script | Purpose |
|---|---|---|
| `SessionStart` | `antigravity/session-start.sh` | Auto-bind `CD_BRANCH` / `CD_ROLE=explainer` / `CD_ROLE=secretary`, enforce `[CD-NNN]` Orca tab title, inject `branch-context.sh` / `explainer-context.sh` / `secretary-context.sh` via `injectSteps` |
| `PreToolUse` | `antigravity/pretooluse-guard.sh` | Enforce master/branch/secretary firewalls (`write_file`, `edit_file`, `run_command` via `secretary_cmd_guard.py`); emits `{"decision":"ask"}` on pass-through so `--dangerously-skip-permissions` auto-approves while interactive mode prompts normally |
| `PostToolUse` | `antigravity/posttooluse-sync.sh` | Sync Orca tab stamps, refresh `branch-map.md` on `registry.json` writes, auto-run `mark-report-ready` when `completion-report.md` is written |
| `Stop` | `antigravity/stop-wip-nudge.sh` | Delegate to `wip-nudge.sh agy` to nudge `wip.md` checkpointing after >= 20 mutating tool calls |

## Install

```bash
bash scripts/install-agy.sh
```
