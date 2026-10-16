#!/usr/bin/env bash
# Several conductors in one repo (e.g. <repo>/.conductor + <repo>/modA/.conductor) may share one
# tmux session, and every one of them allocates CD-001… and stamps its master CD-MAIN. find-pane
# must only ever resolve a pane owned by the CALLER's conductor — otherwise deliver/notify/merge
# land in another module's pane and still report success. Pinned here against a tmux mock.
set -euo pipefail

REPO_ROOT="${REPO_ROOT_OVERRIDE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SCRIPT="$REPO_ROOT/claude-code/scripts/cd-tmux.sh"
BRANCH_ID_SCRIPT="$REPO_ROOT/claude-code/scripts/session-branch-id.sh"
FIXTURE_ROOT="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/conductor-ownership.XXXXXX")" && pwd -P)"
trap 'rm -rf "$FIXTURE_ROOT"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

ROOT="$FIXTURE_ROOT/repo"            # outer conductor
MODA="$ROOT/modA"                    # nested module conductor
WT="$FIXTURE_ROOT/wt"                # worktree whose .conductor symlinks the outer one
PLAIN="$FIXTURE_ROOT/plain"          # no conductor anywhere above
mkdir -p "$ROOT/.conductor" "$MODA/.conductor" "$MODA/sub" "$WT" "$PLAIN"
ln -s "$ROOT/.conductor" "$WT/.conductor"
RC="$ROOT/.conductor"; MC="$MODA/.conductor"

MOCK_BIN="$FIXTURE_ROOT/mock-bin"; MOCK_DIR="$FIXTURE_ROOT/mock-state"
mkdir -p "$MOCK_BIN" "$MOCK_DIR"
# list-panes serves $MOCK_DIR/panes verbatim (rows already in find-pane's field order);
# set/show-options record and serve pane options through $MOCK_DIR/opt.<pane>.<name>.
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'case "${1:-}" in' \
  '  list-panes) case "$*" in *@cd_session*) cat "$MOCK_DIR/session-panes" 2>/dev/null ;; *) cat "$MOCK_DIR/panes" 2>/dev/null ;; esac ;;' \
  '  set) shift; [ "$1" = -p ] && shift; [ "$1" = -t ] && { p="$2"; shift 2; }; printf "%s" "$2" > "$MOCK_DIR/opt.$p.$1" ;;' \
  '  show-options) for a; do case "$a" in @*) n="$a";; %*) p="$a";; esac; done; cat "$MOCK_DIR/opt.$p.$n" 2>/dev/null ;;' \
  'esac' > "$MOCK_BIN/tmux"
chmod +x "$MOCK_BIN/tmux"

tm() { env TMUX=fake TMUX_PANE="${PANE:-%0}" MOCK_DIR="$MOCK_DIR" PATH="$MOCK_BIN:$PATH" "$@"; }
find_in() { (cd "$1" && tm bash "$SCRIPT" find-pane "$2"); }
expect_find() { # expect_find <cwd> <branch> <expected "pane|cmd" or empty> <msg>
  local got; got="$(find_in "$1" "$2")"
  [ "$got" = "$3" ] || fail "$4 (cwd=$1 find-pane $2: expected '$3', got '$got')"
}

# fields: pane_id|pane_current_command|@cd_branch|@cd_conductor|pane_current_path|pane_title
cat > "$MOCK_DIR/panes" <<EOF
%1|claude|CD-001|$MC|$MODA|modA branch
%2|codex|CD-001|$RC|$ROOT|streaming
%3|claude|CD-MAIN|$RC|$ROOT|root master
%4|codex|CD-MAIN|$MC|$MODA|modA master
%5|claude|CD-002||$MODA|legacy unstamped modA pane
%6|claude|||$ROOT|[CD-003][branch] legacy titled root pane
%7|claude|||$MODA|[CD-003][branch] legacy titled modA pane
EOF

