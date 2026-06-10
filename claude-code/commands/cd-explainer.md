---
description: Open (or jump to) the fixed explainer sidecar CD-E01 — the dirty-questions session whose output never merges into the master. One per project.
allowed-tools: ["Bash", "Read"]
---

Environment:
!`echo "project-root: $PWD"; if [ -n "$TMUX" ]; then P="$(tmux list-panes -s -F '#{pane_id} #{pane_title}' | awk '$2=="CD-E01"{print $1; exit}')"; if [ -n "$P" ]; then echo "tmux: pane $P is already CD-E01 — focus it, don't respawn"; else echo "tmux: available, no CD-E01 pane yet — spawn it"; fi; else echo "tmux: NOT available — give the user the manual steps"; fi`

The explainer is the project's **one fixed sidecar** for questions, tutorials, and long
explanations: context-rich, deliberately dirty, **non-authoritative — its output never merges
into the master by default**, and it gets no Trellis task and no completion report. Use one
per project; do not create CD-E02.

**If tmux is available**:

- Pane already exists → focus it:

  ```bash
  tmux select-window -t "$(tmux display-message -p -t '<pane-id>' '#{window_id}')" && tmux select-pane -t '<pane-id>'
  ```

- Otherwise spawn it (one Bash call; gray accent = the non-authoritative side channel):

  ```bash
  NP=$(tmux split-window -t "$TMUX_PANE" -PF '#{pane_id}' -c "<project-root from Environment>") && \
  tmux select-pane -t "$NP" -T "CD-E01" && \
  tmux select-pane -t "$NP" -P "fg=colour245" && \
  tmux set -w -t "$NP" pane-border-status top && \
  tmux select-layout -t "$TMUX_PANE" even-horizontal && \
  tmux send-keys -t "$NP" "CD_ROLE=explainer claude '自报家门：你是哪个角色、你的边界是什么，然后等用户提问。'" Enter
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
