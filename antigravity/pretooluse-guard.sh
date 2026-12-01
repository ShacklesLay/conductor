#!/usr/bin/env bash
# Antigravity CLI (agy) PreToolUse guard.
#
# Enforces Conductor role firewalls for write_file / edit_file / run_command:
#   - RULE C (branch|explainer|dispatch): block writes to Conductor master records
#   - RULE B (master): block direct edits to immutable merge archives (snapshots/merges/)
#   - RULE D (master): block project-file edits outside .conductor/ (escape: CD_FIREWALL_OFF=1 or .firewall-off)
#   - RULE A (master, opt-in via CD_READ_FIREWALL_ON=1 or .read-firewall-on): block bulk-read bash tools
#
# Always emits {"decision":"ask"} (NOT "allow") on pass-through so interactive agy
# continues prompting normally while --dangerously-skip-permissions auto-approves.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-agy.sh
. "$SCRIPT_DIR/lib-agy.sh"

agy_pass() {
  printf '{"decision":"ask"}\n'
  exit 0
}

agy_deny() {
  local reason="${1:-Blocked by Conductor PreToolUse guard.}"
  jq -nc --arg r "$reason" '{decision:"deny", reason:$r}' 2>/dev/null \
    || printf '{"decision":"deny","reason":"Blocked by Conductor PreToolUse guard."}\n'
  exit 0
}

agy_decide() {
  local decision="${1:-ask}" reason="${2:-}"
  if [ "$decision" = "deny" ]; then
    agy_deny "$reason"
  fi
  jq -nc --arg r "$reason" '{decision:"ask", reason:$r}' 2>/dev/null \
    || printf '{"decision":"ask"}\n'
  exit 0
}

[ "$ROLE" = "none" ] && agy_pass
[ -n "$CD_DIR" ] || agy_pass

target_raw="$(printf '%s' "$CD_TOOL_INPUT" | jq -r '.Path // .TargetFile // .file_path // empty' 2>/dev/null || true)"
target_abs=""
[ -n "$target_raw" ] && target_abs="$(cd_abspath "$target_raw" 2>/dev/null || true)"

cond_real="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$CD_DIR" 2>/dev/null || printf '%s' "$CD_DIR")"
rel_in_conductor=""
case "$target_abs" in
  "$cond_real"/*) rel_in_conductor="${target_abs#"$cond_real"/}" ;;
  */.conductor/*) rel_in_conductor="${target_abs##*/.conductor/}" ;;
esac

# ---------------------------------------------------------------------------
# RULE S: secretary hard write-lock (read-only across project & master records)
# ---------------------------------------------------------------------------
if [ "$ROLE" = "secretary" ]; then
  sec_root="$cond_real/branches/CD-S01/"
  case "$CD_TOOL" in
    write_file|edit_file|Write|Edit|MultiEdit|NotebookEdit)
      case "$target_abs" in
        "$sec_root"*) agy_pass ;;
        *)
          agy_deny "Secretary (CD-S01) is hard write-locked off project files, bindings, and master records ($target_raw). Write only under .conductor/branches/CD-S01/."
          ;;
      esac
      ;;
    run_command|Bash)
      cmd="$(printf '%s' "$CD_TOOL_INPUT" | jq -r '.CommandLine // .command // empty' 2>/dev/null || true)"
      reason="$(CD_GUARD_CWD="${CD_CWD:-$PWD}" python3 "$CD_CORE_SCRIPTS/secretary_cmd_guard.py" "$cmd" 2>/dev/null)" || {
        agy_deny "${reason:-Secretary (CD-S01) shell write-lock: command blocked.}"
      }
      ;;
  esac
  agy_pass
fi

