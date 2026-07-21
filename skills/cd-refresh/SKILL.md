---
name: cd-refresh
description: "Reset ONE branch's context — persist its wip, retire its session, respawn fresh+wip (drops the long transcript, reseeds from brief+wip). Master-only; other branches keep running."
---

<!-- AUTO-GENERATED from commands-src/cd-refresh.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — check the refresh target** (brief present? pane running? wip age?). (`$CODEX_HOME/skills/cd-refresh/scripts` is a symlink to the shared scripts.) Run and read:

```bash
B="$ARGUMENTS"; D=".conductor/branches/$B"; R="${CODEX_HOME:-$HOME/.codex}/skills/cd-refresh"
if [ ! -f "$D/brief.md" ]; then echo "NO brief for $B — run /conductor-cc:cd-branch first, nothing to refresh."; else echo "brief: ok"; [ -f "$D/wip.md" ] && echo "wip.md: present ($(wc -l < "$D/wip.md") lines)" || echo "wip.md: MISSING — a fresh respawn would carry ONLY the brief. Persist first."; P="$(bash "$R/scripts/cd-tmux.sh" find-pane "$B" 2>/dev/null)"; [ -n "$P" ] && echo "pane: ${P%%|*} running '${P##*|}'" || echo "pane: none titled $B"; fi
```

The respawn step below launches a `claude` branch; for a codex branch, swap the spawn command to `codex --dangerously-bypass-hook-trust` (see /conductor-cc:cd-enter for the exact codex spawn form).

A refresh is **persist → retire → respawn fresh**. The branch keeps its `brief.md`, its
`wip.md`, and its append-only `ledger.md`; everything else (its long transcript) is dropped.
The durable state lives in **two files with OPPOSITE rules**: `wip.md` is the volatile
control-state snapshot (in-progress / next / current hypothesis) and MUST be pruned to a tight
current state; `ledger.md` is the append-only evidence ledger (every run-produced score /
measurement / decision / ruled-out config) and is **NEVER pruned**. So force the branch to
(a) **append** new evidence to `ledger.md` and (b) flush un-checkpointed control-state into
`wip.md` **and prune that down** (drop stale / superseded / already-landed / redundant lines)
BEFORE killing it. **Prune touches `wip.md` ONLY — never `ledger.md`.** Never retire first —
and never let `wip.md` grow into an append-only journal that poisons the fresh context (that
is exactly what `ledger.md` is for).

> Pane detection runs through `${CODEX_HOME:-$HOME/.codex}/skills/cd-refresh/scripts/cd-tmux.sh find-pane` (a real
> script), NOT inline `awk` — slash-command `$1/$2` substitution clobbers awk field refs in a
> command body and would make the matcher silently misjudge "no pane" → skipping the persist
> gate → losing un-checkpointed work. Keep matching in the script.

## Step 1 — Persist gate (only if the branch pane is running)

Send the branch a persist order on ITS pane — **append new evidence to `ledger.md`, then prune
`wip.md` to current state** — and wait for a `refresh.ok` sentinel. **Do NOT retire until it
appears** — killing first would lose whatever is not yet in `wip.md` or `ledger.md`.

```bash
B="$ARGUMENTS"; D=".conductor/branches/$B"; R="${CODEX_HOME:-$HOME/.codex}/skills/cd-refresh"
rm -f "$D/refresh.ok"
P="$(bash "$R/scripts/cd-tmux.sh" find-pane "$B")"
pid="${P%%|*}"; cmd="${P##*|}"
if [ -z "$pid" ] || { [ "$cmd" != "claude" ] && [ "$cmd" != "node" ] && [ "$cmd" != "codex" ]; }; then
  echo "no running claude pane for $B — skipping persist; respawn will use on-disk wip.md as-is"
else
  tmux send-keys -t "$pid" "Conductor refresh: 维护两类文件，规则相反，别混。【A. ledger.md = 只增不删的账本】把本次新产生的证据**追加**进 .conductor/branches/$B/ledger.md：每轮训练/eval 的分数、测过的数值、做出的决策及理由、排除的配比/方案及原因。**绝不删、不精炼、不重排**——只有发现旧记录写错了才就地改那一行。文件不存在就新建。【B. wip.md = 易变控制态快照，这才是要 prune 的】精炼成一份『交接给新会话的当前状态』：进行中 / 下一步 / 当前假设 / 与用户口头约定 / 重跑要用的具体路径·命令；并保留一行指针指向 ledger.md。①补未落盘的控制态；②删已过时、已被推翻、已完成的旧控制行——refresh 后 transcript 全丢、新会话只读 wip+ledger，臃肿或自相矛盾的陈旧控制信息会污染新上下文。判据：产生它是否花了一次 run？花了（分数/测量值）就是证据，进 ledger 永久保留，即使理论上能重算；只有 repo 能**廉价且确定性**重建的（文件内容、代码状态）才不记、只留指针。**prune 只作用于 wip.md；绝不触碰 ledger.md 或任何其它 branch 记录文件。**做完执行 touch .conductor/branches/$B/refresh.ok 然后停，不要做其他事。"
  sleep 0.3; tmux send-keys -t "$pid" Enter
  echo "persist-order sent to $pid; waiting up to ~600s for refresh.ok ..."
  i=0; until [ -f "$D/refresh.ok" ] || [ "$i" -ge 200 ]; do sleep 3; i=$((i+1)); done
  if [ ! -f "$D/refresh.ok" ]; then
    echo "ABORT: refresh.ok did not appear — the branch has not confirmed its wip is current."
    echo "Do NOT retire. Tell the user; let the branch finish updating wip.md, then re-run /conductor-cc:cd-refresh $B."
    exit 0
  fi
  echo "refresh.ok received — wip.md is current, safe to retire."
fi
```

