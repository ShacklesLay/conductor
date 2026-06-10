---
description: Start (or jump to) a branch in its own session — auto-opens a tmux pane beside the master when available.
argument-hint: "<branch-id>"
allowed-tools: ["Read", "Bash"]
---

Brief for `$ARGUMENTS` (this is exactly what the branch session will receive):
!`cat ".conductor/branches/$ARGUMENTS/brief.md" 2>/dev/null || echo "No brief for $ARGUMENTS — run /conductor-cc:cd-branch first."`

Environment (decides automatic vs manual start):
!`echo "project-root: $PWD"; if [ -n "$TMUX" ]; then P="$(tmux list-panes -s -F '#{pane_id} #{pane_title}' | awk -v t="$ARGUMENTS" '$2==t{print $1; exit}')"; if [ -n "$P" ]; then echo "tmux: pane $P is already titled '$ARGUMENTS' — focus it, don't respawn"; else echo "tmux: available, no pane titled '$ARGUMENTS' yet — spawn it"; fi; else echo "tmux: NOT available — give the user the manual steps"; fi`

A branch is a **separate session the user drives directly** — the master never sees its
working history, only its final completion report. Do not do the branch's work here.

**If tmux is available** (per Environment above), open the branch session yourself:

- Pane already exists → just focus it:

  ```bash
  tmux select-window -t "$(tmux display-message -p -t '<pane-id>' '#{window_id}')" && tmux select-pane -t '<pane-id>'
  ```

- Otherwise spawn it as a **new pane in the master's own window** (one Bash call). Branches
  live as sibling panes beside the master, side by side:

  ```bash
  NP=$(tmux split-window -t "$TMUX_PANE" -PF '#{pane_id}' -c "<project-root from Environment>") && \
  tmux select-pane -t "$NP" -T "$ARGUMENTS" && \
  N=$(printf '%s' "$ARGUMENTS" | tr -dc 0-9) && \
  C=$(echo "117 150 215 183 210 222 109 147" | cut -d' ' -f$(( (10#${N:-0} % 8) + 1 ))) && \
  tmux select-pane -t "$NP" -P "fg=colour$C" && \
  tmux set -w -t "$NP" pane-border-status top && \
  tmux select-layout -t "$TMUX_PANE" even-horizontal && \
  tmux send-keys -t "$NP" "CD_BRANCH='$ARGUMENTS' claude 'Greet in the working language of the user: state which branch you are, summarize your brief in 2-3 sentences, then wait.'" Enter
  ```

  Notes:
  - **Anchor on `$TMUX_PANE`** (this session's own pane), never the active pane — a bare
    `split-window` would split whatever the user happens to be looking at.
  - `CD_BRANCH=<id>` makes the SessionStart hook **auto-bind** the new session: it injects the
    brief (invisibly — SessionStart context does not render in the UI) and **renames the
    session to the branch's stable title**. The initial prompt makes the branch introduce
    itself, so the user gets visible confirmation the binding worked. If that intro does NOT
    mention `$ARGUMENTS`, the auto-bind failed — type `/conductor-cc:cd-bind $ARGUMENTS` there.
  - The new pane takes focus (deliberate — the user asked to *enter* the branch); the master
    keeps running beside it.
  - The pane is **titled with the branch id** and `pane-border-status top` makes the title
    visible as the pane's border label — `/conductor-cc:cd-broadcast` and the exists-check
    above both target panes by title, so don't retitle it.
  - Each branch pane gets a **deterministic accent color** (default-fg tint via
    `select-pane -P`, derived from the branch number) — CD-001 is the same color across
    respawns and restarts, so color works as the branch's visual identity. The master pane
    stays default-colored: uncolored = the clean control room.
  - The default layout is **full-height side-by-side columns** (`even-horizontal`, applied on
    every spawn — the Agent Teams look). If columns get too narrow (many panes on a small
    screen), switch to a grid: `tmux select-layout -t "$TMUX_PANE" tiled`
  - If the branch needs **file isolation** (it overlaps an in-flight branch's files), create a
    `git worktree` first, use the worktree path for `-c`, and symlink the registry in so hooks
    still resolve the role: `ln -s <project-root>/.conductor <worktree>/.conductor`.

**Without tmux**, tell the user:

1. Open a new terminal tab/window in this project directory and run `claude`.
2. In that new session, run: `/conductor-cc:cd-bind $ARGUMENTS`
   - This binds the session to `$ARGUMENTS`; its SessionStart will then inject **only** the brief above, and the read-firewall will not apply (a branch is allowed to be dirty).

Either way: the work happens there, interactively. When the user confirms it's done, they run
`/conductor-cc:cd-complete` in the branch session, then `/conductor-cc:cd-merge $ARGUMENTS`
back here in the master.
