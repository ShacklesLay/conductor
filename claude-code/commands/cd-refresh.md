---
description: Reset ONE branch's context — persist its wip, retire its session, respawn fresh+wip (drops the long transcript, reseeds from brief+wip). Master-only; other branches keep running.
argument-hint: "<branch-id>"
allowed-tools: ["Read", "Bash"]
---

Refresh target: `$ARGUMENTS` — reset its context by reseeding a **fresh** session from `brief.md` + `wip.md`, dropping the accumulated transcript. Run this **from the master**. Unlike `/conductor-cc:cd-park` (whole control room), this resets ONE branch while every other branch keeps running.

State of `$ARGUMENTS` right now (brief exists? pane running? wip age?):
!`B="$ARGUMENTS"; D=".conductor/branches/$B"; if [ ! -f "$D/brief.md" ]; then echo "NO brief for $B — run /conductor-cc:cd-branch first, nothing to refresh."; else echo "brief: ok"; if [ -f "$D/wip.md" ]; then echo "wip.md: present ($(wc -l < "$D/wip.md") lines, mtime $(date -r "$D/wip.md" '+%H:%M:%S' 2>/dev/null))"; else echo "wip.md: MISSING — a fresh respawn would carry ONLY the brief (no working state). Persist first."; fi; if [ -n "$TMUX" ]; then P="$(tmux list-panes -s -F '#{pane_id}|#{pane_title}|#{pane_current_command}' 2>/dev/null | awk -F'|' -v b="$B" '$2==b || index($2,"["b"]"){print $1"|"$3; exit}')"; if [ -n "$P" ]; then echo "pane: ${P%%|*} running '${P##*|}'"; else echo "pane: none titled $B (branch not currently open — respawn will use on-disk wip.md as-is, no fresh persist)"; fi; else echo "tmux: NOT available — see manual steps below"; fi; fi`

A refresh is **persist → retire → respawn fresh**. The branch keeps its `brief.md` + `wip.md`;
everything else (its long transcript) is dropped. **`wip.md` is the ONLY seed** — so force the
branch to flush its un-checkpointed state into `wip.md` BEFORE killing it. Never retire first.

## Step 1 — Persist gate (only if the branch pane is running)

Send the branch a persist-order on ITS pane only (text and Enter as two separate sends), then
wait for a `refresh.ok` sentinel. **Do NOT proceed to retire until the sentinel appears** —
killing first would lose whatever is not yet in `wip.md`.

```bash
B="$ARGUMENTS"; D=".conductor/branches/$B"
rm -f "$D/refresh.ok"   # clear any stale sentinel first
pid=$(tmux list-panes -s -F '#{pane_id}|#{pane_title}|#{pane_current_command}' 2>/dev/null \
  | awk -F'|' -v b="$B" '($2==b || index($2,"["b"]")) && ($3=="claude" || $3=="node"){print $1; exit}')
if [ -z "$pid" ]; then
  echo "no running claude pane for $B — skipping persist; respawn will use on-disk wip.md as-is"
else
  tmux send-keys -t "$pid" "Conductor refresh: 把当前所有未落盘的进展写进你的 wip.md（bullet 体、≤40 行，只记 repo 找不回来的：进行中 / 下一步 / 关键决策 / 已排除的死胡同及原因 / 与用户口头约定）。写完执行 touch .conductor/branches/$B/refresh.ok 然后停，不要做其他事。"
  sleep 0.3; tmux send-keys -t "$pid" Enter
  echo "persist-order sent to $pid; waiting up to ~120s for refresh.ok ..."
  i=0; until [ -f "$D/refresh.ok" ] || [ $i -ge 40 ]; do sleep 3; i=$((i+1)); done
  if [ ! -f "$D/refresh.ok" ]; then
    echo "ABORT: refresh.ok did not appear — the branch has not confirmed its wip is current."
    echo "Do NOT retire. Tell the user; let the branch finish updating wip.md, then re-run /conductor-cc:cd-refresh $B."
    exit 0
  fi
  echo "refresh.ok received — wip.md is current, safe to retire."
fi
```

If the block printed **ABORT**, stop here and report to the user — do not run Step 2/3.

## Step 2 — Retire the old pane (KEEP wip.md!)

Gracefully close the old session. **Unlike `/conductor-cc:cd-merge`, do NOT delete `wip.md`** —
the respawn reads it. Only clear the stop-nudge bookkeeping (it references the OLD transcript)
and the sentinel.