# (1) the same id in two conductors resolves to the caller's own pane, whatever the order.
expect_find "$ROOT" CD-001 "%2|codex"  "outer conductor picked modA's CD-001"
expect_find "$MODA" CD-001 "%1|claude" "modA picked the outer CD-001"
# (2) "master" is per conductor, and a session in a subdir of the module still belongs to it.
expect_find "$ROOT"     master "%3|claude" "outer master lookup crossed conductors"
expect_find "$MODA/sub" master "%4|codex"  "modA master lookup from a subdir crossed conductors"
# (3) unstamped legacy panes fall back to the conductor of their working directory.
expect_find "$MODA" CD-002 "%5|claude" "legacy modA pane not found from modA"
expect_find "$ROOT" CD-002 ""          "legacy modA pane leaked into the outer conductor"
# (4) the title fallback is ownership-scoped too.
expect_find "$ROOT" CD-003 "%6|claude" "title fallback picked the wrong conductor (outer)"
expect_find "$MODA" CD-003 "%7|claude" "title fallback picked the wrong conductor (modA)"
# (5) a worktree whose .conductor symlinks the outer one IS the outer conductor.
expect_find "$WT" CD-001 "%2|codex" "worktree with symlinked .conductor lost its owner"
# (6) off any conductor there is nothing to scope by: first match, as before this change.
expect_find "$PLAIN" CD-001 "%1|claude" "off-conductor lookup should stay unscoped"

# (7) stamping: brand-pane and stamp-conductor record the PHYSICAL .conductor path.
(cd "$MODA/sub" && PANE=%9 tm bash "$SCRIPT" brand-pane CD-004 %9)
[ "$(cat "$MOCK_DIR/opt.%9.@cd_conductor" 2>/dev/null)" = "$MC" ] || fail "brand-pane did not stamp @cd_conductor=$MC"
[ "$(cat "$MOCK_DIR/opt.%9.@cd_branch" 2>/dev/null)" = "CD-004" ] || fail "brand-pane lost @cd_branch"
(cd "$WT" && tm bash "$SCRIPT" stamp-conductor %8)
[ "$(cat "$MOCK_DIR/opt.%8.@cd_conductor")" = "$RC" ] || fail "worktree stamp is not the physical outer .conductor"
(cd "$PLAIN" && tm bash "$SCRIPT" stamp-conductor %10)
[ ! -e "$MOCK_DIR/opt.%10.@cd_conductor" ] || fail "stamp-conductor stamped a pane outside any conductor"
(cd "$PLAIN" && tm bash "$SCRIPT" stamp-conductor %11 "$WT/.conductor")
[ "$(cat "$MOCK_DIR/opt.%11.@cd_conductor")" = "$RC" ] || fail "explicit conductor dir was not resolved physically"

# (8) resume recovery refuses a pane anchor stamped for another conductor.
printf '{"master":{"session_id":"m"},"branches":{"CD-001":{"status":"active"}}}\n' > "$RC/registry.json"
mkdir -p "$RC/branches/CD-001"; printf 'brief\n' > "$RC/branches/CD-001/brief.md"
printf '%s' CD-001 > "$MOCK_DIR/opt.%20.@cd_branch"; printf '%s' "$MC" > "$MOCK_DIR/opt.%20.@cd_conductor"
printf '%s' CD-001 > "$MOCK_DIR/opt.%21.@cd_branch"; printf '%s' "$RC" > "$MOCK_DIR/opt.%21.@cd_conductor"
printf '%s' CD-001 > "$MOCK_DIR/opt.%22.@cd_branch"
printf '%%20|999|s1|title\n' > "$MOCK_DIR/session-panes"
got="$(PANE=%20 tm bash "$BRANCH_ID_SCRIPT" "$RC" "" s1 resume || true)"
[ -z "$got" ] || fail "resume recovered '$got' from a pane owned by another conductor"
printf '%%21|999|s1|title\n' > "$MOCK_DIR/session-panes"
got="$(PANE=%21 tm bash "$BRANCH_ID_SCRIPT" "$RC" "" s1 resume || true)"
[ "$got" = CD-001 ] || fail "resume did not recover from a pane owned by this conductor (got '$got')"
printf '%%22|999|s1|title\n' > "$MOCK_DIR/session-panes"
got="$(PANE=%22 tm bash "$BRANCH_ID_SCRIPT" "$WT/.conductor" "" s1 resume || true)"
[ "$got" = CD-001 ] || fail "resume did not recover from an unstamped legacy pane (got '$got')"

echo "pane ownership: OK"
