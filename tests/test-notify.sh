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

# Message injection is centralized so every caller gets the Codex-safe sequence:
# literal text, delayed Enter, capture, mandatory second bare Enter, final capture.
MOCK_BIN="$FIXTURE_ROOT/mock-bin"
TMUX_CALL_LOG="$FIXTURE_ROOT/tmux-calls.log"
mkdir -p "$MOCK_BIN"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'printf "%s\n" "$*" >> "$TMUX_CALL_LOG"' \
  'if [[ "${1:-}" == "capture-pane" ]]; then printf "captured\n"; fi' \
  > "$MOCK_BIN/tmux"
chmod +x "$MOCK_BIN/tmux"

TMUX_CALL_LOG="$TMUX_CALL_LOG" CD_TMUX_SUBMIT_DELAY=0 PATH="$MOCK_BIN:$PATH" \
  bash "$SCRIPT" inject-message '%7' 'message with Enter and spaces' >/dev/null

expected_calls="$FIXTURE_ROOT/expected-tmux-calls.log"
printf '%s\n' \
  'send-keys -l -t %7 message with Enter and spaces' \
  'send-keys -t %7 Enter' \
  'capture-pane -t %7 -p' \
  'send-keys -t %7 Enter' \
  'capture-pane -t %7 -p' \
  > "$expected_calls"
cmp "$expected_calls" "$TMUX_CALL_LOG" \
  || fail "inject-message did not use the required double-Enter/capture sequence"

for file in \
  "$REPO_ROOT/commands-src/cd-notify.body.md" \
  "$REPO_ROOT/claude-code/commands/cd-notify.md" \
  "$REPO_ROOT/skills/cd-notify/SKILL.md" \
  "$REPO_ROOT/commands-src/cd-broadcast.body.md" \
  "$REPO_ROOT/claude-code/commands/cd-broadcast.md" \
  "$REPO_ROOT/skills/cd-broadcast/SKILL.md"; do
  grep -Fq 'inject-message' "$file" \
    || fail "$file does not route pane injection through inject-message"
  grep -Fq 'mandatory second Enter' "$file" \
    || fail "$file does not require the second bare Enter"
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
