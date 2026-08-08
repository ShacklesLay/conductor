#!/usr/bin/env bash
# Regressions for `conflict_check.py`.
#
# Both defects pinned here were found in production, after the tool had already been used to
# create a card — which is the argument for the file existing. Each one is a direction of the
# same asymmetry: one side writes a path, the other writes a bare filename, and whichever
# direction is unhandled produces a clean report that means nothing.
#
# The fixture is a real git repo, because directory expansion and bare-name resolution both go
# through `git ls-files`. A fixture without an index silently disables them — which is how the
# first attempt at these checks "passed" while the probes it meant to exercise were never built.
#
# Usage: tests/test-conflict-check.sh   (exit 0 = all pass)
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CC="$REPO/claude-code/scripts/conflict_check.py"
PASS=0; FAIL=0

t() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); printf '  ok    %-50s %s\n' "$1" "$3"
      else FAIL=$((FAIL+1)); printf '  FAIL  %-50s got %-8s want %s\n' "$1" "$3" "$2"; fi }

D="$(mktemp -d)"; trap 'rm -rf "$D"' EXIT
cd "$D"
git init -q . && git config user.email t@t && git config user.name t
mkdir -p pipeline/eval store docs
touch pipeline/eval/run_all.sh pipeline/eval/run_fast.sh pipeline/eval/README.md \
      store/scan.py docs/README.md
git add -A && git commit -qm init

mkdir -p .conductor/branches/CD-001 .conductor/branches/CD-002 .conductor/branches/CD-003
jq -n '{project:"t",schema_version:1,master:{},waves:[],snapshots:[],next_index:4,branches:{
  "CD-001":{title:"bare names",status:"active"},
  "CD-002":{title:"directory claim",status:"active"},
  "CD-003":{title:"merged, must be ignored",status:"merged"}}}' > .conductor/registry.json

# Declares occupancy as BARE filenames — the 2026-08-07 shape.
printf 'we hold `run_all.sh` and `run_fast.sh`, do not touch\n' > .conductor/branches/CD-001/brief.md
# Declares occupancy as a DIRECTORY, and names its tool by command, never by filename.
printf 'we own `store/` — always run `store scan` before closing\n' > .conductor/branches/CD-002/brief.md
# A merged branch mentioning everything: must never appear.
printf 'touched run_all.sh and store/ and pipeline/eval/\n' > .conductor/branches/CD-003/brief.md

hits() { python3 "$CC" "$@" 2>&1; }
branch_hit() { hits "$2" | grep -c "^$1 "; }

echo "conflict_check regressions"

# Direction 1 — they wrote bare filenames, we ask about the directory containing them.
t "dir query reaches a bare-name claim" "1" "$(branch_hit CD-001 pipeline/eval/)"
t "  ... at BASENAME level" "1" "$(hits pipeline/eval/ | grep -A1 '^  BASENAME' | grep -c 'run_all.sh` and')"

# Direction 2 — they claimed a directory, we ask about a file inside it. The path form must
# reach them through the ancestor probes.
t "path query reaches a directory claim" "1" "$(branch_hit CD-002 store/scan.py)"

# Direction 2, bare — the defect found during CD-160's card creation. A bare filename has no
# ancestors of its own; it must be resolved against the index first, or the directory claim is
# invisible and the report comes back clean.
t "bare name resolves to its path, still reaches" "1" "$(branch_hit CD-002 scan.py)"

# ... and when nothing tracked resolves it, the tool must SAY the dimension is off rather than
# returning a quiet all-clear.
t "unresolvable bare name warns loudly" "1" \
  "$(hits metrics.jsonl | grep -c 'ancestor-directory matching is INACTIVE')"

# A basename shared across the repo identifies nothing; expanding on it fired on every unrelated
# mention (measured: querying an eval dir "matched" docs/README.md).
t "ambiguous basename does not fire" "0" "$(hits pipeline/eval/ | grep -c 'docs/README.md')"
t "  ... and says how many it skipped" "1" "$(hits pipeline/eval/ | grep -c 'skipped as non-unique')"

# Merged branches have nothing left in the working tree to collide with.
t "merged branch is excluded" "0" "$(branch_hit CD-003 pipeline/eval/)"

# With several queries the output groups by branch, so each line must name the query that hit —
# without it a reader cannot attribute a hit, which is how a real diagnosis went wrong.
t "multi-query hits are attributed" "1" \
  "$(hits store/scan.py pipeline/eval/ | grep -c '<- store/scan.py')"
t "single-query output stays unlabelled" "0" "$(hits store/scan.py | grep -c '<- ')"

# The gate must be able to come back empty.
t "unclaimed path reports nothing" "1" "$(hits nobody/claims/this.py | grep -c 'No evidence found')"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