If the block printed **ABORT**, stop here and report to the user — do not run Step 2/3.

## Step 2 — Retire the old pane + clear stale binding (KEEP wip.md + ledger.md!)

Gracefully close the old session. **Unlike `/conductor-cc:cd-merge`, do NOT delete `wip.md` or
`ledger.md`** — the respawn reads `wip.md`, and `ledger.md` is the branch's accumulated
deliverable. Drop the retired session's binding so the fresh session re-binds cleanly.

```bash
B="$ARGUMENTS"; D=".conductor/branches/$B"; R="${CODEX_HOME:-$HOME/.codex}/skills/cd-refresh"
# Bug-B guard: remove the retired session's binding file so the respawn's SessionStart
# auto-bind (CD_BRANCH) cleanly re-points bound_session_id to the NEW session id.
old_sid="$(jq -r --arg b "$B" '.branches[$b].bound_session_id // empty' .conductor/registry.json 2>/dev/null || true)"
[ -n "$old_sid" ] && rm -f ".conductor/bindings/$old_sid.json"
# Reset stop-nudge bookkeeping (references the OLD transcript) + sentinel.
# KEEP wip.md + brief.md + ledger.md — only the three ephemeral dotfiles + sentinel are removed.
rm -f "$D/.wip-checkpoint" "$D/.wip-nudge-ts" "$D/refresh.ok"
# Gracefully retire the pane.
P="$(bash "$R/scripts/cd-tmux.sh" find-pane "$B")"
pid="${P%%|*}"; cmd="${P##*|}"
if [ -z "$pid" ]; then
  echo "no pane titled $B — nothing to retire (will spawn fresh)"
elif [ "$cmd" != "claude" ] && [ "$cmd" != "node" ] && [ "$cmd" != "codex" ]; then
  echo "pane $pid ($B) runs '$cmd', not a claude session — leaving it (no kill)"
else
  tmux send-keys -t "$pid" "/exit"; sleep 0.3; tmux send-keys -t "$pid" Enter
  i=0; gone=""
  while [ "$i" -lt 6 ]; do
    sleep 1
    c="$(tmux display-message -p -t "$pid" '#{pane_current_command}' 2>/dev/null)" || { gone=1; break; }
    [ "$c" = "claude" ] || [ "$c" = "node" ] || [ "$c" = "codex" ] || break
    i=$((i+1))
  done
  [ -z "$gone" ] && tmux kill-pane -t "$pid" 2>/dev/null
  echo "retired old pane for $B"
fi
```

## Step 3 — Respawn fresh+wip

Spawn a new pane beside the master; SessionStart injects `brief.md` + the just-updated
`wip.md` (the on-disk `ledger.md` is NOT re-injected — the fresh session reads it on demand via
the one-line pointer in `wip.md`) and auto-binds via `CD_BRANCH`, **dropping the old
transcript**. Layout via the shared
script (its failure must NOT block the spawn, so it is a separate statement, not `&&`-chained).
**Off-tmux:** open a new tab, run `claude`, then `/conductor-cc:cd-bind $ARGUMENTS`.

```bash
B="$ARGUMENTS"; R="${CODEX_HOME:-$HOME/.codex}/skills/cd-refresh"
if [ -n "$TMUX" ]; then
  NP=$(tmux split-window -t "$TMUX_PANE" -PF '#{pane_id}' -c "$PWD") && \
  tmux select-pane -t "$NP" -T "$B" && \
  COL=$(bash "$R/scripts/cd-tmux.sh" pick-color "$B") && \
  tmux select-pane -t "$NP" -P "fg=colour$COL" && \
  tmux set -w -t "$NP" pane-border-status top
  bash "$R/scripts/cd-tmux.sh" relayout "$TMUX_PANE"
  tmux send-keys -t "$NP" "CD_BRANCH='$B' claude 'Greet in the working language of the user: you have been refreshed (a fresh session) — based on the injected brief and wip, state in 2-3 sentences where you will continue from, then wait.'" Enter
else
  echo "off-tmux: open a new tab, run 'claude', then /conductor-cc:cd-bind $B"
fi
```

Confirm with the user that the new pane greeted as `$ARGUMENTS` and restated its continuation
point from brief + wip. The branch now runs with a clean context seeded only by its durable
state — the refresh is complete.
