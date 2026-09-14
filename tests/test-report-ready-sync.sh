#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="${REPO_ROOT_OVERRIDE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
FIXTURE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/conductor report ready.XXXXXX")"
trap 'rm -rf "$FIXTURE_ROOT"' EXIT

PROJECT_ROOT="$FIXTURE_ROOT/project with spaces"
CD_DIR="$PROJECT_ROOT/.conductor"
mkdir -p "$CD_DIR/branches" "$CD_DIR/bindings"

python3 - "$CD_DIR" <<'PY'
import json
import pathlib
import sys

cd_dir = pathlib.Path(sys.argv[1])
statuses = {
    "CD-ACTIVE": "active",
    "CD-SUGGESTED": "completion_suggested",
    "CD-NO-REPORT": "active",
    "CD-SIBLING": "active",
    "CD-READY": "report_ready",
    "CD-BLOCKED": "blocked",
    "CD-MERGE-PENDING": "merge_pending",
    "CD-MERGED": "merged",
    "CD-REJECTED": "rejected",
    "CD-ARCHIVED": "archived",
    "CD-RETIRED": "retired",
    "CD-MISSING-STATUS": None,
    "CD-CLAUDE": "active",
    "CD-CLAUDE-SIBLING": "active",
    "CD-CODEX": "active",
    "CD-CODEX-NO-REPORT": "active",
    "CD-CODEX-STALE": "active",
    "CD-CODEX-BOUND": "active",
    "CD-CODEX-BOUND-SIBLING": "active",
}
branches = {}
for branch_id, status in statuses.items():
    branch = {
        "title": branch_id,
        "report_path": f".conductor/branches/{branch_id}/completion-report.md",
    }
    if status is not None:
        branch["status"] = status
    branches[branch_id] = branch

registry = {
    "schema_version": 1,
    "project": "fixture with spaces",
    "master": {"session_id": "master-session", "current_wave": 1},
    "waves": [],
    "branches": branches,
}
(cd_dir / "registry.json").write_text(json.dumps(registry, indent=2) + "\n")
(cd_dir / "bindings" / "claude-session.json").write_text(
    json.dumps({"session_id": "claude-session", "role": "branch", "branch_id": "CD-CLAUDE"})
    + "\n"
)
(cd_dir / "bindings" / "codex-bound-session.json").write_text(
    json.dumps(
        {
            "session_id": "codex-bound-session",
            "role": "branch",
            "branch_id": "CD-CODEX-BOUND",
        }
    )
    + "\n"
)
PY

write_report() {
  local branch_id="$1"
  mkdir -p "$CD_DIR/branches/$branch_id"
  printf '# Completion Report: %s\n' "$branch_id" > "$CD_DIR/branches/$branch_id/completion-report.md"
}

status_of() {
  local branch_id="$1"
  jq -r --arg branch "$branch_id" '.branches[$branch].status // "<missing>"' "$CD_DIR/registry.json"
}

assert_status() {
  local branch_id="$1" expected="$2" actual
  actual="$(status_of "$branch_id")"
  if [[ "$actual" != "$expected" ]]; then
    printf 'FAIL: %s status: expected %s, got %s\n' "$branch_id" "$expected" "$actual" >&2
    exit 1
  fi
}

run_core() {
  local current_branch="$1" target_branch="$2"
  CD_BRANCH="$current_branch" \
    python3 "$REPO_ROOT/claude-code/scripts/registry.py" \
      mark-report-ready "$CD_DIR" "$target_branch"
}

for branch_id in CD-ACTIVE CD-SUGGESTED CD-SIBLING CD-READY CD-BLOCKED \
  CD-MERGE-PENDING CD-MERGED CD-REJECTED CD-ARCHIVED CD-RETIRED \
  CD-MISSING-STATUS CD-CLAUDE CD-CLAUDE-SIBLING CD-CODEX CD-CODEX-STALE \
  CD-CODEX-BOUND CD-CODEX-BOUND-SIBLING; do
  write_report "$branch_id"
done

# Negative: report absence must fail safely and preserve state.
if run_core CD-NO-REPORT CD-NO-REPORT >/dev/null 2>&1; then
  printf 'FAIL: missing report unexpectedly succeeded\n' >&2
  exit 1
