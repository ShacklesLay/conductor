#!/usr/bin/env bash
# Codex Stop-hook entry — thin shim over the engine-neutral wip-nudge.sh core.
# Registered in $CODEX_HOME/hooks.json under the "Stop" event (see README.md Install).
#
# codex's Stop schema mirrors Claude Code's — verified against the codex binary
# 2026-07-21: input carries session_id / cwd / transcript_path / stop_hook_active;
# output accepts {decision:"block", reason}. The ONLY difference is the rollout-JSONL
# transcript format (tool calls are response_item / custom_tool_call|function_call,
# not assistant / tool_use), which the "codex" engine arg selects in wip-nudge.sh.
# exec preserves stdin, so the hook JSON flows straight through to the core.
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../claude-code/scripts/wip-nudge.sh" codex
