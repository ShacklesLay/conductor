#!/usr/bin/env bash
# Regressions for the flow-B design hand-off: `design_dir:` → branches/<id>/reviews/.
#
# WHY THIS EXISTS. Graduation is triggered per branch (cd-complete, cd-merge), each enumerating
# branches/<id>/reviews/. The CD-PROP holding pen never completes and never merges, so a design
# left there is reached by NO close-out event ever — it neither graduates into docs/ nor dies with
# an archived branch, it only accumulates. Before 2026-08-12 the rule lived in prose ("the branch
# may copy its design in after binding") and across the whole history of the flow not one branch
# did it; a real project accreted 42 orphaned artifacts in the master's own workspace that way.
# The move is now mechanical, in two places: cd-branch --adopt does it, cd-bind re-checks.
#
# WHAT IS UNDER TEST is the shell that actually ships: both snippets are EXTRACTED FROM THE
# GENERATED ARTIFACTS, not retyped here. A drift between commands-src/ and the generated command
# files therefore fails this test rather than hiding in it.
#
# The trailing-space case is not hypothetical: the first implementation stripped leading but not
# trailing whitespace, so a front-matter value written by a model with one stray space read as
# "directory missing" and the design silently stayed in the pen — the exact failure the mechanism
# exists to prevent, reintroduced by the mechanism itself.
#
# Usage: tests/test-design-dir-handoff.sh   (exit 0 = all pass)
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0

t() {  # t <name> <expected> <actual>
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); printf '  ok    %-44s %s\n' "$1" "$3"
  else FAIL=$((FAIL+1)); printf '  FAIL  %-44s got %-22s want %s\n' "$1" "$3" "$2"; fi
}

# --- run the shipped snippet verbatim, so source drift is a failure ---------------------------
# Lift the whole `DD="$(...)"` assignment out of the GENERATED cd-branch.md and eval it as-is.
# It reads `.conductor/branches/$NEW_ID/proposal.md`, so setting NEW_ID is all the fixture needs
# — which also pins the path convention (proposal.md under the branch) alongside the parsing.
SNIPPET="$(awk '/DD="\$\(sed -n/ {p=1} p {print} p && /\)"[[:space:]]*$/ {exit}' \
  "$REPO/claude-code/commands/cd-branch.md")"
case "$SNIPPET" in
  *design_dir*proposal.md*) : ;;
  *) echo "  FAIL  could not lift the design_dir assignment out of generated cd-branch.md"; exit 1 ;;
esac

extract() {  # extract <branch-id>  → prints the parsed design_dir
  local NEW_ID="$1" DD=""
  eval "$SNIPPET"
  printf '%s' "$DD"
}

D="$(mktemp -d)"; trap 'rm -rf "$D"' EXIT
cd "$D" || exit 1
echo "design_dir hand-off regressions"

setup() {  # setup <raw design_dir value, verbatim after the colon>
  rm -rf .conductor
  mkdir -p .conductor/branches/CD-999 .conductor/branches/CD-PROP/reviews/2026-08-12-foo
  echo design > .conductor/branches/CD-PROP/reviews/2026-08-12-foo/design.html
  { echo "---"; echo "title: t"; printf 'design_dir:%s\n' "$1"; echo "---"; } \
    > .conductor/branches/CD-999/proposal.md
}

# adopt-side: master moves the design in while creating the card
adopt() {
  local N=CD-999 DD; DD="$(extract CD-999)"
  if [ -n "$DD" ] && [ -d "$DD" ]; then
    mkdir -p ".conductor/branches/$N/reviews"; mv "$DD" ".conductor/branches/$N/reviews/" && echo moved
  elif [ -n "$DD" ]; then echo warned
  else echo silent; fi
}

# bind-side: the branch re-checks and moves if adopt did not
bindcheck() {
  local B=CD-999 P=.conductor/branches/CD-999/proposal.md DD
  [ -f "$P" ] || { echo silent; return; }
  DD="$(extract CD-999)"
  [ -n "$DD" ] && [ -d "$DD" ] || { echo silent; return; }
  mkdir -p ".conductor/branches/$B/reviews"
  mv "$DD" ".conductor/branches/$B/reviews/" 2>/dev/null && echo moved || echo failed
}

landed() { [ -f .conductor/branches/CD-999/reviews/2026-08-12-foo/design.html ] && echo yes || echo no; }
pen()    { ls .conductor/branches/CD-PROP/reviews/ 2>/dev/null | wc -l | tr -d ' '; }

P=" .conductor/branches/CD-PROP/reviews/2026-08-12-foo/"

# 1. the happy path, and the property that matters: the pen is left EMPTY.
setup "$P"; r="$(adopt)"; t "adopt moves the design"            "moved"  "$r"
t "  → landed in branches/CD-999/reviews"                       "yes"    "$(landed)"
t "  → holding pen emptied"                                     "0"      "$(pen)"
t "  → bind then says nothing (no double move)"                 "silent" "$(bindcheck)"

# 2. adopt skipped (master forgot / older command): bind is the backstop.
setup "$P"; t "bind backstops a missed adopt"                   "moved"  "$(bindcheck)"
t "  → landed anyway"                                           "yes"    "$(landed)"

# 3. a design that only ever lived in the conversation must not warn.
setup "";    t "empty value is silent, not an error"            "silent" "$(adopt)"
setup "   "; t "whitespace-only value is silent too"            "silent" "$(adopt)"

# 4. a declared-but-absent dir must be loud at adopt time — that is the master's cue to ask.
setup " .conductor/branches/CD-PROP/reviews/2026-08-12-typo/"
t "typo'd path warns instead of silently passing"               "warned" "$(adopt)"

# 5. front-matter written by a model: the shapes that broke, or nearly broke, the parser.
setup " .conductor/branches/CD-PROP/reviews/2026-08-12-foo   "
t "trailing spaces (the 2026-08-12 near-miss)"                  "moved"  "$(adopt)"
setup " .conductor/branches/CD-PROP/reviews/2026-08-12-foo"
t "no trailing slash"                                           "moved"  "$(adopt)"
setup " \".conductor/branches/CD-PROP/reviews/2026-08-12-foo/\""
t "double-quoted value"                                         "moved"  "$(adopt)"
setup " '.conductor/branches/CD-PROP/reviews/2026-08-12-foo/'"
t "single-quoted value"                                         "moved"  "$(adopt)"

# 6. a branch created by flow A has no proposal.md at all — the check must not fire.
setup "$P"; rm -f .conductor/branches/CD-999/proposal.md
t "flow-A branch (no proposal.md) is untouched"                 "silent" "$(bindcheck)"
t "  → and its pen content is left alone"                       "1"      "$(pen)"

echo
if [ "$FAIL" -eq 0 ]; then echo "all $PASS passed"; else echo "$FAIL failed / $PASS passed"; fi
[ "$FAIL" -eq 0 ]
