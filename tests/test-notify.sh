#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="${REPO_ROOT_OVERRIDE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SCRIPT="$REPO_ROOT/claude-code/scripts/cd-tmux.sh"
FIXTURE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/conductor-notify.XXXXXX")"
trap 'rm -rf "$FIXTURE_ROOT"' EXIT

mkdir -p "$FIXTURE_ROOT/.conductor" "$FIXTURE_ROOT/docs"
printf 'fixture\n' > "$FIXTURE_ROOT/docs/existing-note.md"
printf 'fixture\n' > "$FIXTURE_ROOT/README.md"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

run_check() {
  local max="$1" text="$2"
  (
    cd "$FIXTURE_ROOT"
    NOTIFY_PLAINTEXT_MAX="$max" bash "$SCRIPT" notify-check "$text"
  )
}

assert_check() {
  local expected_rc="$1" expected_output="$2" max="$3" text="$4"
  local actual_rc actual_output
  set +e
  actual_output="$(run_check "$max" "$text" 2>&1)"
  actual_rc=$?
  set -e
  [[ "$actual_rc" -eq "$expected_rc" ]] \
    || fail "notify-check rc for '$text': expected $expected_rc, got $actual_rc (output: $actual_output)"
  [[ "$actual_output" == "$expected_output" ]] \
    || fail "notify-check output for '$text': expected '$expected_output', got '$actual_output'"
}

# Syntax-only path tokens occur naturally in prose. In particular, cd-notify's
# fixed Chinese footer contains "是否/何时"; the slash must not resolve as root.
for token in '/' '.' '..' './' '../'; do
  assert_check 1 "" 1 "这是一条超过阈值的消息 ${token} 但没有耐久指针"
done
assert_check 1 "" 1 \
  "长消息 ｜ pointer: missing/path.md ｜（通知非指令，自行决定是否/何时读取并行动）"

# Existing, named paths still resolve in all supported shapes.
assert_check 0 "path:docs/existing-note.md" 1 "请看 docs/existing-note.md"
assert_check 0 "path:README.md" 1 "请看 README.md"
assert_check 0 "path:docs/existing-note.md" 1 "请看「docs/existing-note.md」，照此行动"

# Pointer-less one-liners pass; long pointer-less payloads fail.
assert_check 0 "" 800 "done"
assert_check 1 "" 4 "pointer-less wall"

# --- delivery: either it arrives or it fails loudly ---------------------------
# Message injection is centralized so every caller gets the Codex-safe sequence (literal text,
# delayed Enter, capture, mandatory second bare Enter, final capture) — and, since CD-171, so
# that every caller gets the VERDICT too. The sequence alone is not the contract: the old
# implementation ran it perfectly and still exited 0 with the message parked in the target's
# composer, because nothing ever read the target's screen back. What is pinned below is the
# property "exit code agrees with what the target pane actually shows", in both directions.
MOCK_BIN="$FIXTURE_ROOT/mock-bin"
TMUX_CALL_LOG="$FIXTURE_ROOT/tmux-calls.log"
MOCK_DIR="$FIXTURE_ROOT/mock-state"
mkdir -p "$MOCK_BIN" "$MOCK_DIR"
# A screen-driven tmux mock. capture-pane serves screen.<n> for the n-th call (falling back to
# screen.last), so a test can hand back "composer clear" on the pre-flight read and "still
# holding" on every read after the send — which is exactly the shape of the bug being pinned.
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'printf "%s\n" "$*" >> "$TMUX_CALL_LOG"' \
  'case "${1:-}" in' \
  '  display-message)' \
  '    case "$*" in' \
  '      *cursor_y*)     printf "%s\n" "${MOCK_CURSOR_Y-0}" ;;' \
  '      *pane_in_mode*) printf "%s\n" "${MOCK_IN_MODE-0}" ;;' \
  '      *)              printf "\n" ;;' \
  '    esac ;;' \
  '  list-panes)      cat "$MOCK_DIR/panes" 2>/dev/null ;;' \
  '  capture-pane)' \
  '    n=$(( $(cat "$MOCK_DIR/n" 2>/dev/null || echo 0) + 1 )); printf "%s" "$n" > "$MOCK_DIR/n"' \
  '    if [ -f "$MOCK_DIR/screen.$n" ]; then cat "$MOCK_DIR/screen.$n"; else cat "$MOCK_DIR/screen.last"; fi ;;' \
  'esac' \
  > "$MOCK_BIN/tmux"
