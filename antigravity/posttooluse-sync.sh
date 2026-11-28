#!/usr/bin/env bash
# Antigravity CLI (agy) PostToolUse hook: sync Orca/tmux pane stamps, keep
# branches.md up to date on registry writes, and mark-report-ready when a branch
# writes its completion-report.md. Never blocks; always outputs {}.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-agy.sh
. "$SCRIPT_DIR/lib-agy.sh"

emit_done() {
  printf '{}\n'
  exit 0
}

[ -n "$AGY_TOOL_ERROR" ] && emit_done
[ -n "$CD_DIR" ] && [ -f "$CD_REGISTRY" ] || emit_done

pane_branch=""
case "$ROLE" in
  master) pane_branch="CD-MAIN" ;;
  branch|explainer) pane_branch="$BRANCH_ID" ;;
esac

if [ -n "$pane_branch" ]; then
  CD_SID="$CD_SID" bash "$CD_CORE_SCRIPTS/cd-tmux.sh" sync-session-pane \
    "$CD_SID" "$pane_branch" "$CD_DIR" >/dev/null 2>&1 || true
elif [ "$ROLE" = "unbound" ] && [ -n "$CD_SID" ]; then
  bash "$CD_CORE_SCRIPTS/cd-tmux.sh" clear-session-pane "$CD_SID" >/dev/null 2>&1 || true
fi

target_raw="$(printf '%s' "$CD_TOOL_INPUT" | jq -r '.Path // .TargetFile // .file_path // empty' 2>/dev/null || true)"
target_abs=""
[ -n "$target_raw" ] && target_abs="$(cd_abspath "$target_raw" 2>/dev/null || true)"

cond_real="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$CD_DIR" 2>/dev/null || printf '%s' "$CD_DIR")"
rel=""
case "$target_abs" in
  "$cond_real"/*) rel="${target_abs#"$cond_real"/}" ;;
  */.conductor/*) rel="${target_abs##*/.conductor/}" ;;
esac

branch_id="${CD_BRANCH:-$BRANCH_ID}"

if [ "$rel" = "registry.json" ]; then
  python3 "$CD_CORE_SCRIPTS/registry.py" render-branch-map "$CD_DIR" >/dev/null 2>&1 || true
fi

if [ -n "$branch_id" ]; then
  report_suffix=".conductor/branches/$branch_id/completion-report.md"
  args_text="$(printf '%s' "$CD_TOOL_INPUT" | jq -r 'tostring' 2>/dev/null || true)"
  if [ "$rel" = "branches/$branch_id/completion-report.md" ] || [[ "$args_text" == *"$report_suffix"* ]]; then
    if [ -f "$CD_DIR/branches/$branch_id/completion-report.md" ]; then
      CD_BRANCH="$branch_id" \
        python3 "$CD_CORE_SCRIPTS/registry.py" \
          mark-report-ready "$CD_DIR" "$branch_id" >/dev/null 2>&1 || true
    fi
  fi
fi

emit_done
