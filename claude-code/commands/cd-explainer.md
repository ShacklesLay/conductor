---
description: Open (or jump to) the fixed explainer sidecar CD-E01 — the dirty-questions session whose output never merges into the master. One per project.
allowed-tools: ["Bash", "Read"]
---

Environment:
!`echo "project-root: $PWD"; if [ -n "$TMUX" ]; then P="$(tmux list-panes -s -F '#{pane_id}|#{pane_title}' | awk -F'|' 'index($2,"CD-E01"){print $1; exit}')"; if [ -n "$P" ]; then echo "tmux: pane $P is already CD-E01 — wipe it fresh (/clear) and focus, don't respawn"; else echo "tmux: available, no CD-E01 pane yet — spawn it"; fi; else echo "tmux: NOT available — give the user the manual steps"; fi`

The explainer is the project's **one fixed sidecar** for questions, tutorials, and long
explanations: context-rich, deliberately dirty, **non-authoritative — its output never merges
into the master by default**, and it gets no Trellis task and no completion report. Use one
per project; do not create CD-E02. **"One" constrains its identity, not its lifetime: every
summon hands the user a blank slate.** Its knowledge source is the on-disk `.conductor` state
(read on demand), not its own chat history — accumulated Q&A junk is exactly the disposable
content this role exists to absorb. To continue an ongoing discussion, the user just keeps
typing in the pane; re-running this command means "new question".

**If tmux is available**:

- Pane already exists (and `pane_current_command` is claude/node — skip a bare shell) →
  wipe it to a blank slate and focus it:

  ```bash
  tmux send-keys -t '<pane-id>' "/clear" Enter && \
  tmux select-window -t "$(tmux display-message -p -t '<pane-id>' '#{window_id}')" && \
  tmux select-pane -t '<pane-id>'
  ```

  `/clear` gives the session a new id, which orphans the old binding — but the
  `CD_ROLE=explainer` env var still lives in that claude process, so SessionStart
  **auto-rebinds** it: the pane comes back as a fresh CD-E01. (Old `bindings/*.json` are
  tiny gitignored leftovers — harmless.)

- Otherwise spawn it (one Bash call; gray accent = the non-authoritative side channel):

  ```bash
  # Adaptive layout (same body as /conductor-cc:cd-enter): >4 panes → two-row (master + this
  # CD-E01 explainer on top, branches evened below); ≤4 → classic even-horizontal columns.
  cd_relayout() {  # $1 = master/control-room pane ("$TMUX_PANE")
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
  tmux select-pane -t "$NP" -T "CD-E01" && \
  tmux select-pane -t "$NP" -P "fg=colour245" && \
  tmux set -w -t "$NP" pane-border-status top && \
  cd_relayout "$TMUX_PANE" && \
  tmux send-keys -t "$NP" "CD_ROLE=explainer claude 'Greet in the working language of the user: state your role and its boundaries, then wait for questions.'" Enter
  ```

  `CD_ROLE=explainer` makes the SessionStart hook auto-bind the session as the explainer
  (no brief needed) and rename it to `[CD-E01][sidecar][explainer] Dirty questions`.

**Without tmux**, tell the user: open a new terminal in this project and run
`CD_ROLE=explainer claude`.

Notes:
- The explainer may read across `.conductor/` state to answer (label source authority when it
  matters: snapshot/today-view = confirmed, briefs = intended, reports = reviewed, raw branch
  history = unconfirmed).
- It is disposable by design: `/conductor-cc:cd-park` does not include it (nothing to merge,
  nothing to lose). If a tutorial-grade answer turns out to matter for the project, the USER
  carries it to the master as a proposed decision — the explainer never pushes.
