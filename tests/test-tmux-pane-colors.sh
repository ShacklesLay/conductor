#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="${REPO_ROOT_OVERRIDE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SCRIPT="$REPO_ROOT/claude-code/scripts/tmux-pane-colors.sh"
FIXTURE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/conductor-pane-colors.XXXXXX")"
SOCKET="pane-colors-$$"

cleanup() {
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  rm -rf "$FIXTURE_ROOT"
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

run_colour() {
  local args=() arg quoted command
  for arg in "$@"; do
    printf -v quoted '%q' "$arg"
    args+=("$quoted")
  done
  printf -v command '%q %s' "$SCRIPT" "${args[*]}"
  tmux -L "$SOCKET" run-shell "$command"
}

pane_colour() {
  tmux -L "$SOCKET" show-options -pqv -t "$1" @pane_color 2>/dev/null || true
}

assert_styled() {
  local pane="$1" expected="$2" actual
  actual="$(pane_colour "$pane")"
  [[ "$actual" == "$expected" ]] || fail "$pane colour: expected $expected, got $actual"
  [[ "$(tmux -L "$SOCKET" show-options -pv -t "$pane" window-style)" == "fg=$expected" ]] \
    || fail "$pane inactive style does not match $expected"
  [[ "$(tmux -L "$SOCKET" show-options -pv -t "$pane" window-active-style)" == "fg=$expected" ]] \
    || fail "$pane active style does not match $expected"
}

bash -n "$SCRIPT"

tmux -L "$SOCKET" -f /dev/null new-session -d -s colours 'sleep 120'
tmux -L "$SOCKET" set-option -g @pane-color-state "$FIXTURE_ROOT/pane-colors.tsv"
tmux -L "$SOCKET" set-option -g @pane-color-palette 'colour117 colour150 colour215'
tmux -L "$SOCKET" set-hook -g 'after-new-session[100]' \
  "run-shell -b '$SCRIPT assign #{pane_id}'"
tmux -L "$SOCKET" set-hook -g 'after-new-window[100]' \
  "run-shell -b '$SCRIPT assign #{pane_id}'"
tmux -L "$SOCKET" set-hook -g 'after-split-window[100]' \
  "run-shell -b '$SCRIPT assign #{pane_id}'"

first="$(tmux -L "$SOCKET" list-panes -t colours:0 -F '#{pane_id}')"
run_colour apply-all
assert_styled "$first" colour117

second="$(tmux -L "$SOCKET" split-window -dPF '#{pane_id}' -t "$first" 'sleep 120')"
i=0
while [[ -z "$(pane_colour "$second")" && "$i" -lt 100 ]]; do
  sleep 0.02
  i=$((i + 1))
done
[[ -n "$(pane_colour "$second")" ]] || fail "after-split-window did not colour the new pane"
assert_styled "$second" colour150

# Pane-local options follow the pane when it becomes a new window.
second_colour="$(pane_colour "$second")"
tmux -L "$SOCKET" break-pane -d -s "$second" -t colours:
assert_styled "$second" "$second_colour"

# Persist the logical pane slots, then recreate the server with different
# temporary colours and prove restore overwrites them with the saved mapping.
run_colour save ignored-resurrect-layout-path
[[ -s "$FIXTURE_ROOT/pane-colors.tsv" ]] || fail "state sidecar was not written"
grep -q $'^pane\tcolours\t0\t0\tcolour117$' "$FIXTURE_ROOT/pane-colors.tsv" \
  || fail "first pane mapping missing from sidecar"
grep -q $'^pane\tcolours\t1\t0\tcolour150$' "$FIXTURE_ROOT/pane-colors.tsv" \
  || fail "moved pane mapping missing from sidecar"

tmux -L "$SOCKET" kill-server
SOCKET="${SOCKET}-restored"
tmux -L "$SOCKET" -f /dev/null new-session -d -s colours 'sleep 120'
tmux -L "$SOCKET" new-window -d -t colours:1 'sleep 120'
tmux -L "$SOCKET" set-option -g @pane-color-state "$FIXTURE_ROOT/pane-colors.tsv"
tmux -L "$SOCKET" set-option -g @pane-color-palette 'colour215 colour150 colour117'
run_colour apply-all
restored_first="$(tmux -L "$SOCKET" list-panes -t colours:0 -F '#{pane_id}')"
restored_second="$(tmux -L "$SOCKET" list-panes -t colours:1 -F '#{pane_id}')"
[[ "$(pane_colour "$restored_first")" == colour215 ]] \
  || fail "restart fixture did not begin with a different temporary colour"
run_colour restore
assert_styled "$restored_first" colour117
assert_styled "$restored_second" colour150

# The persisted file is pane-scoped only: no conductor branch identity leaks in.
if grep -qiE 'branch|cd-' "$FIXTURE_ROOT/pane-colors.tsv"; then
  fail "sidecar unexpectedly contains branch identity"
fi

# Conductor launchers must not race or override the tmux lifecycle owner.
for file in \
  "$REPO_ROOT/claude-code/scripts/cd-tmux.sh" \
  "$REPO_ROOT/commands-src/cd-enter.body.md" \
  "$REPO_ROOT/commands-src/cd-refresh.body.md" \
  "$REPO_ROOT/commands-src/cd-explainer.body.md"; do
  if grep -Eq 'pick-color|select-pane[^[:cntrl:]]+-P' "$file"; then
    fail "conductor still owns pane colour in $file"
  fi
done

printf 'PASS: pane colours auto-assign, follow moves, and restore across server restart\n'
