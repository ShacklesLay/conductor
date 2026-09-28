---
description: "Push a one-way instruction into branch sessions running in tmux panes (no reply returns to master). Master only."
argument-hint: "\"<message>\" [CD-001 CD-002 … | --all-active]"
allowed-tools: ["Bash", "Read"]
---

<!-- AUTO-GENERATED from commands-src/cd-broadcast.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

Active branches and live tmux panes (your candidate targets):
!`echo "--- active branches (registry) ---"; jq -r '.branches | to_entries[] | select(.value.status=="active") | "\(.key)  \(.value.title // "")"' .conductor/registry.json 2>/dev/null || echo "(no registry — run /conductor-cc:cd-init)"; echo "--- tmux panes (session-wide) ---"; if [ -n "$TMUX" ]; then tmux list-panes -s -F '#{pane_id}  branch=#{@cd_branch}  conductor=#{@cd_conductor}  title=#{pane_title}  (#{pane_current_command})'; else echo "NOT in tmux — broadcast unavailable; relay through the user instead"; fi`

Request: `$ARGUMENTS`

This is a **one-way** channel by design: the message lands as typed input in each branch
session; replies stay in the branch and never flow back here (that isolation is the point).
Confirm outcomes through files (e.g. completion-reports appearing), not through replies.

Do this:

1. Resolve targets: the explicitly listed `CD-NNN` ids, or every `active` branch for
   `--all-active`. Resolution, the liveness check and the delivery check all live in `deliver`,
   which takes a **branch id — never a pane id**. Underneath it still matches the stable
   `@cd_branch` pane option first (required for Codex, whose title is generic) and legacy
   branch-bearing titles second, via `find-pane`. **Do NOT hand-roll an `awk '$2==…'` matcher**
   in this command body — slash-command `$1/$2` substitution clobbers awk field refs.
2. Send to each target with `deliver`, ALL targets in **ONE Bash call** (every extra tool call
   round-trips the whole master context). `deliver` refuses a pane that is not running an agent
   (a branch that exited leaves its `@cd_branch` stamp on a bare shell pane, where sending would
   execute the text **as a shell command**), refuses a pane that is not sitting at an empty
   composer (a dialog is open, or someone left half-typed text there), then injects via
   `inject-message` — literal text, delay, first Enter, capture, **mandatory second bare Enter**,
   capture — and reads the target's screen back, retrying bare Enters until the composer clears.

   ⚠ Build `MSG` with a **quoted heredoc**, never `MSG="<message>"`. Inside double quotes the
   shell runs anything in backticks and expands anything after `$` before `deliver` sees it, so a
   message mentioning `` `git status` `` arrives hollowed out — and the delivery check then
   confirms the mangled text as delivered. The closing delimiter must sit at the very start of
   its line (drop this snippet's indentation when you run it).

   ```bash
   MSG="$(cat <<'CD_MSG'
   <the message text, verbatim — backticks, $, quotes are all safe here>
   CD_MSG
   )"
   for B in CD-AAA CD-BBB …; do
     bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" deliver "$B" "$MSG"; printf '%s rc=%s\n' "$B" "$?"
   done
   ```

   If a branch is mid-turn, the submitted text queues in its TUI until it can be processed —
   that is a delivered message, and `deliver` returns 0 for it.
3. **Report per target strictly from the exit code**: `rc=0` printed `DELIVERED` and is the only
   thing you may call sent; every non-zero rc printed a `NOT-DELIVERED <id>: <reason>` line —
   quote that reason (3 = no pane, 4 = branch exited, 5 = stuck in composer, 6 = unverifiable,
   7 = target not at an empty composer, nothing sent).
   **A partially-failed broadcast is not a successful broadcast** — never summarise a mixed batch
   as done. Then suggest a file-level check the user can run later to verify compliance (e.g.
   `ls .conductor/branches/*/completion-report.md`).

Typical uses: "请把当前进展落盘到 completion-report 并 commit（WIP 也要 commit）" before a
restart; "master snapshot 已更新，你的 brief 可能过时，继续前先重读" after a merge. Do NOT use
this to do a branch's work from the master, and never broadcast secrets — the text is plainly
visible in every target pane.