chmod +x "$MOCK_BIN/tmux"

reset_mock() { : > "$TMUX_CALL_LOG"; rm -f "$MOCK_DIR"/screen.* "$MOCK_DIR/n"; }
run_inject() { # run_inject <extra-env…> -- runs inject-message against the mock
  env TMUX_CALL_LOG="$TMUX_CALL_LOG" MOCK_DIR="$MOCK_DIR" CD_TMUX_SUBMIT_DELAY=0 \
      CD_TMUX_RETRY_DELAY=0 CD_TMUX_VERIFY_SETTLE=0 PATH="$MOCK_BIN:$PATH" "$@" \
      bash "$SCRIPT" inject-message '%7' 'message with Enter and spaces'
}
# `set -e` is on, so a deliberately-failing command must never be a bare statement.
rc_of() { local r; set +e; "$@" >/dev/null 2>&1; r=$?; set -e; printf '%s' "$r"; }
# Sets OUT/RC in the CALLER's shell — a command substitution would run it in a subshell and
# throw the exit code away, which is the very mistake this suite exists to catch.
OUT=""; RC=0
out_of() { set +e; OUT="$("$@" 2>&1)"; RC=$?; set -e; }
refute() { local pat="$1" file="$2" msg="$3"; if grep -Fq "$pat" "$file"; then fail "$msg"; fi; }

# (1) composer clears -> exit 0, and the Codex-safe key sequence is still exactly what it was.
reset_mock
printf '❯ \n' > "$MOCK_DIR/screen.last"
run_inject env >/dev/null || fail "inject-message failed against a composer that cleared"
expected_calls="$FIXTURE_ROOT/expected-tmux-calls.log"
printf '%s\n' \
  'display-message -p -t %7 #{pane_in_mode}' \
  'display-message -p -t %7 #{cursor_y}' \
  'capture-pane -e -t %7 -p' \
  'send-keys -l -t %7 message with Enter and spaces' \
  'send-keys -t %7 Enter' \
  'capture-pane -t %7 -p' \
  'send-keys -t %7 Enter' \
  'capture-pane -t %7 -p' \
  'display-message -p -t %7 #{pane_in_mode}' \
  'display-message -p -t %7 #{cursor_y}' \
  'capture-pane -e -t %7 -p' \
  > "$expected_calls"
cmp "$expected_calls" "$TMUX_CALL_LOG" \
  || fail "inject-message no longer pre-flights, or dropped the double-Enter/capture sequence"

# (2) the gate must be able to go red: a composer that never clears is NOT a delivery.
#     CJK on purpose — the strip runs under an explicit UTF-8 locale, and in the C locale
#     [[:alnum:]] is ASCII-only, which would strip a Chinese message to nothing and call it sent.
reset_mock
printf '❯ \n' > "$MOCK_DIR/screen.1"          # pre-flight sees an empty composer: the send proceeds
printf '❯ 没提交的中文\n' > "$MOCK_DIR/screen.last"   # every read after the send still shows the text
rc="$(rc_of run_inject env)"
[ "$rc" -ne 0 ] || fail "inject-message reported success while the composer still held the text"
[ "$rc" -eq 5 ] || fail "a composer that never clears must exit 5, got $rc"
grep -Fq 'send-keys -t %7 Enter' "$TMUX_CALL_LOG" \
  || fail "inject-message did not retry bare Enters before giving up"

# (3) pre-flight: a target that is NOT at an empty composer (dialog open, half-typed text) must
#     be refused BEFORE a single keystroke is sent. Typing into a dialog answers it.
reset_mock
printf ' ❯ 1. Yes, I trust this folder\n' > "$MOCK_DIR/screen.last"
rc="$(rc_of run_inject env)"
[ "$rc" -eq 7 ] || fail "injecting into a pane parked on a dialog must exit 7, got $rc"
refute 'send-keys' "$TMUX_CALL_LOG" \
  "inject-message sent keystrokes to a pane that was not at an empty composer"

