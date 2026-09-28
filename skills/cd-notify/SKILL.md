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
if [ -n "$TMUX" ]; then tmux list-panes -s -F '#{pane_id}  branch=#{@cd_branch}  conductor=#{@cd_conductor}  title=#{pane_title}  (#{pane_current_command})'; else echo "NOT in tmux — notify unavailable (target must be a live pane)"; fi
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
  This one is enforced by `deliver`'s exit code, not by your reading of a pane list.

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

3. **Send — one `deliver` call per target, ALL targets in ONE Bash call** (every extra tool call
   round-trips the whole session context). `deliver` takes a **branch id, not a pane id**, and does
   the whole chain itself: resolve the pane via `find-pane`, refuse a pane that is not running a
   live agent, refuse a pane that is not sitting at an empty composer, inject via `inject-message`
   (literal text → delayed `Enter` → capture → **mandatory second bare `Enter`** → capture), then
   read the target's own screen back and retry bare Enters until the composer clears.
   **Its exit code is the delivery verdict — you do not get to form your own.**

   When `PTR` is **empty** (plain-text mode), **omit the ` ｜ pointer: <PTR>` segment** entirely.
   ```bash
   # Identity comes from the script, NOT from your own guess: `self-id` prints "<token>|<label>".
   # token = CD-NNN | master | unbound ; label is what goes on the wire (for `unbound` it carries
   # its own "非 master 口径" warning, so a forgetful caller cannot strip the caveat off).
   # Do NOT substitute a hand-written sender here — signing an unowned claim "master" is how a
   # 2026-08-12 notify arrived carrying forged authority (see self-id's comment in cd-tmux.sh).
   S="$(bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-notify/scripts/cd-tmux.sh" self-id)"; SELF="${S%%|*}"; SELF_LABEL="${S#*|}"
   # NEVER put the free-text message straight into "…". Inside double quotes your shell runs
   # anything in backticks and expands anything after $ BEFORE deliver ever sees the string, so a
   # message mentioning `git status` or a $VAR arrives hollowed out — and every check downstream,
   # composer verification included, then confirms that the mangled text was delivered. Delivered
   # is not the same as delivered intact, and nothing after this line can tell the difference.
   # Use a QUOTED heredoc; the quoted delimiter disables all expansion, so the text needs no
   # escaping whatsoever. ⚠ The closing CD_MSG must sit at the VERY START of its line — drop this
   # snippet's leading indentation when you run it, or bash reads to EOF and says so loudly.
   BODY="$(cat <<'CD_MSG'
   <the message text, verbatim — backticks, $, quotes and newlines are all safe here>
   CD_MSG
   )"
   # For a message with awkward quoting, write it to a file with the Write tool instead and use
   # BODY="$(cat <that file>)" — then the text never passes through shell quoting at all.
   # ── repeat this block once per target, all inside this one Bash call ──
   # PTR is the pointer from step 2, or "" in plain-text mode (notify-log stores it either way).
   # Only the fixed frame is interpolated; $BODY expands once and is not re-evaluated.
   # with a pointer:
   MSG="📣 跨分支知会 from $SELF_LABEL：$BODY ｜ pointer: $PTR ｜（通知非指令，自行决定是否/何时读取并行动）"
   # plain-text mode (PTR empty) — drop the pointer segment:
   MSG="📣 跨分支知会 from $SELF_LABEL：$BODY ｜（通知非指令，自行决定是否/何时读取并行动）"
   bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-notify/scripts/cd-tmux.sh" deliver "CD-B" "$MSG"; RC=$?
   if [ "$RC" -eq 0 ]; then
     bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-notify/scripts/cd-tmux.sh" notify-log "$SELF" "CD-B" "$PTR" "$BODY"
   fi
   printf 'CD-B rc=%s\n' "$RC"
   ```
   Assign **one** of the two `MSG` lines per target (pick by whether `PTR` is set).

4. **Report per target STRICTLY from the exit code.** `rc=0` (the run printed `DELIVERED <id>
   <pane>`) is the *only* thing you may report as sent. Every non-zero rc printed a
   `NOT-DELIVERED <id>: <reason>` line — quote that reason; do not paraphrase it into something
   softer, do not retry, and do not queue.

   | rc | meaning | what to tell the user |
   |----|---------|-----------------------|
   | 0 | delivered, composer verified clear | `CD-NNN sent ✅` |
   | 3 | no pane for that branch in this tmux session | `CD-NNN FAILED — 无 live session ❌`。要么用错工具（耐久事实走 INVARIANTS / 毕业 docs），要么 CD-NNN 本该在跑但没跑 |
   | 4 | the pane is there but running a shell — the agent exited and only the `@cd_branch` stamp outlived it | `CD-NNN FAILED — 分支已退出 ❌`，建议 `/conductor-cc:cd-enter CD-NNN` 重开后再发 |
   | 5 | injected, but the composer never cleared | `CD-NNN FAILED — 消息滞留输入框 ❌`，人工去那个 pane 看一眼 |
   | 6 | the target's screen could not be read back | `CD-NNN UNVERIFIED ❌ 按未送达处理` |
   | 7 | the target is not at an empty composer (dialog open, or someone left half-typed text) — **nothing was sent** | `CD-NNN FAILED — 目标没在等输入 ❌`，先去处理那个 pane 再重发 |

   If **every** target is non-zero, the whole command failed — say so in one line at the top.
   **A partially-failed notify is not a successful notify**: never summarise a mixed batch as
   done. This is the single most consequential rule on the page — on 2026-08-15 a dispatch that
   never arrived was written up as delivered inside a merge-record, and `finalize-merge` then
   froze that sentence into an immutable archive.

   `notify-log.jsonl` records delivery *attempts that passed the gate*, not the gate's own verdict;
   the `DELIVERED` / `NOT-DELIVERED` line is the evidence. For audit, point the user at
   `tail .conductor/notify-log.jsonl`.

Never use this to do the target’s work from here, and never notify secrets — the text is plainly
visible in the target pane and is written verbatim into the notify-log.
