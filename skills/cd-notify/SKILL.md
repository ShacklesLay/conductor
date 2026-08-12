---
name: cd-notify
description: "One-way heads-up to a LIVE branch/master session (no reply, no queue; pointer preferred, long pointer-less dumps rejected). Any session may send."
---

<!-- AUTO-GENERATED from commands-src/cd-notify.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step A — gather self id + candidate targets + repo root** (codex has no `!`
auto-preamble; run this yourself and read the output before sending):

```bash
S=$(bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-notify/scripts/cd-tmux.sh" self-id)
echo "self: ${S%%|*}"
echo "self-label (put THIS on the wire): ${S#*|}"
echo "--- active branches (registry) ---"
jq -r '.branches | to_entries[] | select(.value.status=="active") | "\(.key)  \(.value.title // "")"' .conductor/registry.json 2>/dev/null || echo "(no registry — run /conductor-cc:cd-init)"
echo "--- tmux panes (session-wide) ---"
if [ -n "$TMUX" ]; then tmux list-panes -s -F '#{pane_id}  branch=#{@cd_branch}  title=#{pane_title}  (#{pane_current_command})'; else echo "NOT in tmux — notify unavailable (target must be a live pane)"; fi
echo "--- repo root ---"
git rev-parse --show-toplevel 2>/dev/null || echo "(not a git repo)"
```

Request: `$ARGUMENTS`

**cd-notify is a LIVE-ONLY, ONE-WAY, NO-DUMP heads-up.** It points a *running* peer session at a
durable thing to read, or drops a short one-line note; it is NOT a conversation, NOT an async
mailbox, and NOT a channel for dumping raw context. The three contract properties (and why each
exists):

- **One-way** — the text lands as input in the target session; no reply flows back here (no reply
  channel = no context back-contamination). Confirm outcomes through files, never through a reply.
- **No-dump (pointer preferred, not required)** — a pointer (a real commit, or an existing path the
  target can `pull` **right now**) is the best message: when you have knowledge to hand off, put it
  on disk first and point at it, so the target ingests a durable artifact, not your raw context. A
  pointer is **not** mandatory — a SHORT pointer-less heads-up (“done / blocked / reread your
  brief”) is fine. What the gate rejects (step 2) is a **long pointer-less message**: a wall of
  results/context pasted into a peer session, bypassing files and the merge gate.
- **Live-only** — if the target has no running session, this **fails loudly**; it does NOT queue.
  A notify to a dead branch is a usage error. Durable/async facts belong in `INVARIANTS.md` or a
  graduated `docs/` artifact, which the branch reads on its own at session-start — not here.

Do this:

1. **Parse** `$ARGUMENTS`: the target id(s) (`CD-NNN`, a comma list, or the list after `--to`), the
   free-text message, and any explicit `--ref <hash>` / `--path <p>`. notify is **directed** — there
   is deliberately no `--all-active` (broadcast-to-all awareness is `INVARIANTS`’ job, not notify’s).

2. **Validate — SIZE GATE (pointer preferred, not required).** Run once, passing the message text
   plus any `--ref/--path` values as a single quoted argument:
   ```bash
   bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-notify/scripts/cd-tmux.sh" notify-check "<message + any --ref/--path values>"
   ```
   - **exit 0 with a pointer printed** (`commit:<hash>` or `path:<p>`) → keep that string as `PTR`
     for step 4.
   - **exit 0 with nothing printed** → no pointer resolved, but the message is short enough to send
     as a plain-text heads-up. `PTR` is **empty** (plain-text mode) — proceed to step 4.
   - **exit non-zero** → the message is **long AND pointer-less** (the raw-payload dump this gate
     guards against). **STOP. Send to no one.** Report exactly:
     “notify 拒发：消息过长且无指针。把内容落盘 / commit 后指 commit 或 path，别把大段结果粘进对方会话。”

