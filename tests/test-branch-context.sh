#!/usr/bin/env bash
# Regression: every branch restore path must carry brief + saved wip + ledger, while making
# the common long-running-branch case explicit: ledger can advance after the wip checkpoint.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONTEXT="$REPO/claude-code/scripts/branch-context.sh"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

must_contain() {
  case "$1" in
    *"$2"*) ;;
    *) fail "restored context is missing: $2" ;;
  esac
}

FIXTURE="$(mktemp -d "${TMPDIR:-/tmp}/conductor-branch-context.XXXXXX")"
trap 'rm -rf "$FIXTURE"' EXIT
BDIR="$FIXTURE/.conductor/branches/CD-999"
mkdir -p "$BDIR"
printf '%s\n' '{"branches":{"CD-999":{"stale":false}}}' > "$FIXTURE/.conductor/registry.json"
printf '%s\n' 'brief-contract-marker' > "$BDIR/brief.md"
printf '%s\n' 'wip-checkpoint-marker' > "$BDIR/wip.md"
printf '%s\n' 'ledger-later-evidence-marker' > "$BDIR/ledger.md"

# Make the mismatch deterministic without sleeping: the ledger represents work recorded after
# the last wip checkpoint.
touch -t 202601010101 "$BDIR/wip.md"
touch -t 202601020101 "$BDIR/ledger.md"

out="$(bash "$CONTEXT" CD-999 "$FIXTURE/.conductor")"
must_contain "$out" 'brief-contract-marker'
must_contain "$out" 'wip-checkpoint-marker'
must_contain "$out" 'ledger-later-evidence-marker'
must_contain "$out" 'ledger.md is newer than wip.md'
must_contain "$out" 'wip.md is only the last control-state checkpoint and is NOT guaranteed to be current'

# Put the potentially stale checkpoint before the append-only ledger so later evidence is not
# visually buried by an old "next step" at the end of the restored prompt.
wip_line="$(printf '%s\n' "$out" | grep -nF 'wip-checkpoint-marker' | cut -d: -f1)"
ledger_line="$(printf '%s\n' "$out" | grep -nF 'ledger-later-evidence-marker' | cut -d: -f1)"
[ "$wip_line" -lt "$ledger_line" ] || fail 'ledger must follow the possibly stale wip checkpoint'

# A missing wip is the strongest form of the same mismatch: keep and surface the ledger rather
# than silently degrading to brief-only context.
rm -f "$BDIR/wip.md"
out="$(bash "$CONTEXT" CD-999 "$FIXTURE/.conductor")"
must_contain "$out" 'ledger-later-evidence-marker'
must_contain "$out" 'ledger.md is newer than wip.md (or wip.md is missing)'

# Backward compatibility: an old branch with neither durable record still restores its brief.
rm -f "$BDIR/ledger.md"
out="$(bash "$CONTEXT" CD-999 "$FIXTURE/.conductor")"
must_contain "$out" 'brief-contract-marker'
case "$out" in
  *'YOUR SAVED WIP CHECKPOINT'*|*'YOUR EVIDENCE LEDGER'*)
    fail 'missing optional records produced phantom sections'
    ;;
esac

# cd-bind must use the same context source as automatic SessionStart; otherwise the two restore
# paths can drift again.
grep -Fq 'scripts/branch-context.sh' "$REPO/claude-code/commands/cd-bind.md" \
  || fail 'Claude cd-bind bypasses branch-context.sh'
grep -Fq 'scripts/branch-context.sh' "$REPO/skills/cd-bind/SKILL.md" \
  || fail 'Codex cd-bind bypasses branch-context.sh'
install_links="$(awk '/^needs_scripts_link=\(/ {capture=1} capture {print} capture && /\)/ {exit}' \
  "$REPO/scripts/install.sh")"
printf '%s\n' "$install_links" | grep -Eq '(^|[[:space:]()])cd-bind([[:space:]()]|$)' \
  || fail 'Codex installer does not link cd-bind to the shared branch-context.sh'

printf 'PASS: branch restore carries brief+wip+ledger and flags post-wip ledger progress\n'