# (4) unverifiable is NOT success: no cursor position -> hard failure, nothing sent.
reset_mock
printf '❯ \n' > "$MOCK_DIR/screen.last"
rc="$(rc_of run_inject env MOCK_CURSOR_Y=)"
[ "$rc" -eq 6 ] || fail "an unreadable cursor must exit 6 (treat as not delivered), got $rc"

# (5) a locale where the strip cannot work must fail closed rather than read "empty".
reset_mock
printf '❯ 没提交的中文\n' > "$MOCK_DIR/screen.last"
rc="$(rc_of run_inject env CD_TMUX_LOCALE=C)"
[ "$rc" -eq 6 ] || fail "a non-UTF-8 locale must fail closed, got $rc"

# (6) tmux copy-mode: scrolling a pane back leaves cursor_y and capture-pane answering
#     normally about the SCROLLED view, so the composer reads "clear" — while every keystroke
#     goes to copy-mode's key table and reaches the agent never. Measured on a live pane:
#     DELIVERED, exit 0, zero occurrences in the receiver's scrollback. `pane_in_mode` is the
#     only honest signal, and it must be consulted BEFORE anything is sent.
reset_mock
# A screen every other check calls EMPTY, so pane_in_mode is the only thing that can refuse it.
printf '❯ \n' > "$MOCK_DIR/screen.last"
rc="$(rc_of run_inject env MOCK_IN_MODE=1)"
[ "$rc" -eq 7 ] || fail "a pane in tmux copy-mode must exit 7, got $rc"
refute 'send-keys' "$TMUX_CALL_LOG" \
  "inject-message sent keystrokes to a pane in copy-mode — copy-mode eats them, the agent gets nothing"
reset_mock; printf '❯ \n' > "$MOCK_DIR/screen.last"
rc="$(rc_of run_inject env MOCK_IN_MODE=0)"
[ "$rc" -eq 0 ] || fail "the same screen out of copy-mode must deliver — the mode flag is the only difference, got $rc"

# (7) ghost text: Claude Code renders a SUGGESTED next instruction inside the composer, dimmed
#     and never accepted. A plain capture cannot tell it from typed text, so the pane reads
#     "holding" and delivery is refused forever — a false RED that silences the channel while
#     looking like correct caution (measured on 7 live panes at once, branch panes included).
#     `capture-pane -e` keeps the SGR: ghost sits inside a dim (SGR 2) span, typed text does not.
reset_mock
printf '\033[39m❯ \302\240\033[2m给 ai-club-a9 发条消息试试\033[0m\033[39m\033[49m\n' > "$MOCK_DIR/screen.last"
rc="$(rc_of run_inject env)"
[ "$rc" -eq 0 ] || fail "a composer holding only ghost suggestion text must count as empty, got rc=$rc"

# (8) …but ghost text must not become a blanket excuse: real input alongside it still blocks.
reset_mock
printf '\033[39m❯ \302\240真手输的字\033[2m 建议尾巴\033[0m\033[39m\n' > "$MOCK_DIR/screen.last"
rc="$(rc_of run_inject env)"
[ "$rc" -eq 7 ] || fail "typed text next to ghost text must still block the send, got rc=$rc"

# (9) `38;5;2` is COLOUR INDEX 2, not the dim attribute. A parser that just scans the parameter
#     list for a "2" would read the prompt's own colour as dimness and blank the entire line —
#     turning every held message into "delivered", which is the exact failure this file exists
#     to prevent. Real input painted in that colour must still register.
reset_mock
printf '\033[38;5;2m❯ 真手输的字\033[0m\n' > "$MOCK_DIR/screen.last"
rc="$(rc_of run_inject env)"
[ "$rc" -eq 7 ] || fail "SGR 38;5;2 (colour index 2) was mistaken for the dim attribute, got rc=$rc"

# --- deliver: one branch id in, one verdict out -------------------------------
run_deliver() { # run_deliver <branch> <extra-env…>
  local b="$1"; shift
  # Run inside the fixture: find-pane only resolves panes owned by the caller's .conductor, and
  # the mock panes below sit in the fixture project (whose cwd-derived owner is its .conductor).
  (cd "$FIXTURE_ROOT" && env TMUX=fake TMUX_CALL_LOG="$TMUX_CALL_LOG" MOCK_DIR="$MOCK_DIR" CD_TMUX_SUBMIT_DELAY=0 \
      CD_TMUX_RETRY_DELAY=0 CD_TMUX_VERIFY_SETTLE=0 PATH="$MOCK_BIN:$PATH" "$@" \
      bash "$SCRIPT" deliver "$b" 'heads-up')
}

