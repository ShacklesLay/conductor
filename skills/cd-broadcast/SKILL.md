---
name: cd-broadcast
description: "Push a one-way instruction into branch sessions running in tmux panes (no reply returns to master). Master only."
---

<!-- AUTO-GENERATED from commands-src/cd-broadcast.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — list active branches + live tmux panes** (your candidate targets). Run and
read the output:

```bash
echo "--- active branches (registry) ---"; jq -r '.branches | to_entries[] | select(.value.status=="active") | "\(.key)  \(.value.title // "")"' .conductor/registry.json 2>/dev/null || echo "(no registry — run /conductor-cc:cd-init)"
echo "--- tmux panes (session-wide) ---"; if [ -n "$TMUX" ]; then tmux list-panes -s -F '#{pane_id}  branch=#{@cd_branch}  title=#{pane_title}  (#{pane_current_command})'; else echo "NOT in tmux — broadcast unavailable; relay through the user instead"; fi
```

Request: `$ARGUMENTS`

This is a **one-way** channel by design: the message lands as typed input in each branch
session; replies stay in the branch and never flow back here (that isolation is the point).
Confirm outcomes through files (e.g. completion-reports appearing), not through replies.

Do this:

1. Resolve targets: the explicitly listed `CD-NNN` ids, or every `active` branch for
   `--all-active`. A target is sendable only if `find-pane` resolves a live pane. It matches the
   stable `@cd_branch` pane option first (required for Codex, whose title is generic) and legacy
   branch-bearing titles second. To resolve a branch id to its pane id, use
   `bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-broadcast/scripts/cd-tmux.sh" find-pane CD-NNN` — it prints
   `<pane-id>|<pane_current_command>`. **Do NOT hand-roll an `awk '$2==…'` matcher** in this
   command body — slash-command `$1/$2` substitution clobbers awk field refs.
2. **Safety check each pane before sending** — only send if it is actually running an agent
   session (`pane_current_command` is `claude`, `node`, or `codex`). If it shows a bare shell
   (`bash`/`zsh`), the branch exited: sending would execute the text **as a shell command** —
   skip it and report instead.
3. Send to each target **by pane id** (from `find-pane`), never by index or the active pane.
   Do ALL targets in **ONE Bash call** (every extra tool call round-trips the whole master
   context). Use `inject-message`; it sends literal text, delays, sends the first Enter,
   captures the pane, then **always sends a second bare Enter and captures again**. Codex can
   absorb the first Enter as a pasted newline; the mandatory second Enter is a no-op when the
   composer is already empty:

   ```bash
   MSG="<message>" && for P in <pane-id> <pane-id> …; do
     bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-broadcast/scripts/cd-tmux.sh" inject-message "$P" "$MSG"
   done
   ```

   Read each final capture. If a message still sits in the composer after the mandatory second
   Enter, do not claim success: send another bare Enter, capture again, and report the anomaly.
   If the branch is mid-turn, the submitted text queues until it can be processed — that is fine.
4. Report per target: sent / skipped (no pane) / skipped (not an agent session). Suggest a
   file-level check the user can run later to verify compliance (e.g.
   `ls .conductor/branches/*/completion-report.md`).

Typical uses: "请把当前进展落盘到 completion-report 并 commit（WIP 也要 commit）" before a
restart; "master snapshot 已更新，你的 brief 可能过时，继续前先重读" after a merge. Do NOT use
this to do a branch's work from the master, and never broadcast secrets — the text is plainly
visible in every target pane.
