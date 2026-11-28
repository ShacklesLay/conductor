#!/usr/bin/env bash
# Engine-neutral Stop-hook core: when a BRANCH session finishes a turn and has
# accumulated enough UN-CHECKPOINTED WORK since wip.md was last updated, block the
# stop ONCE so the model refreshes wip.md while the prompt cache is still warm
# (incremental cost only). That is what makes a context-refresh near-free: wip is
# never more than one work-window behind, so a respawn (cd-refresh, or a fresh
# cd-enter reseed) recovers full working state from wip alone — and a crash or
# rate-limit cutoff costs at most that one un-checkpointed window.
#
# Staleness is measured by WORK DONE, not wall-clock age. We snapshot the transcript
# byte-offset at each wip.md update (the checkpoint baseline) and count tool-call
# events appended since. Idle time (the user being away) appends nothing to the
# transcript, so it can never trigger a nudge.
#
# ENGINE PARAMETER ($1, default "claude"): the ONLY thing that differs between
# Claude Code and codex is the transcript format, and therefore the one jq filter
# that counts tool-call events in the un-checkpointed tail. Both engines pass the
# same Stop-hook contract otherwise (session_id / cwd / transcript_path /
# stop_hook_active on stdin; {decision:"block",reason} on stdout — codex mirrors
# Claude Code's Stop schema exactly, verified against the codex binary 2026-07-21).
# claude-code/scripts/stop-wip-nudge.sh and codex/stop-wip-nudge.sh are thin shims
# that exec this with the right engine.
#
# Never blocks on internal errors (golden rule).

ENGINE="${1:-claude}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

MIN_UNSAVED_ACTIONS=20 # tool-call events since last wip.md update => stale
NUDGE_COOLDOWN=1800    # do not re-nudge the same branch more often than this (s)

[ "$ROLE" = "branch" ] || exit 0
[ -n "$BRANCH_ID" ] || exit 0
[ -n "$CD_DIR" ] || exit 0

# Respect the loop guard: if this stop already follows a stop-hook block, let it pass.
[ "$(cd_json '.stop_hook_active')" = "true" ] && exit 0

transcript="$(cd_json '.transcript_path')"
[ -n "$transcript" ] && [ -f "$transcript" ] || exit 0

bdir="$CD_DIR/branches/$BRANCH_ID"
[ -d "$bdir" ] || exit 0
wip="$bdir/wip.md"
ckpt="$bdir/.wip-checkpoint" # "<wip_mtime> <transcript_byte_offset>" at last checkpoint
stamp="$bdir/.wip-nudge-ts"

now="$(date +%s)" || exit 0
cur_size="$(stat -c %s "$transcript" 2>/dev/null || stat -f %z "$transcript" 2>/dev/null || echo 0)"
w_mtime=0
[ -f "$wip" ] && w_mtime="$(stat -c %Y "$wip" 2>/dev/null || stat -f %m "$wip" 2>/dev/null || echo 0)"

# Load the checkpoint baseline recorded the last time we saw this wip.md mtime.
saved_wmtime=0; saved_off=0
if [ -f "$ckpt" ]; then
  read -r saved_wmtime saved_off _ < "$ckpt" 2>/dev/null || true
fi
case "$saved_wmtime" in ''|*[!0-9]*) saved_wmtime=0 ;; esac
case "$saved_off"    in ''|*[!0-9]*) saved_off=0 ;; esac
case "$cur_size"     in ''|*[!0-9]*) cur_size=0 ;; esac

# Rebase the baseline whenever wip.md was (re)written, or the transcript rotated/
# shrank. In all these cases there is, by definition, no un-checkpointed work to
# nudge about — record the new offset and stop. (First run for a branch lands
# here too: it just establishes the baseline, never nudges.)
if [ "$w_mtime" != "$saved_wmtime" ] || [ "$cur_size" -lt "$saved_off" ]; then
  printf '%s %s\n' "$w_mtime" "$cur_size" > "$ckpt" 2>/dev/null || true
  exit 0