reset_mock
printf '❯ \n' > "$MOCK_DIR/screen.last"
# rows: pane_id|pane_current_command|@cd_branch|@cd_conductor|pane_current_path|pane_title
printf '%%7|claude|CD-LIVE||%s|title\n%%8|bash|CD-DEAD||%s|title\n' "$FIXTURE_ROOT" "$FIXTURE_ROOT" > "$MOCK_DIR/panes"

rc="$(rc_of run_deliver CD-NOSUCH)"
[ "$rc" -eq 3 ] || fail "deliver to a branch with no pane must exit 3, got $rc"

reset_mock; printf '❯ \n' > "$MOCK_DIR/screen.last"
rc="$(rc_of run_deliver CD-DEAD)"
[ "$rc" -eq 4 ] || fail "deliver to a pane running a bare shell must exit 4, got $rc"
refute 'send-keys' "$TMUX_CALL_LOG" \
  "deliver typed into a pane whose agent had exited — that runs the text as a shell command"

reset_mock; printf '❯ \n' > "$MOCK_DIR/screen.last"
out_of run_deliver CD-LIVE; out="$OUT"; rc="$RC"
[ "$rc" -eq 0 ] || fail "deliver to a live agent pane must exit 0, got $rc"
grep -Fq 'DELIVERED CD-LIVE' <<<"$out" || fail "deliver did not print a DELIVERED verdict line"

reset_mock
printf '❯ \n' > "$MOCK_DIR/screen.1"
printf '❯ 没提交的中文\n' > "$MOCK_DIR/screen.last"
out_of run_deliver CD-LIVE; out="$OUT"; rc="$RC"
[ "$rc" -eq 5 ] || fail "deliver must report a message left in the composer as rc=5, got $rc"
grep -Fq 'NOT-DELIVERED CD-LIVE' <<<"$out" || fail "deliver did not print a NOT-DELIVERED verdict line"

# The command bodies must take their verdict from that exit code rather than from prose.
for file in \
  "$REPO_ROOT/commands-src/cd-notify.body.md" \
  "$REPO_ROOT/claude-code/commands/cd-notify.md" \
  "$REPO_ROOT/skills/cd-notify/SKILL.md" \
  "$REPO_ROOT/commands-src/cd-broadcast.body.md" \
  "$REPO_ROOT/claude-code/commands/cd-broadcast.md" \
  "$REPO_ROOT/skills/cd-broadcast/SKILL.md"; do
  grep -Fq 'deliver' "$file" \
    || fail "$file does not route delivery through the deliver subcommand"
  grep -Fq 'NOT-DELIVERED' "$file" \
    || fail "$file does not tell the caller to report the NOT-DELIVERED reason"
  grep -Fq 'mandatory second bare' "$file" \
    || fail "$file no longer documents the mandatory second bare Enter"
  grep -Fq 'is not a successful' "$file" \
    || fail "$file does not forbid summarising a partially-failed batch as done"
  # Free text must never be interpolated into a double-quoted shell string: the caller's shell
  # command-substitutes backticks and expands $ BEFORE deliver sees the message, so it arrives
  # hollowed out and every downstream check confirms the mangled text as delivered.
  grep -Fq "<<'CD_MSG'" "$file" \
    || fail "$file does not build the message with a quoted heredoc"
done

