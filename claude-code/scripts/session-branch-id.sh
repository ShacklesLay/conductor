#!/usr/bin/env bash
# Resolve the branch requested by a SessionStart hook.
#
# Explicit CD_BRANCH wins. Otherwise an existing branch binding is reused. As a
# resume-only fallback, an unbound session may recover from the stable tmux pane
# option written by cd-enter, but only after a master exists and only when the
# anchor names a real registry branch with a brief.
set -uo pipefail

CD_DIR="${1:-}"
EXPLICIT_BRANCH="${2:-}"
SESSION_ID="${3:-}"
SOURCE="${4:-}"

[ -d "$CD_DIR" ] && [ -f "$CD_DIR/registry.json" ] || exit 1

valid_branch() {
  local branch_id="$1"
  [[ "$branch_id" =~ ^CD-[A-Za-z0-9][A-Za-z0-9_-]*$ ]] || return 1
  [ "$branch_id" != "CD-MAIN" ] || return 1
  [ -f "$CD_DIR/branches/$branch_id/brief.md" ] || return 1
  jq -e --arg b "$branch_id" \
    '.branches[$b] | type == "object" and
      (.status == "brief_ready" or .status == "active" or
       .status == "blocked" or .status == "completion_suggested")' \
    "$CD_DIR/registry.json" >/dev/null 2>&1
}

if [ -n "$EXPLICIT_BRANCH" ]; then
  valid_branch "$EXPLICIT_BRANCH" || exit 1
  printf '%s' "$EXPLICIT_BRANCH"
  exit 0
fi

if [ -n "$SESSION_ID" ] && [ -f "$CD_DIR/bindings/$SESSION_ID.json" ]; then
  role="$(jq -r '.role // empty' "$CD_DIR/bindings/$SESSION_ID.json" 2>/dev/null || true)"
  branch_id="$(jq -r '.branch_id // empty' "$CD_DIR/bindings/$SESSION_ID.json" 2>/dev/null || true)"
  [ "$role" = "branch" ] && valid_branch "$branch_id" || exit 1
  printf '%s' "$branch_id"
  exit 0
fi

# Never let pane recovery turn the first session in a project into a branch:
# master_candidate retains its existing "create/adopt master first" semantics.
master_sid="$(jq -r '.master.session_id // empty' "$CD_DIR/registry.json" 2>/dev/null || true)"
[ -n "$master_sid" ] && [ "$master_sid" != "$SESSION_ID" ] || exit 1
# A new session in a reused terminal is not a resumed branch. In particular an
# app-server may inherit the launcher's old pane for every newly created thread.
[ "$SOURCE" = resume ] || exit 1
if [ -z "${TMUX:-}" ] && [ -n "${ORCA_PANE_KEY:-}${ORCA_TERMINAL_HANDLE:-}" ]; then
  branch_id="$(python3 "$(dirname "$0")/cd-orca.py" recover-branch "$CD_DIR" "$SESSION_ID" 2>/dev/null || true)"
  valid_branch "$branch_id" || exit 1
  printf '%s' "$branch_id"
  exit 0
fi
pane="$(python3 "$(dirname "$0")/session-pane.py" "$SESSION_ID")"
[ -n "$pane" ] || exit 1

# A pane stamped for ANOTHER conductor (module dirs may each hold one) carries an id that only
# means something there — the same CD-NNN may exist here as an unrelated branch.
pane_owner="$(tmux show-options -p -t "$pane" -v @cd_conductor 2>/dev/null || true)"
[ -z "$pane_owner" ] || [ "$pane_owner" = "$(cd "$CD_DIR" 2>/dev/null && pwd -P)" ] || exit 1
branch_id="$(tmux show-options -p -t "$pane" -v @cd_branch 2>/dev/null || true)"
valid_branch "$branch_id" || exit 1
printf '%s' "$branch_id"