```bash
B="$ARGUMENTS"; D=".conductor/branches/$B"
rm -f "$D/.wip-checkpoint" "$D/.wip-nudge-ts" "$D/parked.ok" "$D/refresh.ok"   # KEEP wip.md + brief.md
if [ -n "$TMUX" ]; then
  line=$(tmux list-panes -s -F '#{pane_id}|#{pane_title}|#{pane_current_command}' 2>/dev/null \
    | awk -F'|' -v b="$B" '$2==b || index($2,"["b"]"){print; exit}')
  pid=${line%%|*}; cmd=${line##*|}
  if [ -z "$pid" ]; then
    echo "no pane titled $B — nothing to retire (will spawn fresh)"
  elif [ "$cmd" != "claude" ] && [ "$cmd" != "node" ]; then
    echo "pane $pid ($B) runs '$cmd', not a claude session — leaving it (no kill)"
  else
    # Graceful: let the session close itself first; do NOT hard-kill mid-turn and lose state.
    tmux send-keys -t "$pid" "/exit"; sleep 0.3; tmux send-keys -t "$pid" Enter
    for i in 1 2 3 4 5 6; do          # wait up to ~6s for claude to drop back to a shell
      sleep 1
      c=$(tmux display-message -p -t "$pid" '#{pane_current_command}' 2>/dev/null) || { pid=""; break; }
      [ "$c" = "claude" ] || [ "$c" = "node" ] || break
    done
    [ -n "$pid" ] && tmux kill-pane -t "$pid" 2>/dev/null && echo "retired old pane for $B"
  fi
fi
```

## Step 3 — Respawn fresh+wip

Spawn a new pane beside the master; SessionStart injects `brief.md` + the just-updated
`wip.md`, **zero old transcript**. Same spawn block as `/conductor-cc:cd-enter` (anchor on
`$TMUX_PANE`, adaptive layout). **Off-tmux:** tell the user to open a new tab, run `claude`,
then `/conductor-cc:cd-bind $ARGUMENTS` (its SessionStart injects brief + wip).

```bash
cd_relayout() {  # $1 = master pane ("$TMUX_PANE"); identical body to cd-enter / cd-resume
  local me="$1" win exp btop ww n even
  win=$(tmux display-message -p -t "$me" '#{window_id}') || return 0
  if [ "$(tmux list-panes -t "$win" 2>/dev/null | wc -l)" -le 4 ]; then
    tmux select-layout -t "$win" even-horizontal; return 0
  fi
  tmux select-layout -t "$win" main-horizontal
  exp=$(tmux list-panes -t "$win" -F '#{pane_id}|#{pane_title}' | awk -F'|' 'index($2,"CD-E01"){print $1; exit}')
  if [ -n "$exp" ] && [ "$exp" != "$me" ]; then
    tmux join-pane -h -s "$exp" -t "$me"
    btop=$(tmux list-panes -t "$win" -F '#{pane_top}' | sort -n | tail -1)
    set -- $(tmux list-panes -t "$win" -F '#{pane_top} #{pane_id}' | awk -v b="$btop" '$1==b{print $2}')
    n=$#; ww=$(tmux display-message -p -t "$win" '#{window_width}')
    if [ "$n" -gt 1 ]; then
      even=$(( (ww - (n - 1)) / n ))
      while [ "$#" -gt 1 ]; do tmux resize-pane -t "$1" -x "$even"; shift; done
    fi
  fi
  return 0
}
if [ -n "$TMUX" ]; then
  NP=$(tmux split-window -t "$TMUX_PANE" -PF '#{pane_id}' -c "$PWD") && \
  tmux select-pane -t "$NP" -T "$ARGUMENTS" && \
  N=$(printf '%s' "$ARGUMENTS" | tr -dc 0-9) && \
  C=$(echo "117 150 215 183 210 222 109 147" | cut -d' ' -f$(( (10#${N:-0} % 8) + 1 ))) && \
  tmux select-pane -t "$NP" -P "fg=colour$C" && \
  tmux set -w -t "$NP" pane-border-status top && \
  cd_relayout "$TMUX_PANE" && \
  tmux send-keys -t "$NP" "CD_BRANCH='$ARGUMENTS' claude 'Greet in the working language of the user: you have been refreshed (a fresh session) — based on the injected brief and wip, state in 2-3 sentences where you will continue from, then wait.'" Enter
else
  echo "off-tmux: open a new tab, run 'claude', then /conductor-cc:cd-bind $ARGUMENTS"
fi
```

Confirm with the user that the new pane greeted as `$ARGUMENTS` and restated its continuation
point from brief + wip. The branch now runs with a clean context seeded only by its durable
state — the refresh is complete.
