#!/usr/bin/env bash
# Regression gate for the command generator's token substitution.
#
# The bug this exists for: sync-commands.sh substituted `@@TOKEN@@` in the command BODY
# but not in the per-engine PREAMBLE, so cd-merge's Step 0 shipped a literal
# `@@PLUGIN_ROOT@@` in both engine artifacts and its `begin-merge` line could never open
# the file. The failure was silent — nothing downstream inspects a generated artifact.
#
# Two invariants, each with a counterexample fixture:
#   1. a mapped token is substituted everywhere, preamble included
#   2. a token that cannot be resolved FAILS THE BUILD instead of shipping verbatim
set -euo pipefail

REPO_ROOT="${REPO_ROOT_OVERRIDE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
GENERATOR="$REPO_ROOT/sync-commands.sh"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

FIXTURE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/conductor-sync-commands.XXXXXX")"
trap 'rm -rf "$FIXTURE_ROOT"' EXIT

# $1=case name, $2=meta yaml, $3=body md -> echoes the fixture repo root
make_fixture() {
  local root="$FIXTURE_ROOT/$1"
  mkdir -p "$root/commands-src" "$root/claude-code/commands" "$root/skills"
  cp "$GENERATOR" "$root/sync-commands.sh"
  printf '%s' "$2" > "$root/commands-src/fixture.meta.yaml"
  printf '%s' "$3" > "$root/commands-src/fixture.body.md"
  printf '%s' "$root"
}

# --- 1. a mapped token is substituted in the preamble as well as the body ----------------
mapped_meta='name: fixture
description: "fixture command"
substitutions:
  "@@ROOT@@":
    claude: "/claude/plugin/root"
    codex: "/codex/skill/root"
claude_preamble: |
  !`ls "@@ROOT@@/scripts"`
codex_preamble: |
  ```bash
  ls "@@ROOT@@/scripts"
  ```
'
root="$(make_fixture mapped "$mapped_meta" 'Body also uses @@ROOT@@/scripts.
')"
bash "$root/sync-commands.sh" >/dev/null || fail "generator failed on a fully mapped fixture"
claude_out="$root/claude-code/commands/fixture.md"
codex_out="$root/skills/fixture/SKILL.md"
grep -Fq '/claude/plugin/root/scripts' "$claude_out" \
  || fail "claude preamble token not substituted"
grep -Fq '/codex/skill/root/scripts' "$codex_out" \
  || fail "codex preamble token not substituted"
grep -Fq '@@ROOT@@' "$claude_out" && fail "claude artifact still carries the raw token"
grep -Fq '@@ROOT@@' "$codex_out" && fail "codex artifact still carries the raw token"
# both occurrences (preamble + body) must be replaced, not just the first
[ "$(grep -Fc '/claude/plugin/root' "$claude_out")" -eq 2 ] \
  || fail "claude artifact substituted only some occurrences"

# --- 2a. a token mapped for one engine only fails the build ------------------------------
partial_meta='name: fixture
description: "fixture command"
substitutions:
  "@@ROOT@@":
    codex: "/codex/skill/root"
claude_preamble: |
  !`ls "@@ROOT@@/scripts"`
'
root="$(make_fixture partial "$partial_meta" 'No token in the body.
')"
if bash "$root/sync-commands.sh" >/dev/null 2>&1; then
  fail "a preamble token with no claude mapping was allowed to ship"
fi
[ ! -e "$root/claude-code/commands/fixture.md" ] \
  || fail "generator wrote an artifact before failing on an unmapped token"

# --- 2b. a token that is not declared at all fails the build -----------------------------
undeclared_meta='name: fixture
description: "fixture command"
claude_preamble: |
  !`ls "@@NEVER_DECLARED@@/scripts"`
'
root="$(make_fixture undeclared "$undeclared_meta" 'Body is clean.
')"
out="$(bash "$root/sync-commands.sh" 2>&1)" && fail "an undeclared token shipped verbatim"
printf '%s' "$out" | grep -Fq '@@NEVER_DECLARED@@' \
  || fail "the failure message does not name the offending token: $out"

# --- 3. the real repo: no committed artifact carries a residual token --------------------
if grep -rIlE '@@[A-Za-z0-9_]+@@' "$REPO_ROOT/claude-code/commands" "$REPO_ROOT/skills" "$REPO_ROOT/antigravity/skills" \
   >/dev/null 2>&1; then
  grep -rInE '@@[A-Za-z0-9_]+@@' "$REPO_ROOT/claude-code/commands" "$REPO_ROOT/skills" "$REPO_ROOT/antigravity/skills" >&2
  fail "committed engine artifacts contain unsubstituted tokens"
fi

# --- 4. the original bug, stated as a fact about the shipped artifacts ------------------
grep -Fq '${CLAUDE_PLUGIN_ROOT}' "$REPO_ROOT/claude-code/commands/cd-merge.md" \
  || fail "cd-merge claude Step 0 lost its resolved plugin root"
grep -Fq 'skills/cd-merge' "$REPO_ROOT/skills/cd-merge/SKILL.md" \
  || fail "cd-merge codex Step 0 lost its resolved skill root"
grep -Fq 'skills/cd-merge' "$REPO_ROOT/antigravity/skills/cd-merge/SKILL.md" \
  || fail "cd-merge agy Step 0 lost its resolved skill root"

"$GENERATOR" --check >/dev/null
printf 'PASS: tokens are substituted in preambles and an unresolvable token fails the build\n'
