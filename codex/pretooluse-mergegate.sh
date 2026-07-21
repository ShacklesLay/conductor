#!/usr/bin/env bash
# Codex PreToolUse hook — MERGE GATE (the codex counterpart of claude pretooluse-guard.sh RULE B).
#
# Blocks a codex MASTER from editing .conductor/master-snapshot.md to *complete* a merge before the
# branch's completion-report has been adversarially verified (the `report.approved` sentinel exists).
# This is what makes cd-merge on codex as safe as on claude: without it a codex master relies on pure
# self-discipline to order verify → sentinel → edit; with it the ordering is enforced.
#
# Why a text match, not a file_path check: claude edits via Edit/Write/MultiEdit (clean
# `tool_input.file_path`), but codex edits via `apply_patch` / shell — the target path lives inside
# the patch body or the command string. So during the gated window we deny any tool call whose
# serialized `tool_input` references `master-snapshot.md`. That over-blocks a *read* of the snapshot
# too, which is fine: mid-merge the master's job is to verify first, not to poke the snapshot.
#
# Fires on EVERY codex tool call, so it must be a fast no-op outside an active merge — the
# `.merge-lock` early-exit guarantees that. Golden rule (inherited from the claude hooks): always
# exit 0 on any internal error; only ever emit a deny when the gate clearly applies.
#
# INSTALL: registered under PreToolUse in $CODEX_HOME/hooks.json (see README.md). codex only runs a
# hook whose entry is trusted in config.toml [hooks.state], or when the session was started with
# --dangerously-bypass-hook-trust (how cd-enter spawns panes) — otherwise it is silently skipped and
# the gate does not apply.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Reuse the engine-neutral stdin parser: CD_HOOK_INPUT / CD_DIR / CD_TOOL. codex's PreToolUse input
# carries the same snake_case fields (session_id / cwd / tool_name / tool_input) that lib.sh reads.
# shellcheck source=../claude-code/scripts/lib.sh
. "$SCRIPT_DIR/../claude-code/scripts/lib.sh"

[ -n "$CD_DIR" ] || exit 0

# Only gate inside an active merge: a lock is set and the approval sentinel is not yet written.
[ -f "$CD_DIR/.merge-lock" ] || exit 0
mb="$(cat "$CD_DIR/.merge-lock" 2>/dev/null | tr -d '[:space:]')"
[ -n "$mb" ] || exit 0
[ -f "$CD_DIR/branches/$mb/report.approved" ] && exit 0   # verified → allow the snapshot edit

# Does this tool call touch the master snapshot? Match the serialized tool_input (+ tool name).
inp="$(printf '%s' "$CD_HOOK_INPUT" | jq -c '.tool_input // ""' 2>/dev/null || echo '')"
case "$inp $CD_TOOL" in
  *master-snapshot.md*)
    reason="Merge gate: no approved completion-report for $mb yet. As a codex master you must self-enforce verify→sentinel→edit — adversarially verify the report against the brief (spawn_agent a codex sub-agent for an isolated check, or verify inline), and only on APPROVE run: touch .conductor/branches/$mb/report.approved  — then edit master-snapshot.md."
    jq -nc --arg r "$reason" \
      '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}' 2>/dev/null \
      || printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Merge gate: verify the report and touch .conductor/branches/%s/report.approved before editing master-snapshot.md."}}' "$mb"
    exit 0
    ;;
esac
exit 0
