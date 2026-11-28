#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="${REPO_ROOT_OVERRIDE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
REGISTRY="$REPO_ROOT/claude-code/scripts/registry.py"
FIXTURE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/conductor merge lifecycle.XXXXXX")"
trap 'rm -rf "$FIXTURE_ROOT"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

make_project() {
  local name="$1"
  shift
  local root="$FIXTURE_ROOT/$name"
  mkdir -p "$root/.conductor/branches" "$root/.conductor/bindings"
  python3 - "$root/.conductor" "$@" <<'PY'
import json
import pathlib
import sys

cd_dir = pathlib.Path(sys.argv[1])
branches = {}
for spec in sys.argv[2:]:
    branch_id, status, bound = (spec.split(":") + ["", ""])[:3]
    branches[branch_id] = {
        "title": branch_id,
        "role": "test",
        "status": status,
        "execution_wave": 1,
        "depends_on": [],
        "unblocks": [],
        "bound_session_id": bound or None,
    }
    branch_dir = cd_dir / "branches" / branch_id
    branch_dir.mkdir(parents=True, exist_ok=True)
    (branch_dir / "brief.md").write_text(f"# Brief: {branch_id}\n")
    (branch_dir / "completion-report.md").write_text(
        f"# Completion Report: {branch_id}\n\n## Suggested Merge Note\nDone.\n"
    )
    if bound:
        (cd_dir / "bindings" / f"{bound}.json").write_text(
            json.dumps(
                {"session_id": bound, "role": "branch", "branch_id": branch_id}
            )
            + "\n"
        )
registry = {
    "schema_version": 1,
    "project": "fixture",
    "master": {"session_id": "master-session", "current_wave": 1},
    "waves": [],
    "branches": branches,
}
(cd_dir / "registry.json").write_text(json.dumps(registry, indent=2) + "\n")
(cd_dir / "master-snapshot.md").write_text("# Master Snapshot\n\nACTIVE-ONLY\n")
PY
  printf '%s' "$root"
}

status_of() {
  local root="$1" branch_id="$2"
  jq -r --arg b "$branch_id" '.branches[$b].status' \
    "$root/.conductor/registry.json"
}

bound_of() {
  local root="$1" branch_id="$2"
  jq -r --arg b "$branch_id" '.branches[$b].bound_session_id // "null"' \
    "$root/.conductor/registry.json"
}

write_record() {
  local root="$1" branch_id="$2" digest
  digest="$(sha256sum "$root/.conductor/branches/$branch_id/completion-report.md" | awk '{print $1}')"
  {
    printf '# Merge Record: %s\n\n' "$branch_id"
    printf -- '- merged_at: 2026-07-28T00:00:00Z\n'
    printf -- '- completion_report: .conductor/branches/%s/completion-report.md\n' "$branch_id"
    printf -- '- completion_report_sha256: %s\n\n' "$digest"
    printf -- '- verifier: APPROVE\n\n'
    printf '## Summary\nDone.\n\n'
    printf '## Proposed Global Decisions\n- none\n\n'
    printf '## Candidate invariant dispositions\n- none\n\n'
    printf '## Snapshot delta\n- none\n'
  } > "$root/.conductor/branches/$branch_id/merge-record.md"
}

run_registry() {
  local root="$1"
  shift
  python3 "$REGISTRY" "$@" "$root/.conductor"
}

approve_branch() {
  local project="$1" branch="$2" sha
  sha="$(sha256sum "$project/.conductor/branches/$branch/completion-report.md" | awk '{print $1}')"
  python3 "$REGISTRY" approve-merge "$project/.conductor" "$branch" "$sha" >/dev/null
}

# Happy path: fresh begin invalidates a stale approval; idempotent begin preserves
# the current approval; finalize archives before committing and cleans identity.
happy="$(make_project happy CD-HAPPY:report_ready:old-session)"
printf '{"session_id":"older-session","role":"branch","branch_id":"CD-HAPPY"}\n' \
  > "$happy/.conductor/bindings/older-session.json"
