#!/usr/bin/env bash
# Shared shell bootstrap for Conductor Antigravity CLI (agy) hooks.
#
# CRITICAL PIPE DIFFERENCE FROM CLAUDE/CODEX:
# agy invokes hook commands synchronously via sh -c and may keep stdin open until
# a single JSON object has been consumed rather than closing EOF immediately.
# Never use bare `cat` on stdin; decode exactly one JSON object with select+raw_decode.

set -uo pipefail

AGY_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CD_CORE_SCRIPTS="$AGY_SCRIPT_DIR/../claude-code/scripts"

agy_read_stdin_json() {
  python3 -c '
import codecs, json, os, select
text = ""
try:
    decoder = codecs.getincrementaldecoder("utf-8")("replace")
    timeout = 2.0
    while True:
        ready, _, _ = select.select([0], [], [], timeout)
        if not ready:
            text += decoder.decode(b"", True)
            break
        chunk = os.read(0, 65536)
        if not chunk:
            text += decoder.decode(b"", True)
            break
        timeout = 0.2
        text += decoder.decode(chunk)
        stripped = text.lstrip()
        if not stripped:
            continue
        try:
            end = json.JSONDecoder().raw_decode(stripped)[1]
            text = stripped[:end]
            break
        except ValueError:
            continue
except Exception:
    pass
text = text.strip()
print(text if text else "{}", end="")
' 2>/dev/null || printf '{}'
}

AGY_HOOK_INPUT="$(agy_read_stdin_json)"
[ -n "$AGY_HOOK_INPUT" ] || AGY_HOOK_INPUT='{}'

agy_json() {
  printf '%s' "$AGY_HOOK_INPUT" | jq -r "$1 // empty" 2>/dev/null || true
}

_agy_meta_sid=""
if [ -n "${ANTIGRAVITY_SOURCE_METADATA:-}" ]; then
  _agy_meta_sid="$(python3 -c '
import json, os
try:
    d = json.loads(os.environ.get("ANTIGRAVITY_SOURCE_METADATA", ""))
    print(((d.get("tool") or {}).get("conversationId") or d.get("conversationId") or "").strip(), end="")
except Exception:
    pass
' 2>/dev/null || true)"
fi

CD_SID="$(agy_json '.conversationId // .session_id // empty')"
[ -n "$CD_SID" ] || CD_SID="${CD_SID:-$_agy_meta_sid}"

CD_CWD="$(agy_json '.cwd // .workspacePaths[0] // empty')"
[ -n "$CD_CWD" ] || CD_CWD="$PWD"

CD_EVENT="$(agy_json '.hookEventName // .hook_event_name // empty')"
CD_TOOL="$(agy_json '.toolCall.name // .tool_name // empty')"
CD_TOOL_INPUT="$(printf '%s' "$AGY_HOOK_INPUT" | jq -c '.toolCall.args // .tool_input // {}' 2>/dev/null || printf '{}')"
AGY_TRANSCRIPT_PATH="$(agy_json '.transcriptPath // .transcript_path // empty')"
AGY_TOOL_ERROR="$(agy_json '.error // empty')"

# Locate nearest ancestor .conductor directory starting from CD_CWD
CD_DIR=""
_d="$CD_CWD"
while [ -n "$_d" ] && [ "$_d" != "/" ]; do
  if [ -d "$_d/.conductor" ]; then
    CD_DIR="$_d/.conductor"
    break
  fi
  _d="$(dirname "$_d")"
done
unset _d
CD_REGISTRY="${CD_DIR:+$CD_DIR/registry.json}"

ROLE="none"
BRANCH_ID=""

if [ -n "$CD_DIR" ]; then
  if [ -n "$CD_SID" ] && [ -f "$CD_DIR/bindings/$CD_SID.json" ]; then
    ROLE="$(jq -r '.role // "unbound"' "$CD_DIR/bindings/$CD_SID.json" 2>/dev/null || echo "unbound")"
    BRANCH_ID="$(jq -r '.branch_id // empty' "$CD_DIR/bindings/$CD_SID.json" 2>/dev/null || true)"
  elif [ -n "${CD_BRANCH:-}" ]; then
    BRANCH_ID="$CD_BRANCH"
    if [ "$CD_BRANCH" = "CD-E01" ]; then
      ROLE="explainer"
    elif [ "$CD_BRANCH" = "CD-S01" ]; then
      ROLE="secretary"
    else
      ROLE="branch"
    fi
  elif [ "${CD_ROLE:-}" = "explainer" ]; then
    ROLE="explainer"
    BRANCH_ID="CD-E01"
  elif [ "${CD_ROLE:-}" = "secretary" ]; then
    ROLE="secretary"
    BRANCH_ID="CD-S01"
  elif [ -f "$CD_REGISTRY" ]; then
    _master_sid="$(jq -r '.master.session_id // empty' "$CD_REGISTRY" 2>/dev/null || true)"
    if [ -n "$CD_SID" ] && [ -n "$_master_sid" ] && [ "$CD_SID" = "$_master_sid" ]; then
      ROLE="master"
    elif [ -z "$_master_sid" ]; then
      ROLE="master_candidate"
    else
      ROLE="unbound"
    fi
    unset _master_sid
  else
    ROLE="unbound"
  fi
fi

cd_is_master() {
  [ "$ROLE" = "master" ]
}

cd_abspath() {
  local raw="${1:-}"
  [ -n "$raw" ] || return 1
  case "$raw" in
    /*) python3 -c 'import os,sys; print(os.path.realpath(os.path.abspath(sys.argv[1])))' "$raw" 2>/dev/null || printf '%s\n' "$raw" ;;
    *) python3 -c 'import os,sys; print(os.path.realpath(os.path.abspath(os.path.join(sys.argv[1], sys.argv[2]))))' "$CD_CWD" "$raw" 2>/dev/null || printf '%s/%s\n' "$CD_CWD" "$raw" ;;
  esac
}
