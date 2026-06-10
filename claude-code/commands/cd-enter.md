---
description: Start (or jump to) a branch in its own session — auto-opens a tmux window when available.
argument-hint: "<branch-id>"
allowed-tools: ["Read", "Bash"]
---

Brief for `$ARGUMENTS` (this is exactly what the branch session will receive):
!`cat ".conductor/branches/$ARGUMENTS/brief.md" 2>/dev/null || echo "No brief for $ARGUMENTS — run /cd-branch first."`

Environment (decides automatic vs manual start):
!`echo "project-root: $PWD"; if [ -n "$TMUX" ]; then if tmux list-windows -F '#{window_name}' 2>/dev/null | grep -qx "$ARGUMENTS"; then echo "tmux: window '$ARGUMENTS' ALREADY EXISTS — switch to it, don't respawn"; else echo "tmux: available, no window named '$ARGUMENTS' yet — spawn it"; fi; else echo "tmux: NOT available — give the user the manual steps"; fi`

A branch is a **separate session the user drives directly** — the master never sees its
working history, only its final completion report. Do not do the branch's work here.

**If tmux is available** (per Environment above), open the branch session yourself:

- Window already exists → just switch: `tmux select-window -t "=$ARGUMENTS"`
- Otherwise spawn a new window named after the branch, rooted at the project root, with
  claude auto-running the bind (one Bash call):

  ```bash
  tmux new-window -n "$ARGUMENTS" -c "<project-root from Environment>" && \
  tmux send-keys -t "=$ARGUMENTS" "claude '/cd-bind $ARGUMENTS'" Enter
  ```

  Notes:
  - No `-d`: the client deliberately follows into the new window — the user asked to *enter*
    the branch. This master session keeps running; the user returns with `tmux last-window`.
  - Target windows by exact name (`-t "=$ARGUMENTS"`), never by index or the active window.
  - If the branch needs **file isolation** (it overlaps an in-flight branch's files), create a
    `git worktree` first, use the worktree path for `-c`, and symlink the registry in so hooks
    still resolve the role: `ln -s <project-root>/.conductor <worktree>/.conductor`.

**Without tmux**, tell the user:

1. Open a new terminal tab/window in this project directory and run `claude`.
2. In that new session, run: `/cd-bind $ARGUMENTS`
   - This binds the session to `$ARGUMENTS`; its SessionStart will then inject **only** the brief above, and the read-firewall will not apply (a branch is allowed to be dirty).

Either way: the work happens there, interactively. When the user confirms it's done, they run
`/cd-complete` in the branch session, then `/cd-merge $ARGUMENTS` back here in the master.
