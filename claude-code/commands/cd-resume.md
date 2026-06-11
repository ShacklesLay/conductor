---
description: Rebuild a parked Conductor workspace — respawn branch panes, restoring context from resumable transcripts or wip files. Run in the new master after /conductor-cc:cd-init.
allowed-tools: ["Bash", "Read", "Edit"]
---

Parked manifest + identity check:
!`cat .conductor/parked.md 2>/dev/null || echo "No .conductor/parked.md — nothing is parked."; echo "---"; echo "registry master sid: $(jq -r '.master.session_id // "-"' .conductor/registry.json 2>/dev/null)"; echo "this session sid:    ${CLAUDE_SESSION_ID}"`

0. If the two sids above differ, run `/conductor-cc:cd-init` first (the account switch gave
   this session a new id; init re-adopts the registry as master).

1. For each branch in the manifest, pick the resume mode (cost matters — see step 1b):
   - **Transcript resume** — same `CLAUDE_CONFIG_DIR` as before (e.g. the switch was
     `/login`): the old session transcript still exists, so the branch revives with its full
     conversational context. Spawn command: `claude --resume <old_sid>`
   - **Transcript transplant** (EXPERIMENTAL) — different config dir: transcripts are plain
     account-unbound jsonl files still sitting in the OLD config dir (recorded in parked.md).
     Copy one over, then resume as above:

     ```bash
     OLD_CFG="<config dir from parked.md>" && SID="<old_sid>" && \
     SRC=$(find "$OLD_CFG/projects" -name "$SID.jsonl" 2>/dev/null | head -1) && \
     DST="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$(basename "$(dirname "$SRC")")" && \
     mkdir -p "$DST" && cp "$SRC" "$DST/" && echo "transplanted $SID"
     ```

     Then spawn with `claude --resume <old_sid>`. If the find or the resume fails, fall back
     to fresh + wip — nothing is lost.
   - **Fresh + wip** — spawn a new session; its SessionStart injects the brief **and the
     branch's wip.md**, so it knows where it left off. Spawn command:
     `CD_BRANCH='CD-NNN' claude 'Greet in the working language of the user: you have been resumed — based on the injected brief and wip, state where you will continue from, then wait.'`

1b. **Cost guidance** — resuming/transplanting reloads the branch's ENTIRE transcript into
   the NEW account's rate window; a 200K-token history is a big bite out of the quota you
   just switched to protect. Default to **fresh + wip for mechanical/implementation
   branches** (cheap, distilled context) and reserve **transplant/resume for
   discussion-heavy branches** whose conversational context is genuinely irreplaceable.
   Ask the user per branch when unclear. A wip.md whose first line says **auto-distilled
   by master** is a park-time transcript-tail distillation (lower fidelity than
   self-reported wip) — that branch is a stronger candidate for transplant/resume, and if
   revived fresh it should cross-check the wip against its brief before trusting details.

2. Spawn one pane per parked branch (this is `/conductor-cc:cd-enter`'s block with the spawn
   command substituted). Spawn ALL branches in **ONE Bash call** — repeat the block below
   per branch inside the same call, separated by `&&` (every extra tool call round-trips
   the whole master context):

   ```bash
   # Define the adaptive-layout helper ONCE (same body as /conductor-cc:cd-enter). It relayouts
   # the whole window each call; the call after the LAST branch is the one that decides the final
   # shape — >4 panes → two-row (master + CD-E01 explainer on top, branches evened below; resume
   # respawns no explainer, so it degrades to master full-width top), ≤4 → even-horizontal.
   cd_relayout() {  # $1 = master/control-room pane ("$TMUX_PANE")
     local me="$1" win exp btop ww n even
     win=$(tmux display-message -p -t "$me" '#{window_id}') || return 0
     if [ "$(tmux list-panes -t "$win" 2>/dev/null | wc -l)" -le 4 ]; then
       tmux select-layout -t "$win" even-horizontal; return 0
     fi
     tmux select-layout -t "$win" main-horizontal
     exp=$(tmux list-panes -t "$win" -F '#{pane_id}|#{pane_title}' | awk -F'|' 'index($2,"CD-E01"){print $1; exit}')  # substring: claude clobbers the bare title to "[CD-E01]…"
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
   # --- then, per parked branch (repeat this block, &&-joined, in the SAME Bash call): ---
   B="CD-NNN" && \
   NP=$(tmux split-window -t "$TMUX_PANE" -PF '#{pane_id}' -c "<project-root>") && \
   tmux select-pane -t "$NP" -T "$B" && \
   N=$(printf '%s' "$B" | tr -dc 0-9) && \
   C=$(echo "117 150 215 183 210 222 109 147" | cut -d' ' -f$(( (10#${N:-0} % 8) + 1 ))) && \
   tmux select-pane -t "$NP" -P "fg=colour$C" && \
   tmux set -w -t "$NP" pane-border-status top && \
   cd_relayout "$TMUX_PANE" && \
   tmux send-keys -t "$NP" "<SPAWN COMMAND from step 1>" Enter
   ```

3. Confirm with the user that every pane greeted with the right identity and resumed state,
   then archive the manifest and clear the park signals:
   `mv .conductor/parked.md .conductor/snapshots/parked-<date>.md && rm -f .conductor/branches/*/parked.ok`.
   Branches resumed fresh should delete their wip.md once its content is reflected in their
   ongoing work (it otherwise reinjects forever on every restart).
