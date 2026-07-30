#!/usr/bin/env bash
# Regression gate for the cd-merge mechanical preflight and the verification discipline
# distilled into the verifier agent. Two halves:
#   1. the script's own counterexample suite must be green (it proves each check can go red)
#   2. the wiring and the agent definition must still carry the load-bearing instructions
set -euo pipefail

REPO_ROOT="${REPO_ROOT_OVERRIDE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
PREFLIGHT="$REPO_ROOT/claude-code/scripts/merge_preflight.py"
SOURCE="$REPO_ROOT/commands-src/cd-merge.body.md"
META="$REPO_ROOT/commands-src/cd-merge.meta.yaml"
CLAUDE="$REPO_ROOT/claude-code/commands/cd-merge.md"
CODEX="$REPO_ROOT/skills/cd-merge/SKILL.md"
VERIFY="$REPO_ROOT/claude-code/agents/cd-merge-verify.md"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

# --- 1. the preflight proves itself ------------------------------------------------------
test -f "$PREFLIGHT" || fail "missing $PREFLIGHT"
python3 "$PREFLIGHT" --selftest >/tmp/preflight-selftest.$$ 2>&1 \
  || { cat /tmp/preflight-selftest.$$ >&2; rm -f /tmp/preflight-selftest.$$; \
       fail "merge_preflight.py --selftest is red"; }
grep -Eq 'selftest: ([0-9]+)/\1 cases behaved as specified' /tmp/preflight-selftest.$$ \
  || { cat /tmp/preflight-selftest.$$ >&2; rm -f /tmp/preflight-selftest.$$; \
       fail "selftest summary line missing or not all-pass"; }
rm -f /tmp/preflight-selftest.$$

# Usage errors must be distinguishable from a real failure (exit 2, not 1): the merge
# wiring treats 1 as "reject the card" and anything else as "the gate did not run".
set +e
python3 "$PREFLIGHT" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "missing arguments should exit 2 (got $rc)"

# --- 2. the wiring keeps the no-lock ordering --------------------------------------------
for file in "$META" "$CLAUDE" "$CODEX"; do
  grep -Fq 'merge_preflight.py' "$file" \
    || fail "$file no longer runs the preflight"
  grep -Fq 'PREFLIGHT FAILED' "$file" \
    || fail "$file lacks the explicit preflight-failure branch"
  grep -Fq 'PREFLIGHT COULD NOT RUN' "$file" \
    || fail "$file treats a non-runnable preflight as a pass"
done
# Ordering is checked on the SOURCE preambles, per preamble value — a whole-file offset
# comparison is not a proof of order: prose and comments mention `begin-merge` too, and the
# claude preamble is a single line containing both calls. §5 below proves the ordering the
# only way that actually counts, by executing the generated artifacts.
python3 - "$META" <<'PY' || fail "preflight not ordered before begin-merge in a preamble"
import sys, yaml
meta = yaml.safe_load(open(sys.argv[1]))
for key in ("claude_preamble", "codex_preamble"):
    text = meta.get(key) or ""
    if "begin-merge" not in text:
        continue
    pre, begin = text.find("merge_preflight.py"), text.find("begin-merge")
    if not 0 <= pre < begin:
        print(f"{key}: preflight at {pre}, begin-merge at {begin}", file=sys.stderr)
        sys.exit(1)
PY
for file in "$SOURCE" "$CLAUDE" "$CODEX"; do
  grep -Fq 'do NOT run' "$file" \
    || fail "$file lacks the 'preflight failure takes no lock, do not abort' rule"
  grep -Fq 'Never spawn the verifier on a card that' "$file" \
    || fail "$file lacks the 'no verify pass on a preflight failure' rule"
  grep -Fq -- '--artifact <product path>' "$file" \
    || fail "$file lacks the gitignored-product digest hook"
done

# --- 3. the verifier keeps the distilled discipline --------------------------------------
grep -Fq 'invariant evidence complete: yes/no/N/A' "$VERIFY" \
  || fail "verifier does not check invariant evidence"
