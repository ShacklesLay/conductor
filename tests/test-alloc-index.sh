#!/usr/bin/env bash
# Regressions for `registry.py alloc-index`.
#
# The case that matters most is the first one: on 2026-08-07 a manual cd-bind fallback
# auto-vivified a non-numeric key (CD-E01) into .branches, and the jq expression that
# allocated ids — [.branches|keys[]|sub("CD-";"")|tonumber]|max — crashed the whole read with
# "Invalid numeric literal". Every /cd-branch failed until the key was removed by hand. That
# expression is gone, but the shape of the failure is worth pinning: an allocator must not be
# taken down by a key it does not understand.
#
# Usage: tests/test-alloc-index.sh   (exit 0 = all pass)
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REG="$REPO/claude-code/scripts/registry.py"
PASS=0; FAIL=0

t() {  # t <name> <expected> <actual>
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); printf '  ok    %-46s %s\n' "$1" "$3"
  else FAIL=$((FAIL+1)); printf '  FAIL  %-46s got %-10s want %s\n' "$1" "$3" "$2"; fi
}

mkreg() {  # mkreg <branches-json> [next_index-json]
  mkdir -p "$D/.conductor"
  if [ $# -ge 2 ]; then
    jq -n --argjson b "$1" --argjson n "$2" \
      '{project:"t",schema_version:1,master:{},waves:[],snapshots:[],branches:$b,next_index:$n}'
  else
    jq -n --argjson b "$1" \
      '{project:"t",schema_version:1,master:{},waves:[],snapshots:[],branches:$b}'
  fi > "$D/.conductor/registry.json"
}

D="$(mktemp -d)"; trap 'rm -rf "$D"' EXIT
echo "alloc-index regressions"

# The 2026-08-07 incident, reproduced: a non-numeric key present AND no counter to fall back on.
mkreg '{"CD-001":{},"CD-158":{},"CD-E01":{}}'
t "non-numeric key + no next_index" "CD-159" "$(python3 "$REG" alloc-index "$D/.conductor" 2>&1)"

# The old expression, kept as a live demonstration that the input really is hostile — if this
# ever starts succeeding, the fixture stopped reproducing the incident and the test above is
# no longer proving what it claims.
jq -r '([.branches|keys[]|sub("CD-";"")|tonumber]|max // 0)+1' "$D/.conductor/registry.json" >/dev/null 2>&1
t "fixture really is hostile (old jq still dies)" "fails" "$([ $? -ne 0 ] && echo fails || echo survives)"

# A counter that has fallen behind the branches on record. The low ids it would hand out are
# unused, so this is not a collision — but ids read as chronological handles, and allocating
# CD-005 after CD-158 exists puts the new card in the distant past of every sorted view.
mkreg '{"CD-001":{},"CD-158":{}}' 5
t "counter behind reality is clamped" "CD-159" "$(python3 "$REG" alloc-index "$D/.conductor" 2>&1)"
t "  ... and the counter is repaired" "160" "$(jq -r .next_index "$D/.conductor/registry.json")"

for junk in '"abc"' 'null' '-3' 'true' '3.7' '[]'; do
  mkreg '{"CD-042":{}}' "$junk"
  t "corrupt next_index: $junk" "CD-043" "$(python3 "$REG" alloc-index "$D/.conductor" 2>&1)"
done

mkreg '{"CD-100":{},"CD-101":{},"CD-102":{}}' 101
t "counter points at a taken id" "CD-103" "$(python3 "$REG" alloc-index "$D/.conductor" 2>&1)"

mkreg '{}'
t "empty registry" "CD-001" "$(python3 "$REG" alloc-index "$D/.conductor" 2>&1)"

# A withdrawn card: entry deleted and the counter rolled back. The id must be re-issued rather
# than skipped, or every withdrawal leaves a permanent hole in the numbering.
mkreg '{"CD-001":{},"CD-159":{}}' 160
t "withdrawn id is re-issued, no gap" "CD-160" "$(python3 "$REG" alloc-index "$D/.conductor" 2>&1)"

# Concurrency: the lock is the whole reason this is a subcommand rather than a line of jq.
mkreg '{"CD-100":{}}' 101
for _ in $(seq 8); do python3 "$REG" alloc-index "$D/.conductor" & done > "$D/out" 2>&1
wait
t "8 concurrent allocations are distinct" "8" "$(sort -u "$D/out" | grep -c '^CD-')"
t "  ... counter advanced by exactly 8" "109" "$(jq -r .next_index "$D/.conductor/registry.json")"
t "  ... no lock left behind" "0" "$(ls -a "$D/.conductor" | grep -c 'next-index.lock')"

# Codex invokes the allocator through the skill-local `scripts` path. The installer
# must wire that path to the shared implementation, just as it does for the other
# command skills that shell out to conductor helpers.
CODEX_HOME_FIXTURE="$D/codex-home"
CODEX_HOME="$CODEX_HOME_FIXTURE" bash "$REPO/scripts/install.sh" >/dev/null
t "installer wires cd-branch shared scripts" "symlink" \
  "$([ -L "$CODEX_HOME_FIXTURE/skills/cd-branch/scripts" ] && echo symlink || echo missing)"
mkreg '{}'
t "installed cd-branch allocator is executable" "CD-001" \
  "$(python3 "$CODEX_HOME_FIXTURE/skills/cd-branch/scripts/registry.py" \
      alloc-index "$D/.conductor" 2>&1)"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
