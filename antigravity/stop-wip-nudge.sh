#!/usr/bin/env bash
# Antigravity CLI (agy) Stop hook: delegates WIP nudging to claude-code/scripts/wip-nudge.sh agy.
#
# Prevents premature Stop loops:
#   - requires terminationReason == "NO_TOOL_CALL"
#   - requires continuationActive != true
#   - skips when the last PLANNER_RESPONSE called ask_question / enter_plan_mode / exit_plan_mode

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-agy.sh
. "$SCRIPT_DIR/lib-agy.sh"

stop_noop() {
  printf '{"decision":""}\n'
  exit 0
}

term_reason="$(agy_json '.terminationReason')"
[ "$term_reason" = "NO_TOOL_CALL" ] || stop_noop

cont_active="$(printf '%s' "$AGY_HOOK_INPUT" | jq -r '.continuationActive // false' 2>/dev/null || echo false)"
[ "$cont_active" = "true" ] && stop_noop

[ -n "$AGY_TRANSCRIPT_PATH" ] && [ -f "$AGY_TRANSCRIPT_PATH" ] || stop_noop

# Check if the last PLANNER_RESPONSE handed back / asked a question
skip_handback="$(python3 -c '
import json, sys
last_tools = []
try:
    with open(sys.argv[1], "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                rec = json.loads(line)
            except Exception:
                continue
            if rec.get("type") == "PLANNER_RESPONSE":
                last_tools = [t.get("name") for t in (rec.get("tool_calls") or []) if isinstance(t, dict)]
except Exception:
    pass
print("1" if any(n in ("ask_question", "enter_plan_mode", "exit_plan_mode") for n in last_tools) else "0", end="")
' "$AGY_TRANSCRIPT_PATH" 2>/dev/null || echo 0)"
[ "$skip_handback" = "1" ] && stop_noop

normalized="$(printf '%s' "$AGY_HOOK_INPUT" | jq -c \
  --arg sid "$CD_SID" \
  --arg cwd "$CD_CWD" \
  --arg tp "$AGY_TRANSCRIPT_PATH" \
  '. + {session_id: $sid, cwd: $cwd, transcript_path: $tp, stop_hook_active: (.continuationActive // false)}' 2>/dev/null || true)"
[ -n "$normalized" ] || stop_noop

out="$(printf '%s' "$normalized" | CD_SID="$CD_SID" bash "$CD_CORE_SCRIPTS/wip-nudge.sh" agy 2>/dev/null || true)"
if [ -n "$out" ]; then
  printf '%s\n' "$out"
  exit 0
fi

stop_noop
