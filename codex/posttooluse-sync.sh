#!/usr/bin/env bash
# Codex PostToolUse hook: reconcile the current branch after its completion
# report lands. Codex tools do not expose one uniform file_path field, so this
# thin adapter asks the shared core to inspect only CD_BRANCH's canonical report.
# The core handles report absence, idempotency, and protected states.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../claude-code/scripts/lib.sh
. "$SCRIPT_DIR/../claude-code/scripts/lib.sh"

[ "$CD_EVENT" = "PostToolUse" ] || exit 0
[ -n "$CD_DIR" ] && [ -f "$CD_REGISTRY" ] || exit 0

# tmux cd-enter exports CD_BRANCH. Manual/off-tmux $cd-bind instead writes a
# session binding; lib.sh resolves the hook payload's session_id into BRANCH_ID.
branch_id="${CD_BRANCH:-$BRANCH_ID}"
[ -n "$branch_id" ] || exit 0

# Unlike Claude's Edit/Write payload, Codex tools have no uniform file_path.
# Require the canonical report suffix to appear somewhere in the successful
# tool's serialized input; this avoids reconciling a stale report after an
# unrelated PostToolUse event.
report_rel=".conductor/branches/$branch_id/completion-report.md"
tool_input_text="$(printf '%s' "$CD_TOOL_INPUT" | jq -r 'tostring' 2>/dev/null || true)"
case "$tool_input_text" in
  *"$report_rel"*) ;;
  *) exit 0 ;;
esac

CD_BRANCH="$branch_id" \
  python3 "$SCRIPT_DIR/../claude-code/scripts/registry.py" \
    mark-report-ready "$CD_DIR" "$branch_id" >/dev/null 2>&1 || true

exit 0
