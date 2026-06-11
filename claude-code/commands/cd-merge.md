---
description: Merge an approved branch completion-report into the master snapshot (master only).
argument-hint: "<branch-id>"
allowed-tools: ["Bash", "Read", "Edit", "Task"]
---

Merge lock set, and the completion report below is the ONLY input you may use:
!`B="$ARGUMENTS"; D=".conductor"; if [ ! -f "$D/branches/$B/completion-report.md" ]; then echo "MISSING REPORT for $B — the branch must run /conductor-cc:cd-complete first."; else printf '%s' "$B" > "$D/.merge-lock"; echo "merge-lock set for $B"; echo "=== completion-report.md ($B) ==="; cat "$D/branches/$B/completion-report.md"; fi; true`

Steps (do not read the branch's working history or files — only the report above):
1. **Verify first.** Launch the `cd-merge-verify` subagent (Task tool, `subagent_type: cd-merge-verify`) with the branch id `$ARGUMENTS`, the brief path `.conductor/branches/$ARGUMENTS/brief.md`, and the report path `.conductor/branches/$ARGUMENTS/completion-report.md`. It returns APPROVE/REJECT and, on APPROVE, writes the `.conductor/branches/$ARGUMENTS/report.approved` sentinel.
2. **If REJECTED:** do not merge. Summarize what's missing for the user, remove the lock (`rm -f .conductor/.merge-lock`), and stop.
3. **If APPROVED:** append the report's **Suggested Merge Note** to `.conductor/master-snapshot.md` (compress further and normalize terminology). The merge-gate hook allows this edit only because `report.approved` now exists. Surface any **Proposed Global Decisions** to the user for explicit confirmation before treating them as binding.
4. Editing the snapshot auto-flips the branch to `merged` and clears the lock. Confirm the Today View with `/conductor-cc:cd-status`.
5. **Retire the merged branch (graceful; tmux pane cleanup is a no-op off-tmux).** The branch is
   now folded in, so close its orphan session/pane and clear its park signals. Run as ONE Bash call:

   ```bash
   B="$ARGUMENTS"
   # Clear park signals regardless of tmux: a merged fresh+wip branch must not reinject its
   # brief/wip on the next /conductor-cc:cd-resume.
   rm -f ".conductor/branches/$B/wip.md" ".conductor/branches/$B/parked.ok"
   # Gracefully retire the pane (tmux only). Same pane-by-title + claude/node guard as
   # /conductor-cc:cd-broadcast — never target a pane by index, never touch a bare shell.
   if [ -n "$TMUX" ]; then
     # Match the branch pane by title: exact "CD-NNN" (just-spawned) OR decorated "[CD-NNN]…"
     # (claude rewrites the pane title to the conductor form once it is running).
     line=$(tmux list-panes -s -F '#{pane_id}|#{pane_title}|#{pane_current_command}' 2>/dev/null \
       | awk -F'|' -v b="$B" '$2==b || index($2,"["b"]"){print; exit}')
     pid=${line%%|*}; cmd=${line##*|}
     if [ -z "$pid" ]; then
       echo "no pane titled $B — nothing to retire"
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
       [ -n "$pid" ] && tmux kill-pane -t "$pid" 2>/dev/null && echo "retired pane for $B"
     fi
   fi
   ```

   Skip silently when off-tmux, the pane is gone, or it shows a bare shell (the branch already
   exited — sending keys there would run as shell commands). If claude is genuinely mid-turn it
   won't drop to a shell within the window and the pane is force-closed after ~6s — acceptable
   since the report is already merged (the transcript is persisted continuously regardless).

Explainer-sidecar reports never merge by default.