3. **Resolve each target’s pane** — for each target id:
   ```bash
   bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-notify/scripts/cd-tmux.sh" find-pane CD-NNN     # prints "<pane-id>|<cmd>"
   ```
   A target is sendable only if a pane exists **and** its `pane_current_command` is `claude`,
   `node`, or `codex` — the process names a live branch pane reports (claude / its node launcher /
   a codex pane; codex spawns its native binary with inherited stdio, so tmux reports `codex`).
   **Do NOT hand-roll an `awk '$2==…'` matcher here** — slash-command `$1/$2` substitution
   clobbers awk field refs; that is exactly why `find-pane` lives in the script.
   - **No pane, or a bare shell (`bash`/`zsh`) → HARD FAIL for that target.** Do NOT queue, do NOT
     retry. Report: “CD-NNN 无 live session — notify 是 live-only。这条要么用错工具（耐久事实走
     INVARIANTS / 毕业 docs），要么 CD-NNN 本该在跑但没跑。” If **every** target fails this, the
     whole command failed — say so.

4. **Send to each LIVE target — do ALL targets in ONE Bash call** (every extra tool call round-trips
   the whole session context). Use `inject-message`; do not hand-roll `tmux send-keys`. It sends
   literal text, waits, sends the first `Enter`, runs `capture-pane`, then **always sends a second
   bare `Enter` and captures again**. The second Enter is mandatory for every target: Codex can
   absorb the first one as a pasted newline (especially for long messages), while an extra Enter
   on an already-empty Claude/Codex composer is a no-op. Do not branch on the engine.

   When `PTR` is **empty** (plain-text mode), **omit the ` ｜ pointer: <PTR>` segment** entirely.
   Append the event log only after `inject-message` completes successfully:
   ```bash
   # Identity comes from the script, NOT from your own guess: `self-id` prints "<token>|<label>".
   # token = CD-NNN | master | unbound ; label is what goes on the wire (for `unbound` it carries
   # its own "非 master 口径" warning, so a forgetful caller cannot strip the caveat off).
   # Do NOT substitute a hand-written sender here — signing an unowned claim "master" is how a
   # 2026-08-12 notify arrived carrying forged authority (see self-id's comment in cd-tmux.sh).
   S="$(bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-notify/scripts/cd-tmux.sh" self-id)"; SELF="${S%%|*}"; SELF_LABEL="${S#*|}"
   # ── repeat this block once per LIVE target, all inside this one Bash call ──
   # PTR is the pointer from step 2, or "" in plain-text mode (notify-log stores it either way).
   # with a pointer:
   MSG="📣 跨分支知会 from $SELF_LABEL：<message> ｜ pointer: <PTR> ｜（通知非指令，自行决定是否/何时读取并行动）"
   # plain-text mode (PTR empty) — drop the pointer segment:
   MSG="📣 跨分支知会 from $SELF_LABEL：<message> ｜（通知非指令，自行决定是否/何时读取并行动）"
   if bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-notify/scripts/cd-tmux.sh" inject-message "<pane-id>" "$MSG"; then
     bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-notify/scripts/cd-tmux.sh" notify-log "$SELF" "CD-B" "<PTR>" "<message>"
   else
     printf 'CD-B injection failed\n' >&2
   fi
   ```
   Assign **one** of the two `MSG` lines per target (pick by whether `PTR` is set). Read the
   `capture after mandatory second Enter` output: if the message still sits in the composer, do
   not claim success — send another bare `Enter`, capture again, and report the anomaly. If the
   target is mid-turn, the submitted text may queue until it can be processed; that is fine.

5. **Report** per target: `sent ✅` / `FAILED — no live session ❌` / (whole command)
   `rejected — no resolvable pointer`. `notify-log.jsonl` is an injection-attempt audit, not proof
   that a TUI submitted the text; the final `capture-pane` check is the delivery evidence. For
   audit, point the user at `tail .conductor/notify-log.jsonl`.

Never use this to do the target’s work from here, and never notify secrets — the text is plainly
visible in the target pane and is written verbatim into the notify-log.