fi

# wip.md unchanged since the baseline: count tool-call events appended since.
# Parse ONLY the un-checkpointed tail (cheap; bounded by un-saved work, not the
# whole transcript). fromjson? skips any partial/garbage line defensively.
# The select() filter is the ONE engine-specific piece:
#   claude — assistant messages carry tool_use blocks in .message.content[]
#   codex  — rollout JSONL response_item lines whose payload is a tool call
#            (custom_tool_call = shell/apply_patch etc; function_call = MCP/tools)
case "$ENGINE" in
  codex)
    count_filter='fromjson? | select(.type=="response_item") | select((.payload.type=="custom_tool_call") or (.payload.type=="function_call")) | 1'
    ;;
  agy)
    count_filter='fromjson? | select(.type=="PLANNER_RESPONSE") | .tool_calls[]? | select(.name=="write_file" or .name=="edit_file" or .name=="run_command") | 1'
    ;;
  *)
    count_filter='fromjson? | select(.type=="assistant") | .message.content[]? | select(.type=="tool_use") | 1'
    ;;
esac

n="$(tail -c +$(( saved_off + 1 )) "$transcript" 2>/dev/null \
  | jq -rR "$count_filter" 2>/dev/null \
  | wc -l | tr -d ' ')"
case "$n" in ''|*[!0-9]*) n=0 ;; esac

# Not enough un-checkpointed work yet — nothing to do.
[ "$n" -lt "$MIN_UNSAVED_ACTIONS" ] && exit 0

# Cooldown: only nudge once per window even if the model ignores us (it may keep
# working without updating wip.md, which leaves the baseline unchanged).
if [ -f "$stamp" ]; then
  s_mtime="$(stat -c %Y "$stamp" 2>/dev/null || stat -f %m "$stamp" 2>/dev/null || echo 0)"
  [ $(( now - s_mtime )) -le "$NUDGE_COOLDOWN" ] && exit 0
fi
touch "$stamp" 2>/dev/null || true

reason="Conductor: ${BRANCH_ID} 自上次 wip.md 更新以来已积累 ${n}+ 个未落盘的操作。趁上下文还热，现在就更新 .conductor/branches/${BRANCH_ID}/wip.md —— bullet 体、尽量精简但宁详勿漏，只记 repo 找不回来的东西（代码 diff / 文件内容这类 git 能 checkout 的别抄进来）：进行中 / 下一步 / 关键决策及理由 / 已排除的死胡同及原因 / 与用户达成的口头约定 / 重跑要用的「步骤→脚本→参数·flag·数值」映射（脚本文件虽在 repo 里，但「哪一步跑哪个、带什么参数」git 查不到，必须记）。另：分数 / 测过的数值 / 排除的配比·方案这类**花一次 run 才得到的证据**追加进 .conductor/branches/${BRANCH_ID}/ledger.md（append-only、refresh 永不 prune），别塞进会被 prune 的 wip.md。写完后接着推进你手头的任务——这条提醒只是让你落盘检查点，不是停止信号，也别因它开新方向；只有当任务本就已完成、或正等用户输入/决策时，落盘后才照常停下。"

if [ "$ENGINE" = "agy" ]; then
  jq -nc --arg r "$reason" '{decision:"continue", reason:$r}' 2>/dev/null \
    || printf '{"decision":"continue","reason":"Conductor: update your wip.md now (work has accrued since the last update), then continue your in-flight work — this nudge is a checkpoint, not a stop signal."}'
else
  jq -nc --arg r "$reason" '{decision:"block", reason:$r}' 2>/dev/null \
    || printf '{"decision":"block","reason":"Conductor: update your wip.md now (work has accrued since the last update), then continue your in-flight work — this nudge is a checkpoint, not a stop signal."}'
fi

exit 0
