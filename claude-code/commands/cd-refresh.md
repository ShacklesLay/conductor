---
description: "Reset ONE branch's context — persist its wip, retire its session, respawn fresh+wip (drops the long transcript, reseeds from brief+wip). Master-only; other branches keep running."
argument-hint: "<branch-id>"
allowed-tools: ["Read", "Bash"]
---

Refresh target: `$ARGUMENTS` — reset its context by reseeding a **fresh** session from `brief.md` + `wip.md`, dropping the accumulated transcript. Run this **from the master**. This resets ONE branch while every other branch keeps running.

State of `$ARGUMENTS` right now (brief exists? pane running? wip age?):
!`B="$ARGUMENTS"; D=".conductor/branches/$B"; R="${CLAUDE_PLUGIN_ROOT}"; if [ ! -f "$D/brief.md" ]; then echo "NO brief for $B — run /conductor-cc:cd-branch first, nothing to refresh."; else echo "brief: ok"; if [ -f "$D/wip.md" ]; then echo "wip.md: present ($(wc -l < "$D/wip.md") lines, mtime $(date -r "$D/wip.md" '+%H:%M:%S' 2>/dev/null))"; else echo "wip.md: MISSING — a fresh respawn would carry ONLY the brief. Persist first."; fi; P="$(bash "$R/scripts/cd-tmux.sh" find-pane "$B" 2>/dev/null)"; if [ -n "$P" ]; then echo "pane: ${P%%|*} running '${P##*|}'"; else echo "pane: none titled $B (not currently open — respawn will use on-disk wip.md as-is)"; fi; fi`

A refresh is **persist → retire → respawn fresh**. The branch keeps its `brief.md` + `wip.md`;
everything else (its long transcript) is dropped. **`wip.md` is the ONLY seed** — so force the
branch to flush its un-checkpointed state into `wip.md` **and prune it down to a tight
current-state snapshot** (drop stale / superseded / already-landed / redundant lines) BEFORE
killing it. Never retire first — and never let `wip.md` grow into an append-only journal that
poisons the fresh context.

> Pane detection runs through `${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh find-pane` (a real
> script), NOT inline `awk` — slash-command `$1/$2` substitution clobbers awk field refs in a
> command body and would make the matcher silently misjudge "no pane" → skipping the persist
> gate → losing un-checkpointed work. Keep matching in the script.

## Step 1 — Persist gate (only if the branch pane is running)

Send the branch a persist-and-prune order on ITS pane, then wait for a `refresh.ok` sentinel.
**Do NOT retire until it appears** — killing first would lose whatever is not yet in `wip.md`.

```bash
B="$ARGUMENTS"; D=".conductor/branches/$B"; R="${CLAUDE_PLUGIN_ROOT}"
rm -f "$D/refresh.ok"
P="$(bash "$R/scripts/cd-tmux.sh" find-pane "$B")"
pid="${P%%|*}"; cmd="${P##*|}"
if [ -z "$pid" ] || { [ "$cmd" != "claude" ] && [ "$cmd" != "node" ]; }; then
  echo "no running claude pane for $B — skipping persist; respawn will use on-disk wip.md as-is"
else
  tmux send-keys -t "$pid" "Conductor refresh: 把 wip.md 精炼成一份『交接给新会话的当前状态快照』，不是往后追加的流水账。两件事一起做——①补：把所有未落盘的进展写进去（进行中 / 下一步 / 关键决策及其理由 / 已排除的死胡同及原因 / 与用户口头约定 / 任何重跑要用的具体路径·命令·数值）；②删：清理掉已过时、已被后续推翻、已完成且能从 repo 找回、或重复冗余的旧条目——refresh 后 transcript 全丢、新会话只读这份 wip，臃肿或自相矛盾的陈旧信息会污染甚至误导新上下文。取舍线：仍可能影响后续决策或重跑的细节一律保留（这部分宁详勿略），已不再为真或已无意义的删掉；只记 repo 找不回来的东西。写完执行 touch .conductor/branches/$B/refresh.ok 然后停，不要做其他事。"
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

## Step 2 — Retire the old pane + clear stale binding (KEEP wip.md!)

Gracefully close the old session. **Unlike `/conductor-cc:cd-merge`, do NOT delete `wip.md`** —
the respawn reads it. Drop the retired session's binding so the fresh session re-binds cleanly.

```bash
B="$ARGUMENTS"; D=".conductor/branches/$B"; R="${CLAUDE_PLUGIN_ROOT}"
# Bug-B guard: remove the retired session's binding file so the respawn's SessionStart
# auto-bind (CD_BRANCH) cleanly re-points bound_session_id to the NEW session id.
old_sid="$(jq -r --arg b "$B" '.branches[$b].bound_session_id // empty' .conductor/registry.json 2>/dev/null || true)"
[ -n "$old_sid" ] && rm -f ".conductor/bindings/$old_sid.json"
# Reset stop-nudge bookkeeping (references the OLD transcript) + sentinel. KEEP wip.md + brief.md.
rm -f "$D/.wip-checkpoint" "$D/.wip-nudge-ts" "$D/refresh.ok"
# Gracefully retire the pane.
P="$(bash "$R/scripts/cd-tmux.sh" find-pane "$B")"
pid="${P%%|*}"; cmd="${P##*|}"
if [ -z "$pid" ]; then
  echo "no pane titled $B — nothing to retire (will spawn fresh)"
elif [ "$cmd" != "claude" ] && [ "$cmd" != "node" ]; then
  echo "pane $pid ($B) runs '$cmd', not a claude session — leaving it (no kill)"
else
  tmux send-keys -t "$pid" "/exit"; sleep 0.3; tmux send-keys -t "$pid" Enter
  i=0; gone=""
  while [ "$i" -lt 6 ]; do
    sleep 1
    c="$(tmux display-message -p -t "$pid" '#{pane_current_command}' 2>/dev/null)" || { gone=1; break; }
    [ "$c" = "claude" ] || [ "$c" = "node" ] || break
    i=$((i+1))
  done
  [ -z "$gone" ] && tmux kill-pane -t "$pid" 2>/dev/null
  echo "retired old pane for $B"
fi
```

## Step 3 — Respawn fresh+wip

Spawn a new pane beside the master; SessionStart injects `brief.md` + the just-updated
`wip.md` and auto-binds via `CD_BRANCH`, **dropping the old transcript**. Layout via the shared
script (its failure must NOT block the spawn, so it is a separate statement, not `&&`-chained).
**Off-tmux:** open a new tab, run `claude`, then `/conductor-cc:cd-bind $ARGUMENTS`.

```bash
B="$ARGUMENTS"; R="${CLAUDE_PLUGIN_ROOT}"
if [ -n "$TMUX" ]; then
  NP=$(tmux split-window -t "$TMUX_PANE" -PF '#{pane_id}' -c "$PWD") && \
  tmux select-pane -t "$NP" -T "$B" && \
  NUM=$(printf '%s' "$B" | tr -dc 0-9) && \
  COL=$(echo "117 150 215 183 210 222 109 147" | cut -d' ' -f$(( (10#${NUM:-0} % 8) + 1 ))) && \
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