snapshot_hash="$(sha256sum "$happy/.conductor/master-snapshot.md" | awk '{print $1}')"
touch "$happy/.conductor/branches/CD-HAPPY/report.approved"
python3 "$REGISTRY" begin-merge "$happy/.conductor" CD-HAPPY >/dev/null
[[ "$(status_of "$happy" CD-HAPPY)" == "merge_pending" ]] || fail "begin did not enter merge_pending"
[[ "$(cat "$happy/.conductor/.merge-lock")" == "CD-HAPPY" ]] || fail "wrong lock owner"
[[ ! -e "$happy/.conductor/branches/CD-HAPPY/report.approved" ]] || fail "fresh begin kept stale approval"
approve_branch "$happy" CD-HAPPY
python3 "$REGISTRY" begin-merge "$happy/.conductor" CD-HAPPY >/dev/null
[[ -e "$happy/.conductor/branches/CD-HAPPY/report.approved" ]] || fail "idempotent begin removed live approval"
write_record "$happy" CD-HAPPY
python3 "$REGISTRY" finalize-merge "$happy/.conductor" CD-HAPPY \
  "$happy/.conductor/branches/CD-HAPPY/merge-record.md" >/dev/null
[[ "$(status_of "$happy" CD-HAPPY)" == "merged" ]] || fail "finalize did not mark merged"
[[ "$(bound_of "$happy" CD-HAPPY)" == "null" ]] || fail "finalize kept registry binding"
[[ ! -e "$happy/.conductor/bindings/old-session.json" ]] || fail "finalize kept binding file"
[[ ! -e "$happy/.conductor/bindings/older-session.json" ]] || fail "finalize kept stale resume binding"
[[ ! -e "$happy/.conductor/.merge-lock" ]] || fail "finalize kept merge lock"
cmp "$happy/.conductor/branches/CD-HAPPY/merge-record.md" \
  "$happy/.conductor/snapshots/merges/CD-HAPPY.md"
[[ "$(sha256sum "$happy/.conductor/master-snapshot.md" | awk '{print $1}')" == "$snapshot_hash" ]] \
  || fail "ordinary merge changed active snapshot"

# Exact replay is idempotent; a changed record can never overwrite the archive.
python3 "$REGISTRY" finalize-merge "$happy/.conductor" CD-HAPPY \
  "$happy/.conductor/branches/CD-HAPPY/merge-record.md" >/dev/null
archive_hash="$(sha256sum "$happy/.conductor/snapshots/merges/CD-HAPPY.md" | awk '{print $1}')"
printf '\nchanged\n' >> "$happy/.conductor/branches/CD-HAPPY/merge-record.md"
if python3 "$REGISTRY" finalize-merge "$happy/.conductor" CD-HAPPY \
  "$happy/.conductor/branches/CD-HAPPY/merge-record.md" >/dev/null 2>&1; then
  fail "differing replay overwrote immutable archive"
fi
[[ "$(sha256sum "$happy/.conductor/snapshots/merges/CD-HAPPY.md" | awk '{print $1}')" == "$archive_hash" ]] \
  || fail "immutable archive changed"

# Approval and canonical path are both mandatory. Abort is explicit and owner-safe.
rejected="$(make_project rejected CD-REJECT:report_ready:)"
python3 "$REGISTRY" begin-merge "$rejected/.conductor" CD-REJECT >/dev/null
write_record "$rejected" CD-REJECT
if python3 "$REGISTRY" finalize-merge "$rejected/.conductor" CD-REJECT \
  "$rejected/.conductor/branches/CD-REJECT/merge-record.md" >/dev/null 2>&1; then
  fail "finalize succeeded without approval"
fi
[[ "$(status_of "$rejected" CD-REJECT)" == "merge_pending" ]] || fail "failed finalize changed state"
cp "$rejected/.conductor/branches/CD-REJECT/merge-record.md" "$rejected/other-record.md"
approve_branch "$rejected" CD-REJECT
if python3 "$REGISTRY" finalize-merge "$rejected/.conductor" CD-REJECT \
  "$rejected/other-record.md" >/dev/null 2>&1; then
  fail "non-canonical merge record was accepted"
fi
python3 "$REGISTRY" abort-merge "$rejected/.conductor" CD-REJECT >/dev/null
[[ "$(status_of "$rejected" CD-REJECT)" == "report_ready" ]] || fail "abort did not restore report_ready"
[[ ! -e "$rejected/.conductor/.merge-lock" ]] || fail "abort kept lock"
[[ ! -e "$rejected/.conductor/branches/CD-REJECT/report.approved" ]] || fail "abort kept approval"