# ---------------------------------------------------------------------------
# RULE C: branch-write-guard
# ---------------------------------------------------------------------------
if [ "$ROLE" = "branch" ] || [ "$ROLE" = "explainer" ] || [ "$ROLE" = "dispatch" ]; then
  OWN_ID="$BRANCH_ID"
  [ "$ROLE" = "explainer" ] && OWN_ID="CD-E01"
  case "$CD_TOOL" in
    write_file|edit_file|Write|Edit|MultiEdit)
      if [ -n "$rel_in_conductor" ]; then
        case "$rel_in_conductor" in
          branches/"$OWN_ID"/report.approved|branches/"$OWN_ID"/merge-record.md)
            agy_deny "Branch sessions cannot write merge-gate files ($rel_in_conductor). Only the master/verifier may create approval sentinels and merge records."
            ;;
          branches/"$OWN_ID"/*) ;;
          bindings/"$CD_SID".json) ;;
          *)
            agy_deny "Branch sessions cannot write Conductor master records ($rel_in_conductor). Put outcomes in your completion-report via /cd-complete; the master merges only approved reports."
            ;;
        esac
      fi
      ;;
  esac
  agy_pass
fi

# ---------------------------------------------------------------------------
# Master-only rules
# ---------------------------------------------------------------------------
cd_is_master || agy_pass

DOWN="deny"
if [ "${CD_FIREWALL_OFF:-}" = "1" ] || [ -f "$CD_DIR/.firewall-off" ]; then
  DOWN="ask"
fi

# RULE B: merge archives are immutable and may only be created by registry.py finalize-merge.
case "$rel_in_conductor" in
  snapshots/merges/*)
    case "$CD_TOOL" in
      write_file|edit_file|Write|Edit|MultiEdit)
        agy_deny "Merge archives are immutable and core-owned. Use /cd-merge; registry.py finalize-merge verifies approval and creates the archive."
        ;;
    esac
    ;;
esac

if [ "$CD_TOOL" = "run_command" ] || [ "$CD_TOOL" = "Bash" ]; then
  cmd="$(printf '%s' "$CD_TOOL_INPUT" | jq -r '.CommandLine // .command // empty' 2>/dev/null || true)"
  if printf '%s' "$cmd" | grep -Eq '(>|tee|cp|mv|rm)[[:space:]].*\.conductor/snapshots/merges/'; then
    agy_deny "Merge archives are immutable and core-owned. Use /cd-merge; registry.py finalize-merge verifies approval and creates the archive."
  fi
fi

# RULE D: master-write-guard — master is a control room, not an implementer.
case "$CD_TOOL" in
  write_file|edit_file|Write|Edit|MultiEdit)
    if [ -n "$target_abs" ] && [ -z "$rel_in_conductor" ]; then
      agy_decide "$DOWN" "Master sessions do not edit project files ($target_raw). Route this work to a branch: /cd-branch + brief, then open it via /cd-enter. (Escape hatch: CD_FIREWALL_OFF=1 or .conductor/.firewall-off downgrades to ask.)"
    fi
    ;;
esac

# RULE A: read-firewall (opt-in)
if [ "${CD_READ_FIREWALL_ON:-}" != "1" ] && [ ! -f "$CD_DIR/.read-firewall-on" ]; then
  agy_pass
fi

if [ "$CD_TOOL" = "run_command" ] || [ "$CD_TOOL" = "Bash" ]; then
  cmd="$(printf '%s' "$CD_TOOL_INPUT" | jq -r '.CommandLine // .command // empty' 2>/dev/null || true)"
  if printf '%s' "$cmd" | grep -Eq '(^|[^[:alnum:]_])(trellis|task\.py)([^[:alnum:]_]|$)'; then
    agy_decide "$DOWN" "Task runners (trellis / task.py) do implementation work and must not run in the master session. Route the work to a branch (/cd-branch) and start the task there."
  fi
  if printf '%s' "$cmd" | grep -Eq '(^|[^[:alnum:]_-])(rg|grep|egrep|fgrep|ag|find|curl|wget)([^[:alnum:]_-]|$)'; then
    agy_decide "$DOWN" "That bash command bulk-reads/fetches into the master context, bypassing the read-firewall. Delegate to a research subagent."
  fi
fi

agy_pass
