---
description: One-way pointer heads-up to a LIVE branch/master session (no reply, no queue, pointer only). Any session may send.
argument-hint: "<CD-NNN>[,CD-MMM…] \"<pointer msg>\"  |  --to CD-B,CD-C \"<msg>\"  [--ref <hash>|--path <p>]"
allowed-tools: ["Bash", "Read"]
---

Self id + candidate targets + repo root (for pointer resolution):
!`echo "self: ${CD_BRANCH:-master}"; echo "--- active branches (registry) ---"; jq -r '.branches | to_entries[] | select(.value.status=="active") | "\(.key)  \(.value.title // "")"' .conductor/registry.json 2>/dev/null || echo "(no registry — run /conductor-cc:cd-init)"; echo "--- tmux panes (session-wide) ---"; if [ -n "$TMUX" ]; then tmux list-panes -s -F '#{pane_id}  #{pane_title}  (#{pane_current_command})'; else echo "NOT in tmux — notify unavailable (target must be a live pane)"; fi; echo "--- repo root ---"; git rev-parse --show-toplevel 2>/dev/null || echo "(not a git repo)"`

Request: `$ARGUMENTS`

**cd-notify is a LIVE-ONLY, ONE-WAY, POINTER-ONLY heads-up.** It tells a *running* peer session
“go read this durable thing”; it is NOT a conversation and NOT an async mailbox. The three contract
properties (and why each exists):

- **One-way** — the text lands as input in the target session; no reply flows back here (no reply
  channel = no context back-contamination). Confirm outcomes through files, never through a reply.
- **Pointer-only** — the message must reference something the target can `pull` **right now** (a real
  commit, or an existing path). Raw payload is rejected at the gate (step 2). Put knowledge on disk
  first, then point at it — so the target ingests a durable artifact, not your raw context.
- **Live-only** — if the target has no running session, this **fails loudly**; it does NOT queue.
  A notify to a dead branch is a usage error. Durable/async facts belong in `INVARIANTS.md` or a
  graduated `docs/` artifact, which the branch reads on its own at session-start — not here.

Do this:

1. **Parse** `$ARGUMENTS`: the target id(s) (`CD-NNN`, a comma list, or the list after `--to`), the
   free-text message, and any explicit `--ref <hash>` / `--path <p>`. notify is **directed** — there
   is deliberately no `--all-active` (broadcast-to-all awareness is `INVARIANTS`’ job, not notify’s).

2. **Validate the pointer — HARD GATE.** Run once, passing the message text plus any `--ref/--path`
   values as a single quoted argument:
   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" notify-check "<message + any --ref/--path values>"
   ```
   - **exit 0** → it prints the resolved pointer (`commit:<hash>` or `path:<p>`). Keep that string as
     `PTR` for step 4.
   - **exit non-zero** → **STOP. Send to no one.** Report exactly:
     “notify 拒发：消息里没有可当场解析的耐久指针（真实 commit / 磁盘上存在的路径）。先 commit 或
     落盘，再 notify。”

3. **Resolve each target’s pane** — for each target id:
   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" find-pane CD-NNN     # prints "<pane-id>|<cmd>"
   ```
   A target is sendable only if a pane exists **and** its `pane_current_command` is `claude` or
   `node`. **Do NOT hand-roll an `awk '$2==…'` matcher here** — slash-command `$1/$2` substitution
   clobbers awk field refs; that is exactly why `find-pane` lives in the script.
   - **No pane, or a bare shell (`bash`/`zsh`) → HARD FAIL for that target.** Do NOT queue, do NOT
     retry. Report: “CD-NNN 无 live session — notify 是 live-only。这条要么用错工具（耐久事实走
     INVARIANTS / 毕业 docs），要么 CD-NNN 本该在跑但没跑。” If **every** target fails this, the
     whole command failed — say so.

4. **Send to each LIVE target — do ALL targets in ONE Bash call** (every extra tool call round-trips
   the whole session context). For each live target, first append the event log, then inject. Text
   and Enter stay **two separate** `tmux send-keys` — a single send-keys’ trailing Enter is swallowed
   by the claude TUI’s paste detection and the message sits unsubmitted:
   ```bash
   SELF="<self from the context block above>" && \
   # ── repeat this block once per LIVE target, all inside this one Bash call ──
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" notify-log "$SELF" "CD-B" "<PTR>" "<message>"
   tmux send-keys -t "<pane-id>" "📣 跨分支知会 from $SELF：<message> ｜ pointer: <PTR> ｜（通知非指令，自行决定是否/何时读取并行动）"
   sleep 0.3
   tmux send-keys -t "<pane-id>" Enter
   ```
   If a pane’s message still sits unsubmitted, send that pane one more bare `Enter`. If the target is
   mid-turn, the text queues in its input box and submits when it can — that is fine.

5. **Report** per target: `sent ✅` / `FAILED — no live session ❌` / (whole command)
   `rejected — no resolvable pointer`. For audit, point the user at
   `tail .conductor/notify-log.jsonl`.

Never use this to do the target’s work from here, and never notify secrets — the text is plainly
visible in the target pane and is written verbatim into the notify-log.
