#!/usr/bin/env bash
# Stop hook: when a BRANCH session finishes a turn and its wip.md lags the
# transcript by more than the staleness threshold, block the stop once so the
# model updates wip.md while the prompt cache is still warm (incremental cost
# only). This is what makes parking near-free: by park time wip is never more
# than one threshold-window stale, so /conductor-cc:cd-park needs no broadcast.
# Never blocks on internal errors (golden rule).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

STALE_AFTER=1800   # wip.md lagging transcript by more than this (s) => stale
NUDGE_COOLDOWN=1800 # do not re-nudge the same branch more often than this (s)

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
stamp="$bdir/.wip-nudge-ts"

now="$(date +%s)" || exit 0
t_mtime="$(stat -c %Y "$transcript" 2>/dev/null || stat -f %m "$transcript" 2>/dev/null)" || exit 0
w_mtime=0
[ -f "$wip" ] && w_mtime="$(stat -c %Y "$wip" 2>/dev/null || stat -f %m "$wip" 2>/dev/null || echo 0)"

# Fresh enough — nothing to do.
[ $(( t_mtime - w_mtime )) -le "$STALE_AFTER" ] && exit 0

# Cooldown: only nudge once per window even if the model ignores us.
if [ -f "$stamp" ]; then
  s_mtime="$(stat -c %Y "$stamp" 2>/dev/null || stat -f %m "$stamp" 2>/dev/null || echo 0)"
  [ $(( now - s_mtime )) -le "$NUDGE_COOLDOWN" ] && exit 0
fi
touch "$stamp" 2>/dev/null || true

reason="Conductor: ${BRANCH_ID} 的 wip.md 已落后会话活动超过 $(( STALE_AFTER / 60 )) 分钟。趁上下文还热，现在就更新 .conductor/branches/${BRANCH_ID}/wip.md —— bullet 体、全文 ≤40 行，只记 repo 找不回来的东西（git log 能查到的不要写）：进行中 / 下一步 / 关键决策 / 已排除的死胡同及原因 / 与用户达成的口头约定。写完即停，不要做其他事。"

jq -nc --arg r "$reason" '{decision:"block", reason:$r}' 2>/dev/null \
  || printf '{"decision":"block","reason":"Conductor: update your wip.md now (it is stale), then stop."}'

exit 0