while IFS='|' read -r needle label; do
  grep -Fq "$needle" "$VERIFY" || fail "verifier lost: $label"
done <<'EOF'
Must not read: the branch's working history|read boundary (working history)
Must read: the artifacts themselves|read boundary (source/tests/data)
Never mutate the repository|no-mutation rule
meta-counterexample|meta-counterexample technique
git archive|independent rebuild technique
Gitignored products must be hashed|gitignored-digest technique
Full pass, not sampling|full-pass technique
until you prove the path executes|zero-difference technique
The brief can be wrong|brief-may-be-wrong rule
Restore, then re-verify|restore-and-recheck rule
Incremental is not "a quicker deep"|incremental tier premise
TIER: deep | standard | incremental|tier in the return contract
independently recomputed:|recomputation in the return contract
workspace restored & artifacts re-hashed|restore in the return contract
EOF
grep -Fq 'same commit, clean worktree, no staged residue' "$VERIFY" \
  || fail "verifier lost the incremental-tier identity premise"
# The deep tier is the reason this gate exists; a silent downgrade would keep every
# instruction above while quietly weakening the pass that executes them.
grep -Eq '^model: opus$' "$VERIFY" \
  || fail "verifier is no longer on the deep-verification model tier (cktan, 2026-07-30)"

# --- 4. no project-specific facts leaked into the generic layer --------------------------
if grep -rInE 'realtime_qa|data_pipeline|eval_dashboard' \
    "$PREFLIGHT" "$VERIFY" "$SOURCE" "$META" >/dev/null; then
  grep -rInE 'realtime_qa|data_pipeline|eval_dashboard' \
    "$PREFLIGHT" "$VERIFY" "$SOURCE" "$META" >&2
  fail "project-specific paths hardcoded in the generic conductor layer"
fi

# --- 5. end-to-end: the GENERATED Step 0 of each engine really withholds the lock ---------
# Greps prove the words are there; this proves the wiring behaves. Both engines' Step 0 is
# extracted verbatim from the generated artifact and executed against a throwaway project.
FIXTURE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/conductor-preflight-e2e.XXXXXX")"
trap 'rm -rf "$FIXTURE_ROOT"' EXIT

python3 - "$CODEX" >"$FIXTURE_ROOT/step0.codex.sh" <<'PY'
import re, sys
body = re.search(r"```bash\n(.*?)```", open(sys.argv[1]).read(), re.DOTALL)
print(body.group(1).replace("$ARGUMENTS", "CD-999"))
PY
python3 - "$CLAUDE" >"$FIXTURE_ROOT/step0.claude.sh" <<'PY'
import sys
lines = [l.rstrip("\n") for l in open(sys.argv[1])
         if l.startswith("!`") and l.rstrip("\n").endswith("`")]
assert len(lines) == 1, f"expected exactly one inline-bash preamble, got {len(lines)}"
print(lines[0][2:-1].replace("$ARGUMENTS", "CD-999"))
PY
# codex resolves the shared scripts through the symlink scripts/install.sh creates
mkdir -p "$FIXTURE_ROOT/codex-home/skills/cd-merge"
ln -sfn "$REPO_ROOT/claude-code/scripts" "$FIXTURE_ROOT/codex-home/skills/cd-merge/scripts"

