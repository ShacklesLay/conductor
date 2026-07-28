#!/usr/bin/env bash
# PostToolUse sync. Keeps derived state consistent after writes. Hooks write the
# filesystem directly (not via tools), so this is the privileged path for state
# transitions a branch session is not allowed to make through tools. Never blocks.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

[ "$ROLE" = "none" ] && exit 0
[ -f "$CD_REGISTRY" ] || exit 0

target_raw="$(cd_tool_input file_path)"
target_abs=""
[ -n "$target_raw" ] && target_abs="$(cd_abspath "$target_raw" 2>/dev/null || true)"
rel=""
case "$target_abs" in */.conductor/*) rel="${target_abs##*/.conductor/}" ;; esac
[ -n "$rel" ] || exit 0

render() { python3 "$SCRIPT_DIR/registry.py" render-branch-map "$CD_DIR" >/dev/null 2>&1 || true; }

case "$rel" in
  registry.json)
    render
    ;;
  branches/*/completion-report.md)
    # The branch wrote its report (via /conductor-cc:cd-complete, i.e. user-confirmed). The branch
    # cannot edit registry.json through tools, so the hook performs the transition.
    bid="${rel#branches/}"; bid="${bid%/completion-report.md}"
    if [ -n "$bid" ] && [ -n "$BRANCH_ID" ]; then
      CD_BRANCH="$BRANCH_ID" \
        python3 "$SCRIPT_DIR/registry.py" mark-report-ready "$CD_DIR" "$bid" \
        >/dev/null 2>&1 || true
    fi
    ;;
esac

exit 0