# Lock acquisition is exclusive and never clobbers another branch.
contended="$(make_project contended CD-A:report_ready: CD-B:report_ready:)"
python3 "$REGISTRY" begin-merge "$contended/.conductor" CD-A >/dev/null
if python3 "$REGISTRY" begin-merge "$contended/.conductor" CD-B >/dev/null 2>&1; then
  fail "competing merge acquired lock"
fi
[[ "$(cat "$contended/.conductor/.merge-lock")" == "CD-A" ]] || fail "competing begin clobbered lock"
[[ "$(status_of "$contended" CD-B)" == "report_ready" ]] || fail "competing begin changed branch state"

# Archive creation failure leaves state/lock untouched.
archive_fail="$(make_project archive-fail CD-ARCHIVE:report_ready:)"
python3 "$REGISTRY" begin-merge "$archive_fail/.conductor" CD-ARCHIVE >/dev/null
approve_branch "$archive_fail" CD-ARCHIVE
write_record "$archive_fail" CD-ARCHIVE
mkdir -p "$archive_fail/.conductor/snapshots"
printf 'not a directory\n' > "$archive_fail/.conductor/snapshots/merges"
if python3 "$REGISTRY" finalize-merge "$archive_fail/.conductor" CD-ARCHIVE \
  "$archive_fail/.conductor/branches/CD-ARCHIVE/merge-record.md" >/dev/null 2>&1; then
  fail "archive failure unexpectedly finalized"
fi
[[ "$(status_of "$archive_fail" CD-ARCHIVE)" == "merge_pending" ]] || fail "archive failure marked merged"
[[ -e "$archive_fail/.conductor/.merge-lock" ]] || fail "archive failure cleared lock"

# Inject a registry-write failure after archive creation. The archive is durable,
# state remains merge_pending, and a normal retry completes without duplication.
write_fail="$(make_project write-fail CD-WRITE:report_ready:)"
python3 "$REGISTRY" begin-merge "$write_fail/.conductor" CD-WRITE >/dev/null
approve_branch "$write_fail" CD-WRITE
write_record "$write_fail" CD-WRITE
python3 - "$REGISTRY" "$write_fail/.conductor" <<'PY'
import importlib.util
import pathlib
import sys
from unittest import mock

spec = importlib.util.spec_from_file_location("registry_under_test", sys.argv[1])
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
record = pathlib.Path(sys.argv[2]) / "branches/CD-WRITE/merge-record.md"
with mock.patch.object(module, "write_atomic", side_effect=OSError("injected")):
    result = module.finalize_merge(sys.argv[2], "CD-WRITE", str(record))
if result == 0:
    raise SystemExit("injected registry failure unexpectedly succeeded")
PY
[[ "$(status_of "$write_fail" CD-WRITE)" == "merge_pending" ]] || fail "write failure marked merged"
[[ -e "$write_fail/.conductor/.merge-lock" ]] || fail "write failure cleared lock"
[[ -e "$write_fail/.conductor/snapshots/merges/CD-WRITE.md" ]] || fail "archive was not created first"
python3 "$REGISTRY" finalize-merge "$write_fail/.conductor" CD-WRITE \
  "$write_fail/.conductor/branches/CD-WRITE/merge-record.md" >/dev/null
[[ "$(status_of "$write_fail" CD-WRITE)" == "merged" ]] || fail "retry did not complete"

# Editing master-snapshot no longer acts as an implicit lifecycle transition.
no_side_effect="$(make_project no-side-effect CD-SNAPSHOT:report_ready:)"
python3 "$REGISTRY" begin-merge "$no_side_effect/.conductor" CD-SNAPSHOT >/dev/null
touch "$no_side_effect/.conductor/branches/CD-SNAPSHOT/report.approved"
CLAUDE_PROJECT_DIR="$no_side_effect" \
  "$REPO_ROOT/claude-code/scripts/posttooluse-sync.sh" <<JSON
{"session_id":"master-session","cwd":"$no_side_effect","hook_event_name":"PostToolUse","tool_name":"Edit","tool_input":{"file_path":"$no_side_effect/.conductor/master-snapshot.md"}}
JSON
[[ "$(status_of "$no_side_effect" CD-SNAPSHOT)" == "merge_pending" ]] \
  || fail "snapshot edit implicitly marked merged"
