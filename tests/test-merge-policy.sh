#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="${REPO_ROOT_OVERRIDE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SOURCE="$REPO_ROOT/commands-src/cd-merge.body.md"
CLAUDE="$REPO_ROOT/claude-code/commands/cd-merge.md"
CODEX="$REPO_ROOT/skills/cd-merge/SKILL.md"
COMPLETE="$REPO_ROOT/commands-src/cd-complete.body.md"
VERIFY="$REPO_ROOT/claude-code/agents/cd-merge-verify.md"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

for file in "$SOURCE" "$CLAUDE" "$CODEX"; do
  grep -Fq 'accepted`, `rejected`, `deferred`, or `needs_user`' "$file" \
    || fail "$file lacks explicit PGD dispositions"
  grep -Fq 'Generic default: `needs_user`' "$file" \
    || fail "$file lacks generic confirmation default"
  grep -Fq 'Accepted but task-specific/history-only decisions stay in the merge archive' "$file" \
    || fail "$file lacks task-local decision routing"
  grep -Fq 'Only unresolved `deferred`/`needs_user` items' "$file" \
    || fail "$file lacks unresolved snapshot routing"
  grep -Fq 'All six gates pass' "$file" \
    || fail "$file lacks six-evidence invariant admission"
  grep -Fq 'at most **40 active invariant entries**' "$file" \
    || fail "$file lacks entry capacity"
  grep -Fq 'at most **10,000' "$file" \
    || fail "$file lacks character capacity"
  grep -Fq '## Proposed Global Decisions' "$file" \
    || fail "$file lacks no-PGD archive schema"
  grep -Fq -- '- none' "$file" \
    || fail "$file lacks explicit empty decision/candidate case"
done

grep -Fq 'Named future consumers (at least two branches/task classes)' "$COMPLETE" \
  || fail "completion report lacks cross-branch evidence"
grep -Fq 'Why it must be injected at global session start' "$COMPLETE" \
  || fail "completion report lacks global-startup evidence"
grep -Fq 'High-cost recurrence evidence / counterfactual' "$COMPLETE" \
  || fail "completion report lacks recurrence evidence"
grep -Fq 'Novelty check' "$COMPLETE" \
  || fail "completion report lacks novelty evidence"
grep -Fq 'invariant evidence complete: yes/no/N/A' "$VERIFY" \
  || fail "verifier does not check invariant evidence"

if grep -Fq "append the report's **Suggested Merge Note**" "$SOURCE"; then
  fail "source still appends every merge note to active snapshot"
fi
if grep -Fq 'Editing the snapshot auto-flips' "$SOURCE"; then
  fail "source still couples state to snapshot edits"
fi
if grep -Fq 'master-snapshot.md)' \
  "$REPO_ROOT/claude-code/scripts/posttooluse-sync.sh"; then
  fail "PostToolUse still has a snapshot lifecycle case"
fi

"$REPO_ROOT/sync-commands.sh" --check >/dev/null
printf 'PASS: merge policy covers empty/unresolved/task-local PGDs and strict invariant routing\n'