make_e2e_project() { # $1=name $2=complete|incomplete report
  local root="$FIXTURE_ROOT/$1" project
  project="$root/proj"
  mkdir -p "$project/.conductor/branches/CD-999" "$project/.conductor/bindings"
  python3 - "$project/.conductor" <<'PY'
import json, pathlib, sys
cd = pathlib.Path(sys.argv[1])
(cd / "registry.json").write_text(json.dumps({
    "schema_version": 1, "project": "fixture",
    "master": {"session_id": "master", "current_wave": 1}, "waves": [],
    "branches": {"CD-999": {"title": "fixture", "role": "test", "status": "report_ready",
                            "execution_wave": 1, "depends_on": [], "unblocks": [],
                            "bound_session_id": None}}}, indent=2) + "\n")
(cd / "master-snapshot.md").write_text("# Master Snapshot\n")
PY
  printf '# Brief: CD-999\n' > "$project/.conductor/branches/CD-999/brief.md"
  local report="$project/.conductor/branches/CD-999/completion-report.md"
  if [ "$2" = complete ]; then
    printf '# Completion Report: CD-999\n\n## Result\nok\n\n## Artifacts / Files\n- none\n\n## Decisions Made Locally\n- none\n\n## Proposed Global Decisions\n- none\n\n## Validation / Checks\n- ran it\n\n## STATE reconcile\n- untouched\n\n## Risks\n- none\n\n## \xe5\x80\x99\xe9\x80\x89\xe4\xb8\x8d\xe5\x8f\x98\xe9\x87\x8f\n- none\n\n## Suggested Merge Note\nFixture.\n' > "$report"
  else
    printf '# Completion Report: CD-999\n\n## Result\nok\n\n## Suggested Merge Note\nFixture.\n' > "$report"
  fi
  printf '%s' "$project"
}

status_of() {
  python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['branches']['CD-999']['status'])" \
    "$1/.conductor/registry.json"
}

for engine in codex claude; do
  for kind in incomplete complete; do
    project="$(make_e2e_project "$engine-$kind" "$kind")"
    if [ "$engine" = codex ]; then
      out="$(cd "$project" && CODEX_HOME="$FIXTURE_ROOT/codex-home" \
             bash "$FIXTURE_ROOT/step0.codex.sh" 2>&1)"
    else
      out="$(cd "$project" && CLAUDE_PLUGIN_ROOT="$REPO_ROOT/claude-code" \
             bash "$FIXTURE_ROOT/step0.claude.sh" 2>&1)"
    fi
    lock="$project/.conductor/.merge-lock"
    if [ "$kind" = incomplete ]; then
      printf '%s' "$out" | grep -Fq 'PREFLIGHT FAILED' \
        || { printf '%s\n' "$out" >&2; fail "$engine: incomplete report did not fail preflight"; }
      [ ! -e "$lock" ] \
        || fail "$engine: PREFLIGHT FAILED still took the merge lock"
      [ "$(status_of "$project")" = report_ready ] \
        || fail "$engine: PREFLIGHT FAILED still advanced lifecycle state"
      [ ! -e "$project/.conductor/branches/CD-999/report.approved" ] \
        || fail "$engine: PREFLIGHT FAILED produced an approval sentinel"
      printf '%s' "$out" | grep -Fq 'completion-report.md (CD-999)' \
        && fail "$engine: PREFLIGHT FAILED still handed the report to the merge session"
    else
      printf '%s' "$out" | grep -Fq 'completion-report.md (CD-999)' \
        || { printf '%s\n' "$out" >&2; fail "$engine: complete report did not reach begin-merge"; }
      [ "$(cat "$lock" 2>/dev/null)" = CD-999 ] \
        || fail "$engine: lock not held by CD-999 after a passing preflight"
      [ "$(status_of "$project")" = merge_pending ] \
        || fail "$engine: lifecycle did not enter merge_pending after a passing preflight"
    fi
  done
done

# An unresolvable plugin root must be loud and must not take the lock either.
project="$(make_e2e_project claude-unresolved complete)"
out="$(cd "$project" && CLAUDE_PLUGIN_ROOT="" bash "$FIXTURE_ROOT/step0.claude.sh" 2>&1)"
printf '%s' "$out" | grep -Fq 'PLUGIN ROOT UNRESOLVED' \
  || { printf '%s\n' "$out" >&2; fail "unresolvable plugin root fails silently"; }
[ ! -e "$project/.conductor/.merge-lock" ] \
  || fail "unresolvable plugin root still took the merge lock"

"$REPO_ROOT/sync-commands.sh" --check >/dev/null
printf 'PASS: preflight self-proves, both engines withhold the lock on failure, and the verifier keeps the distilled discipline\n'