[[ -e "$no_side_effect/.conductor/.merge-lock" ]] || fail "snapshot edit cleared lock"

# Fake tmux lets SessionStart tests exercise pane-anchor recovery deterministically.
FAKE_BIN="$FIXTURE_ROOT/fake-bin"
mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/tmux" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  show-options)
    case "$*" in
      *@cd_conductor*) printf '%s\n' "${FAKE_TMUX_OWNER:-}" ;;
      *)               printf '%s\n' "${FAKE_TMUX_ANCHOR:-}" ;;
    esac ;;
  list-panes) printf '%s|999|%s|title\n' "$TMUX_PANE" "${FAKE_TMUX_SESSION:-new-claude}" ;;
  set) printf 'set %s\n' "$*" >> "${FAKE_TMUX_LOG:?}" ;;
esac
SH
chmod +x "$FAKE_BIN/tmux"

resume="$(make_project resume CD-CLAUDE:blocked:old-claude CD-CODEX:blocked:old-codex)"
resume_cd="$resume/.conductor"
rm "$resume_cd/bindings/old-claude.json" "$resume_cd/bindings/old-codex.json"

# Shared resolver boundary: pane recovery requires an existing master and a real
# registry branch. Explicit CD_BRANCH still works without tmux.
resolved="$(PATH="$FAKE_BIN:$PATH" TMUX=1 TMUX_PANE=%9 FAKE_TMUX_ANCHOR=CD-CLAUDE \
  bash "$REPO_ROOT/claude-code/scripts/session-branch-id.sh" "$resume_cd" "" new-claude resume)"
[[ "$resolved" == "CD-CLAUDE" ]] || fail "valid pane anchor did not resolve"
resolved="$(PATH="$FAKE_BIN:$PATH" TMUX=1 TMUX_PANE=%9 FAKE_TMUX_ANCHOR=CD-CLAUDE \
  FAKE_TMUX_OWNER="$(cd "$resume_cd" && pwd -P)" \
  bash "$REPO_ROOT/claude-code/scripts/session-branch-id.sh" "$resume_cd" "" new-claude resume)"
[[ "$resolved" == "CD-CLAUDE" ]] || fail "pane anchor owned by this conductor did not resolve"
if PATH="$FAKE_BIN:$PATH" TMUX=1 TMUX_PANE=%9 FAKE_TMUX_ANCHOR=CD-CLAUDE FAKE_TMUX_OWNER=/elsewhere/.conductor \
  bash "$REPO_ROOT/claude-code/scripts/session-branch-id.sh" "$resume_cd" "" new-claude resume >/dev/null 2>&1; then
  fail "pane anchor owned by another conductor self-healed"
fi
if PATH="$FAKE_BIN:$PATH" TMUX=1 TMUX_PANE=%9 FAKE_TMUX_ANCHOR= \
  bash "$REPO_ROOT/claude-code/scripts/session-branch-id.sh" "$resume_cd" "" new-claude resume >/dev/null 2>&1; then
  fail "anchorless pane self-healed"
fi
if PATH="$FAKE_BIN:$PATH" TMUX=1 TMUX_PANE=%9 FAKE_TMUX_ANCHOR=CD-MAIN \
  bash "$REPO_ROOT/claude-code/scripts/session-branch-id.sh" "$resume_cd" "" new-claude resume >/dev/null 2>&1; then
  fail "CD-MAIN anchor became a branch"
fi
jq '.branches["CD-CLAUDE"].status = "merged"' "$resume_cd/registry.json" > "$resume_cd/registry.tmp"
mv "$resume_cd/registry.tmp" "$resume_cd/registry.json"
if PATH="$FAKE_BIN:$PATH" TMUX=1 TMUX_PANE=%9 FAKE_TMUX_ANCHOR=CD-CLAUDE \
  bash "$REPO_ROOT/claude-code/scripts/session-branch-id.sh" "$resume_cd" "" new-claude resume >/dev/null 2>&1; then
  fail "terminal branch self-healed"