# Nothing may hand a raw pane id to inject-message from a command body any more: the pane id is
# where the skipped-check failures got in (a stamped pane outlives the agent that owned it).
for file in "$REPO_ROOT"/commands-src/*.body.md; do
  if grep -Eq 'inject-message "?\$?\{?P' "$file"; then
    fail "$file still injects by pane id instead of calling deliver with a branch id"
  fi
done

for file in \
  "$REPO_ROOT/commands-src/cd-enter.body.md" \
  "$REPO_ROOT/claude-code/commands/cd-enter.md" \
  "$REPO_ROOT/skills/cd-enter/SKILL.md"; do
  grep -Fq '`pane_title` is not a branch id in codex' "$file" \
    || fail "$file does not document the Codex pane-title difference"
  grep -Fq 'Long injected messages need a second Enter' "$file" \
    || fail "$file does not document the Codex injection difference"
  if grep -Fq 'No `Stop` event' "$file"; then
    fail "$file repeats the retired claim that Codex has no Stop hook"
  fi
done

for file in \
  "$REPO_ROOT/commands-src/cd-notify.meta.yaml" \
  "$REPO_ROOT/claude-code/commands/cd-notify.md" \
  "$REPO_ROOT/skills/cd-notify/SKILL.md" \
  "$REPO_ROOT/commands-src/cd-broadcast.meta.yaml" \
  "$REPO_ROOT/claude-code/commands/cd-broadcast.md" \
  "$REPO_ROOT/skills/cd-broadcast/SKILL.md"; do
  grep -Fq 'branch=#{@cd_branch}' "$file" \
    || fail "$file does not expose stable branch ids in the human pane list"
done

# --- sender identity (self-id) -------------------------------------------------
# Regression guard for the 2026-08-12 incident: `${CD_BRANCH:-master}` made EVERY
# session with CD_BRANCH unset sign as master, so an unmanaged session in the same
# repo could send a claim carrying master's authority. Fail CLOSED: only a session
# whose id matches .master.session_id may sign "master".
run_self_id() { ( cd "$FIXTURE_ROOT" && env "$@" bash "$SCRIPT" self-id ); }

printf '{"master":{"session_id":"SID-MASTER"},"branches":{}}\n' > "$FIXTURE_ROOT/.conductor/registry.json"

got="$(run_self_id CD_BRANCH=CD-042 CLAUDE_CODE_SESSION_ID=whatever)"
[ "$got" = "CD-042|CD-042" ] || fail "bound branch must sign as itself, got '$got'"

got="$(run_self_id CD_BRANCH= CLAUDE_CODE_SESSION_ID=SID-MASTER)"
[ "$got" = "master|master" ] || fail "registered master session must sign master, got '$got'"

got="$(run_self_id CD_BRANCH= CLAUDE_CODE_SESSION_ID=SID-STRANGER)"
case "$got" in
  unbound\|*) : ;;
  *) fail "an unregistered session must NOT sign as master, got '$got'" ;;
esac
case "${got#*|}" in
  *master*) : ;;
  *) fail "the unbound wire label must carry its own 非 master 口径 caveat, got '${got#*|}'" ;;
esac

# no session id at all (e.g. a codex session): still must not claim master
got="$(run_self_id CD_BRANCH= CLAUDE_CODE_SESSION_ID=)"
case "$got" in unbound\|*) : ;; *) fail "missing session id must fail closed, got '$got'" ;; esac

# no registry to compare against: still must not claim master
rm -f "$FIXTURE_ROOT/.conductor/registry.json"
got="$(run_self_id CD_BRANCH= CLAUDE_CODE_SESSION_ID=SID-MASTER)"
case "$got" in unbound\|*) : ;; *) fail "missing registry must fail closed, got '$got'" ;; esac

# the command bodies must take identity from the script, never from `${CD_BRANCH:-master}`
for file in \
  "$REPO_ROOT/commands-src/cd-notify.meta.yaml" \
  "$REPO_ROOT/commands-src/cd-notify.body.md" \
  "$REPO_ROOT/claude-code/commands/cd-notify.md" \
  "$REPO_ROOT/skills/cd-notify/SKILL.md"; do
  if grep -Fq 'CD_BRANCH:-master' "$file"; then
    fail "$file still defaults an unbound sender to master"
  fi
  grep -Fq 'self-id' "$file" || fail "$file does not resolve the sender via self-id"
done
grep -Fq 'SELF_LABEL' "$REPO_ROOT/claude-code/commands/cd-notify.md" \
  || fail "cd-notify does not put the self-id label on the wire"

"$REPO_ROOT/sync-commands.sh" --check >/dev/null

printf 'PASS: notify pointer gate, Codex-safe injection sequence, and sender identity\n'
