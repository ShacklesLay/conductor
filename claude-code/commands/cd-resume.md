---
description: Rebuild a parked Conductor workspace — respawn branch panes, restoring context from resumable transcripts or wip files. Run in the new master after /conductor-cc:cd-init.
allowed-tools: ["Bash", "Read", "Edit"]
---

Parked manifest + identity check:
!`cat .conductor/parked.md 2>/dev/null || echo "No .conductor/parked.md — nothing is parked."; echo "---"; echo "registry master sid: $(jq -r '.master.session_id // "-"' .conductor/registry.json 2>/dev/null)"; echo "this session sid:    ${CLAUDE_SESSION_ID}"`

0. If the two sids above differ, run `/conductor-cc:cd-init` first (the account switch gave
   this session a new id; init re-adopts the registry as master).

1. For each branch in the manifest, pick the resume mode:
   - **Transcript resume** — same `CLAUDE_CONFIG_DIR` as before (e.g. the switch was
     `/login`): the old session transcript still exists, so the branch revives with its full
     conversational context. Spawn command: `claude --resume <old_sid>`
   - **Fresh + wip** — different config dir (transcripts gone): spawn a new session; its
     SessionStart injects the brief **and the branch's wip.md**, so it knows where it left
     off. Spawn command: `CD_BRANCH='CD-NNN' claude '你被恢复了：根据注入的 brief 和 wip 简述你将从哪继续，然后等待用户。'`
   - Unsure which? Just try transcript resume — a missing transcript fails fast; fall back
     to fresh + wip.

2. Spawn one pane per parked branch (this is `/conductor-cc:cd-enter`'s block with the spawn
   command substituted — run once per branch):

   ```bash
   B="CD-NNN" && \
   NP=$(tmux split-window -t "$TMUX_PANE" -PF '#{pane_id}' -c "<project-root>") && \
   tmux select-pane -t "$NP" -T "$B" && \
   N=$(printf '%s' "$B" | tr -dc 0-9) && \
   C=$(echo "117 150 215 183 210 222 109 147" | cut -d' ' -f$(( (10#${N:-0} % 8) + 1 ))) && \
   tmux select-pane -t "$NP" -P "fg=colour$C" && \
   tmux set -w -t "$NP" pane-border-status top && \
   tmux select-layout -t "$TMUX_PANE" even-horizontal && \
   tmux send-keys -t "$NP" "<SPAWN COMMAND from step 1>" Enter
   ```

3. Confirm with the user that every pane greeted with the right identity and resumed state,
   then archive the manifest: `mv .conductor/parked.md .conductor/snapshots/parked-<date>.md`.
   Branches resumed fresh should delete their wip.md once its content is reflected in their
   ongoing work (it otherwise reinjects forever on every restart).