fi
jq '.branches["CD-CLAUDE"].status = "blocked"' "$resume_cd/registry.json" > "$resume_cd/registry.tmp"
mv "$resume_cd/registry.tmp" "$resume_cd/registry.json"
jq '.master.session_id = null' "$resume_cd/registry.json" > "$resume_cd/registry.tmp"
mv "$resume_cd/registry.tmp" "$resume_cd/registry.json"
if PATH="$FAKE_BIN:$PATH" TMUX=1 TMUX_PANE=%9 FAKE_TMUX_ANCHOR=CD-CLAUDE \
  bash "$REPO_ROOT/claude-code/scripts/session-branch-id.sh" "$resume_cd" "" new-claude resume >/dev/null 2>&1; then
  fail "master_candidate recovered as branch"
fi
explicit="$(env -u TMUX -u TMUX_PANE \
  bash "$REPO_ROOT/claude-code/scripts/session-branch-id.sh" "$resume_cd" CD-CLAUDE new-claude)"
[[ "$explicit" == "CD-CLAUDE" ]] || fail "explicit CD_BRANCH stopped working"
jq '.master.session_id = "master-session"' "$resume_cd/registry.json" > "$resume_cd/registry.tmp"
mv "$resume_cd/registry.tmp" "$resume_cd/registry.json"

# Starting a NEW thread under a server's old pane must not adopt that branch.
startup_out="$(PATH="$FAKE_BIN:$PATH" TMUX=1 TMUX_PANE=%9 FAKE_TMUX_ANCHOR=CD-CLAUDE \
  env -u CD_BRANCH "$REPO_ROOT/codex/session-start.sh" <<JSON
{"session_id":"fresh-session","cwd":"$resume","hook_event_name":"SessionStart","source":"startup"}
JSON
)"
[[ -z "$startup_out" ]] || fail "new thread inherited the server's branch context"
[[ ! -e "$resume_cd/bindings/fresh-session.json" ]] || fail "new thread was auto-bound"

# Claude and Codex adapters both rebuild the new binding and inject the branch brief.
claude_out="$(
  PATH="$FAKE_BIN:$PATH" TMUX=1 TMUX_PANE=%9 FAKE_TMUX_ANCHOR=CD-CLAUDE \
    FAKE_TMUX_LOG="$FIXTURE_ROOT/tmux.log" CLAUDE_PROJECT_DIR="$resume" \
    env -u CD_BRANCH "$REPO_ROOT/claude-code/scripts/session-start.sh" <<JSON
{"session_id":"new-claude","cwd":"$resume","hook_event_name":"SessionStart","source":"resume"}
JSON
)"
printf '%s' "$claude_out" | grep -Fq '# Brief: CD-CLAUDE' || fail "Claude resume missed brief"
jq -e '.role == "branch" and .branch_id == "CD-CLAUDE"' \
  "$resume_cd/bindings/new-claude.json" >/dev/null || fail "Claude resume missed binding"
[[ "$(status_of "$resume" CD-CLAUDE)" == "active" ]] || fail "Claude resume did not self-heal status"

codex_out="$(
  PATH="$FAKE_BIN:$PATH" TMUX=1 TMUX_PANE=%10 FAKE_TMUX_ANCHOR=CD-CODEX FAKE_TMUX_SESSION=new-codex \
    env -u CD_BRANCH "$REPO_ROOT/codex/session-start.sh" <<JSON
{"session_id":"new-codex","cwd":"$resume","hook_event_name":"SessionStart","source":"resume"}
JSON
)"
printf '%s' "$codex_out" | grep -Fq '# Brief: CD-CODEX' || fail "Codex resume missed brief"
jq -e '.role == "branch" and .branch_id == "CD-CODEX"' \
  "$resume_cd/bindings/new-codex.json" >/dev/null || fail "Codex resume missed binding"
[[ "$(status_of "$resume" CD-CODEX)" == "active" ]] || fail "Codex resume did not self-heal status"

