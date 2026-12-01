#!/usr/bin/env bash
# Codex PreToolUse hook — immutable merge-archive guard.
#
# Blocks direct writes to `.conductor/snapshots/merges/`. The engine-neutral
# `registry.py finalize-merge` core owns that immutable archive and enforces
# lock + approval + report-hash ordering for both Claude and Codex.
#
# Claude edits carry `tool_input.file_path`; Codex commonly uses `apply_patch`, whose
# actual targets are its `*** Add/Update/Delete File:` headers. Inspect those targets,
# not arbitrary patch body text, so editing Conductor source or docs that merely
# discuss the archive does not self-block.
#
# Fires on every Codex tool call, so it remains a fast no-op for unrelated tools.
# Golden rule (inherited from the Claude hooks): always exit 0 on internal errors.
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

archive_root="$(realpath -m "$CD_DIR/snapshots/merges")/"
is_archive_target() {
  local target="$1" absolute
  [ -n "$target" ] || return 1
  case "$target" in
    /*) absolute="$(realpath -m "$target" 2>/dev/null || true)" ;;
    *) absolute="$(realpath -m "${CD_CWD:-$PWD}/$target" 2>/dev/null || true)" ;;
  esac
  case "$absolute" in "$archive_root"*) return 0 ;; esac
  if [ "$ROLE" = "branch" ] || [ "$ROLE" = "explainer" ] || [ "$ROLE" = "dispatch" ]; then
    case "$absolute" in
      "$(realpath -m "$CD_DIR/branches")"/*/report.approved|"$(realpath -m "$CD_DIR/branches")"/*/merge-record.md)
        return 0
        ;;
    esac
  fi
  return 1
}

deny_archive_write() {
  local reason
  reason="Merge archives are immutable and core-owned. Use cd-merge; registry.py finalize-merge verifies approval and creates the archive."
  jq -nc --arg r "$reason" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}' 2>/dev/null \
    || printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Merge archives are immutable and core-owned; use cd-merge."}}'
  exit 0
}

deny_secretary_write() {
  local target="$1"
  local reason="Secretary (CD-S01) is read-only across project files and Conductor master records ($target). Write only under .conductor/branches/CD-S01/."
  jq -nc --arg r "$reason" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}' 2>/dev/null \
    || printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Secretary (CD-S01) is read-only."}}'
  exit 0
}

sec_root="$(realpath -m "$CD_DIR/branches/CD-S01")/"
check_secretary_target() {
  [ "$ROLE" = "secretary" ] || [ "${CD_ROLE:-}" = "secretary" ] || return 0
  local target="$1" absolute
  [ -n "$target" ] || return 0
  case "$target" in
    /*) absolute="$(realpath -m "$target" 2>/dev/null || true)" ;;
    *) absolute="$(realpath -m "${CD_CWD:-$PWD}/$target" 2>/dev/null || true)" ;;
  esac
  case "$absolute" in
    "$sec_root"*) return 0 ;;
    *) deny_secretary_write "$target" ;;
  esac
}

case "$CD_TOOL" in
  apply_patch)
    patch="$(printf '%s' "$CD_HOOK_INPUT" | jq -r '.tool_input.input // empty' 2>/dev/null || true)"
    while IFS= read -r target; do
      check_secretary_target "$target"
      is_archive_target "$target" && deny_archive_write
    done < <(
      printf '%s\n' "$patch" |
        sed -n -e 's/^\*\*\* \(Add\|Update\|Delete\) File: //p' -e 's/^\*\*\* Move to: //p'
    )
    ;;
  Edit|Write|MultiEdit|NotebookEdit)
    target="$(printf '%s' "$CD_HOOK_INPUT" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null || true)"
    check_secretary_target "$target"
    is_archive_target "$target" && deny_archive_write
    ;;
  exec_command|shell|shell_command|Bash)
    if [ "$ROLE" = "secretary" ] || [ "${CD_ROLE:-}" = "secretary" ]; then
      cmd="$(printf '%s' "$CD_HOOK_INPUT" | jq -r '.tool_input.cmd // .tool_input.command // (.tool_input.command | if type=="array" then join(" ") else empty end) // empty' 2>/dev/null || true)"
      workdir="$(printf '%s' "$CD_HOOK_INPUT" | jq -r '.tool_input.workdir // empty' 2>/dev/null || true)"
      reason="$(CD_GUARD_CWD="${workdir:-${CD_CWD:-$PWD}}" python3 "$SCRIPT_DIR/../claude-code/scripts/secretary_cmd_guard.py" "$cmd" 2>/dev/null)" || {
        jq -nc --arg r "${reason:-Secretary (CD-S01) shell write-lock: command blocked.}" \
          '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}' 2>/dev/null \
          || printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Secretary (CD-S01) shell write-lock."}}'
        exit 0
      }
    fi
    ;;
esac
exit 0