fi
assert_status CD-NO-REPORT active

# Negative: a branch cannot transition a sibling.
if run_core CD-ACTIVE CD-SIBLING >/dev/null 2>&1; then
  printf 'FAIL: sibling transition unexpectedly succeeded\n' >&2
  exit 1
fi
assert_status CD-SIBLING active

# Positive + idempotency for both completable states.
run_core CD-ACTIVE CD-ACTIVE
assert_status CD-ACTIVE report_ready
ready_hash="$(sha256sum "$CD_DIR/registry.json" | awk '{print $1}')"
run_core CD-ACTIVE CD-ACTIVE
[[ "$(sha256sum "$CD_DIR/registry.json" | awk '{print $1}')" == "$ready_hash" ]]

run_core CD-SUGGESTED CD-SUGGESTED
assert_status CD-SUGGESTED report_ready

# Negative: ready is an idempotent no-op; blocked/terminal/unknown states never downgrade.
run_core CD-READY CD-READY
assert_status CD-READY report_ready
for branch_id in CD-BLOCKED CD-MERGE-PENDING CD-MERGED CD-REJECTED \
  CD-ARCHIVED CD-RETIRED CD-MISSING-STATUS; do
  before="$(status_of "$branch_id")"
  if run_core "$branch_id" "$branch_id" >/dev/null 2>&1; then
    printf 'FAIL: protected state for %s unexpectedly succeeded\n' "$branch_id" >&2
    exit 1
  fi
  assert_status "$branch_id" "$before"
done

# Negative: an unresolved caller identity must fail closed.
if env -u CD_BRANCH -u CLAUDE_SESSION_ID \
  python3 "$REPO_ROOT/claude-code/scripts/registry.py" \
    mark-report-ready "$CD_DIR" CD-SIBLING >/dev/null 2>&1; then
  printf 'FAIL: unresolved caller unexpectedly succeeded\n' >&2
  exit 1
fi
assert_status CD-SIBLING active

# Claude adapter: exact report write transitions the bound branch.
CLAUDE_PROJECT_DIR="$PROJECT_ROOT" CD_BRANCH= \
  "$REPO_ROOT/claude-code/scripts/posttooluse-sync.sh" <<JSON
{"session_id":"claude-session","cwd":"$PROJECT_ROOT","hook_event_name":"PostToolUse","tool_name":"Write","tool_input":{"file_path":"$CD_DIR/branches/CD-CLAUDE/completion-report.md"}}
JSON
assert_status CD-CLAUDE report_ready

# Claude adapter: a bound branch writing a sibling path must not transition it.
CLAUDE_PROJECT_DIR="$PROJECT_ROOT" CD_BRANCH= \
  "$REPO_ROOT/claude-code/scripts/posttooluse-sync.sh" <<JSON
{"session_id":"claude-session","cwd":"$PROJECT_ROOT","hook_event_name":"PostToolUse","tool_name":"Write","tool_input":{"file_path":"$CD_DIR/branches/CD-CLAUDE-SIBLING/completion-report.md"}}
JSON
assert_status CD-CLAUDE-SIBLING active

# Installed-style Codex adapter: registration preserves unrelated hooks, then
# PostToolUse dispatch reconciles only CD_BRANCH with a space-bearing cwd.
grep -Fq '.hooks.PostToolUse' "$REPO_ROOT/codex/README.md"
grep -Fq 'SessionStart + PostToolUse present' "$REPO_ROOT/skills/cd-enter/SKILL.md"
CODEX_HOME_FIXTURE="$FIXTURE_ROOT/codex home"
mkdir -p "$CODEX_HOME_FIXTURE"
printf '%s\n' \
  '{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"/keep/me","timeout":5}]}]}}' \
  > "$CODEX_HOME_FIXTURE/hooks.json"
hooks_tmp="$(mktemp "$CODEX_HOME_FIXTURE/hooks.XXXXXX")"
jq --arg post "$REPO_ROOT/codex/posttooluse-sync.sh" \
  '.hooks.PostToolUse = [{"hooks":[{"type":"command","command":$post,"timeout":10}]}]' \
  "$CODEX_HOME_FIXTURE/hooks.json" > "$hooks_tmp"