# A master_candidate must not pollute an arbitrary pane with CD-MAIN.
candidate="$(make_project candidate CD-BRANCH:blocked:)"
jq '.master.session_id = null' "$candidate/.conductor/registry.json" > "$candidate/.conductor/registry.tmp"
mv "$candidate/.conductor/registry.tmp" "$candidate/.conductor/registry.json"
: > "$FIXTURE_ROOT/tmux.log"
PATH="$FAKE_BIN:$PATH" TMUX=1 TMUX_PANE=%11 FAKE_TMUX_ANCHOR=CD-BRANCH \
  FAKE_TMUX_LOG="$FIXTURE_ROOT/tmux.log" CLAUDE_PROJECT_DIR="$candidate" \
  env -u CD_BRANCH "$REPO_ROOT/claude-code/scripts/session-start.sh" <<JSON >/dev/null
{"session_id":"unknown-resume","cwd":"$candidate","hook_event_name":"SessionStart","source":"resume"}
JSON
[[ ! -s "$FIXTURE_ROOT/tmux.log" ]] || fail "master_candidate polluted pane anchor"
grep -Fq 'sync-session-pane "$SID" CD-MAIN "$D"' \
  "$REPO_ROOT/commands-src/cd-init.meta.yaml" || fail "cd-init does not stamp adopted master"

# Archive guards inspect actual patch targets, not prose inside an unrelated patch.
guard_project="$(make_project guard CD-GUARD:report_ready:)"
allowed="$(
  "$REPO_ROOT/codex/pretooluse-mergegate.sh" <<JSON
{"session_id":"master-session","cwd":"$guard_project","hook_event_name":"PreToolUse","tool_name":"apply_patch","tool_input":{"input":"*** Update File: docs/design.md\n+mentions .conductor/snapshots/merges/CD-X.md"}}
JSON
)"
[[ -z "$allowed" ]] || fail "Codex archive guard blocked unrelated source prose"
denied="$(
  "$REPO_ROOT/codex/pretooluse-mergegate.sh" <<JSON
{"session_id":"master-session","cwd":"$guard_project","hook_event_name":"PreToolUse","tool_name":"apply_patch","tool_input":{"input":"*** Add File: .conductor/snapshots/merges/CD-GUARD.md\n+bad"}}
JSON
)"
printf '%s' "$denied" | jq -e \
  '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null \
  || fail "Codex archive target was not denied"

# Post-merge ledger check: finalize warns about a bad status on ANOTHER branch without
# failing the merge it just committed. Regression guard for a validator that only ever ran
# when a human remembered to type it (five branches held an invalid status for eight days).
ledger="$(make_project ledger CD-LEDGER:report_ready: CD-ROT:retired:)"
touch "$ledger/.conductor/branches/CD-LEDGER/report.approved"
python3 "$REGISTRY" begin-merge "$ledger/.conductor" CD-LEDGER >/dev/null
approve_branch "$ledger" CD-LEDGER
write_record "$ledger" CD-LEDGER
ledger_err="$("$(command -v python3)" "$REGISTRY" finalize-merge "$ledger/.conductor" CD-LEDGER \
  "$ledger/.conductor/branches/CD-LEDGER/merge-record.md" 2>&1 >/dev/null)" \
  || fail "post-merge ledger warning must not fail a completed merge"
[[ "$(status_of "$ledger" CD-LEDGER)" == "merged" ]] || fail "ledger-warning case did not merge"
grep -q "CD-ROT: invalid status" <<<"$ledger_err" \
  || fail "finalize did not warn about the invalid sibling status"
# ...and it stays quiet when the ledger is clean.
clean="$(make_project clean CD-CLEAN:report_ready:)"
touch "$clean/.conductor/branches/CD-CLEAN/report.approved"
python3 "$REGISTRY" begin-merge "$clean/.conductor" CD-CLEAN >/dev/null
approve_branch "$clean" CD-CLEAN
write_record "$clean" CD-CLEAN
clean_err="$(python3 "$REGISTRY" finalize-merge "$clean/.conductor" CD-CLEAN \
  "$clean/.conductor/branches/CD-CLEAN/merge-record.md" 2>&1 >/dev/null)"
[[ -z "$clean_err" ]] || fail "clean ledger still produced merge warnings: $clean_err"

printf 'PASS: explicit merge lifecycle, immutable archive, and bounded resume self-heal\n'
