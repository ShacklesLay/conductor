---
description: Start (or jump to) a branch in its own session — auto-opens a tmux pane beside the master when available.
argument-hint: "<branch-id>"
allowed-tools: ["Read", "Bash"]
---

Brief for `$ARGUMENTS` (this is exactly what the branch session will receive):
!`cat ".conductor/branches/$ARGUMENTS/brief.md" 2>/dev/null || echo "No brief for $ARGUMENTS — run /conductor-cc:cd-branch first."`

Environment (decides automatic vs manual start):
!`echo "project-root: $PWD"; if [ -n "$TMUX" ]; then P="$(tmux list-panes -s -F '#{pane_id}|#{pane_title}' | awk -F'|' -v b="$ARGUMENTS" '$2==b || index($2,"["b"]"){print $1; exit}')"; if [ -n "$P" ]; then echo "tmux: pane $P is already titled '$ARGUMENTS' — focus it, don't respawn"; else echo "tmux: available, no pane titled '$ARGUMENTS' yet — spawn it"; fi; else echo "tmux: NOT available — give the user the manual steps"; fi`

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
  # Adaptive layout (see Notes): >4 panes in the window → two-row (low-traffic master + CD-E01
  # explainer on top, branch panes evened across the bottom); ≤4 → classic even-horizontal cols.
  cd_relayout() {  # $1 = master/control-room pane ("$TMUX_PANE"). Identical body in cd-resume/cd-explainer.
    local me="$1" win exp btop ww n even
    win=$(tmux display-message -p -t "$me" '#{window_id}') || return 0
    if [ "$(tmux list-panes -t "$win" 2>/dev/null | wc -l)" -le 4 ]; then
      tmux select-layout -t "$win" even-horizontal; return 0
    fi
    tmux select-layout -t "$win" main-horizontal            # master (lowest index) → full-width top row
    exp=$(tmux list-panes -t "$win" -F '#{pane_id}|#{pane_title}' | awk -F'|' 'index($2,"CD-E01"){print $1; exit}')  # substring: claude clobbers the bare title to "[CD-E01]…"
    if [ -n "$exp" ] && [ "$exp" != "$me" ]; then
      tmux join-pane -h -s "$exp" -t "$me"                  # explainer beside master → top row = master | CD-E01
      btop=$(tmux list-panes -t "$win" -F '#{pane_top}' | sort -n | tail -1)   # bottom row = largest pane_top
      set -- $(tmux list-panes -t "$win" -F '#{pane_top} #{pane_id}' | awk -v b="$btop" '$1==b{print $2}')
      n=$#; ww=$(tmux display-message -p -t "$win" '#{window_width}')
      if [ "$n" -gt 1 ]; then
        even=$(( (ww - (n - 1)) / n ))
        while [ "$#" -gt 1 ]; do tmux resize-pane -t "$1" -x "$even"; shift; done   # last pane absorbs remainder
      fi
    fi
    return 0
  }
  NP=$(tmux split-window -t "$TMUX_PANE" -PF '#{pane_id}' -c "<project-root from Environment>") && \
  tmux select-pane -t "$NP" -T "$ARGUMENTS" && \
  N=$(printf '%s' "$ARGUMENTS" | tr -dc 0-9) && \
  C=$(echo "117 150 215 183 210 222 109 147" | cut -d' ' -f$(( (10#${N:-0} % 8) + 1 ))) && \
  tmux select-pane -t "$NP" -P "fg=colour$C" && \
  tmux set -w -t "$NP" pane-border-status top && \
  cd_relayout "$TMUX_PANE" && \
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
    above both target panes by title, so don't retitle it manually. (claude itself rewrites
    the title to a decorated `… [CD-NNN][…] …` form once running; the matchers accept both
    the bare id and that decorated form, but a manual title without the id breaks targeting.)
  - Each branch pane gets a **deterministic accent color** (default-fg tint via
    `select-pane -P`, derived from the branch number) — CD-001 is the same color across
    respawns and restarts, so color works as the branch's visual identity. The master pane
    stays default-colored: uncolored = the clean control room.
  - **Layout adapts to pane count** (`cd_relayout`, applied on every spawn). With **≤4 panes** it's
    the classic full-height side-by-side columns (`even-horizontal`, the Agent Teams look). Once the
    window holds **>4 panes** (≈ master + >3 branches, the `CD-E01` explainer counted if present) it
    flips to a **two-row** layout: the low-traffic **master control room + explainer on the top row**,
    all task branches evened across the bottom row. Read a single pane's detail with a temporary zoom
    (`tmux resize-pane -Z`), not by widening. To force a grid instead: `tmux select-layout -t "$TMUX_PANE" tiled`.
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