mv "$hooks_tmp" "$CODEX_HOME_FIXTURE/hooks.json"
jq -e '.hooks.UserPromptSubmit[0].hooks[0].command == "/keep/me"' \
  "$CODEX_HOME_FIXTURE/hooks.json" >/dev/null
codex_post_hook="$(jq -r '.hooks.PostToolUse[0].hooks[0].command' "$CODEX_HOME_FIXTURE/hooks.json")"

# The generated Codex guard also survives the real skill installer.
CODEX_HOME="$CODEX_HOME_FIXTURE" bash "$REPO_ROOT/scripts/install.sh" >/dev/null
grep -Fq 'SessionStart + PostToolUse present' \
  "$CODEX_HOME_FIXTURE/skills/cd-enter/SKILL.md"
cmp "$REPO_ROOT/skills/cd-complete/SKILL.md" \
  "$CODEX_HOME_FIXTURE/skills/cd-complete/SKILL.md"
grep -Fq '.conductor/branches/<branch-id>/completion-report.md' \
  "$CODEX_HOME_FIXTURE/skills/cd-complete/SKILL.md"
[[ -L "$CODEX_HOME_FIXTURE/skills/cd-enter/scripts" ]]
[[ -L "$CODEX_HOME_FIXTURE/skills/cd-complete/scripts" ]]

# An unrelated successful tool must not reconcile a stale report.
CD_BRANCH=CD-CODEX-STALE "$codex_post_hook" <<JSON
{"session_id":"codex-session","cwd":"$PROJECT_ROOT","hook_event_name":"PostToolUse","tool_name":"exec_command","tool_input":{"cmd":"pwd"}}
JSON
assert_status CD-CODEX-STALE active

CD_BRANCH=CD-CODEX "$codex_post_hook" <<JSON
{"session_id":"codex-session","cwd":"$PROJECT_ROOT","hook_event_name":"PostToolUse","tool_name":"apply_patch","tool_input":{"input":"*** Add File: $CD_DIR/branches/CD-CODEX/completion-report.md"}}
JSON
assert_status CD-CODEX report_ready

CD_BRANCH=CD-CODEX-NO-REPORT "$codex_post_hook" <<JSON
{"session_id":"codex-session","cwd":"$PROJECT_ROOT","hook_event_name":"PostToolUse","tool_name":"apply_patch","tool_input":{"input":"*** Add File: $CD_DIR/branches/CD-CODEX-NO-REPORT/completion-report.md"}}
JSON
assert_status CD-CODEX-NO-REPORT active

# Manual/off-tmux Codex path: no CD_BRANCH, identity comes from the hook
# session_id written by $cd-bind. A sibling report path must not be touched.
env -u CD_BRANCH "$codex_post_hook" <<JSON
{"session_id":"codex-bound-session","cwd":"$PROJECT_ROOT","hook_event_name":"PostToolUse","tool_name":"apply_patch","tool_input":{"input":"*** Add File: $CD_DIR/branches/CD-CODEX-BOUND-SIBLING/completion-report.md"}}
JSON
assert_status CD-CODEX-BOUND active
assert_status CD-CODEX-BOUND-SIBLING active

# The bound branch's own report transitions and repeated delivery is byte-idempotent.
env -u CD_BRANCH "$codex_post_hook" <<JSON
{"session_id":"codex-bound-session","cwd":"$PROJECT_ROOT","hook_event_name":"PostToolUse","tool_name":"apply_patch","tool_input":{"input":"*** Add File: $CD_DIR/branches/CD-CODEX-BOUND/completion-report.md"}}
JSON
assert_status CD-CODEX-BOUND report_ready
bound_ready_hash="$(sha256sum "$CD_DIR/registry.json" | awk '{print $1}')"
env -u CD_BRANCH "$codex_post_hook" <<JSON
{"session_id":"codex-bound-session","cwd":"$PROJECT_ROOT","hook_event_name":"PostToolUse","tool_name":"apply_patch","tool_input":{"input":"*** Update File: $CD_DIR/branches/CD-CODEX-BOUND/completion-report.md"}}
JSON
[[ "$(sha256sum "$CD_DIR/registry.json" | awk '{print $1}')" == "$bound_ready_hash" ]]

printf 'PASS: report-ready sync core and Claude/Codex adapters\n'
