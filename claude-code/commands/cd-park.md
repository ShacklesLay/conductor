---
description: Park the whole Conductor workspace before a rate-limit / account switch — branches persist WIP, master snapshots, a resume manifest lands on disk. Master only.
argument-hint: "[reason]"
allowed-tools: ["Bash", "Read", "Write", "Edit"]
---

Live state (broadcast targets + bindings):
!`echo "--- active branches ---"; jq -r '.branches | to_entries[] | select(.value.status=="active") | "\(.key)  bound_sid=\(.value.bound_session_id // "-")  \(.value.title // "")"' .conductor/registry.json 2>/dev/null || echo "(no registry)"; echo "--- tmux panes ---"; if [ -n "$TMUX" ]; then tmux list-panes -s -F '#{pane_id}  #{pane_title}  (#{pane_current_command})'; else echo "(not in tmux — relay the persist order through the user)"; fi; echo "--- this master sid ---"; echo "${CLAUDE_SESSION_ID}"; echo "--- config dir (transcripts live here) ---"; echo "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"`

Parking = force everything a future session needs onto disk. Live session contexts either
die (different `CLAUDE_CONFIG_DIR` next launch) or survive as resumable transcripts (same
config dir, `/login` switch) — the manifest records what both paths need.

Do this:

1. **Broadcast the persist order** to every active branch with a live claude pane (same
   safety rules as `/conductor-cc:cd-broadcast`: target panes by title from the list above,
   skip panes whose `pane_current_command` is a bare shell). Do the whole broadcast in **ONE
   Bash call** — pre-clean stale signals, then loop over the target pane ids. Inside the
   loop, text and Enter stay **two separate tmux invocations** (a single send-keys' trailing
   Enter gets swallowed by the TUI's paste detection), but that does NOT mean two tool
   calls:

   ```bash
   MSG="限额将至，请立即收尾，按顺序做完：① 更新 .conductor/branches/<你的ID>/wip.md —— 若平时已维护到最新，只补差异即可。只写 repo 找不回来的东西（git log 能查到的不要写），bullet 体，全文 ≤40 行，覆盖：进行中 / 下一步 / 关键决策 / 已排除的死胡同及原因 / 与用户达成的口头约定；② git add -A && git commit 你的工作（未完成也提交为 WIP）；③ 全部做完后，最后创建空文件 .conductor/branches/<你的ID>/parked.ok 作为完成信号，然后停手待命。" && \
   rm -f .conductor/branches/*/parked.ok && \
   for P in <pane-id> <pane-id> …; do
     tmux send-keys -t "$P" "$MSG"
     sleep 0.3
     tmux send-keys -t "$P" Enter
   done
   ```

   If a message still sits unsubmitted in a pane's input box, send that pane one more
   bare `Enter`.

   Token note: a branch idle past the 5-minute prompt-cache TTL re-reads its whole context
   at full price when the order lands — parking while branches are still warm is much
   cheaper than parking after everyone has gone cold.

2. **Wait for explicit completion signals — do NOT busy-poll.** A branch's FINAL act is
   creating `parked.ok` (after its commit), so the signal cannot race ahead of the work.
   Check once: `ls .conductor/branches/*/parked.ok` against the active list. If any branch
   is missing, report WHICH to the user and stop — proceed only when the user says they are
   done (then re-check), or when every `parked.ok` is present. The user's word may override
   a missing signal (e.g. a branch they nudged manually).

3. **Snapshot the master**: bring `.conductor/master-snapshot.md` current (goal, wave,
   confirmed decisions, merge state — distilled).

4. **Write the resume manifest** `.conductor/parked.md`:

   ```markdown
   # Parked <date> — <reason from $ARGUMENTS>
   Master session id: <this master sid, from above>
   Config dir at park time: <from above — transcripts live under <it>/projects/>
   ## Active branches at park time
   - CD-NNN — <title> — wave <n> — old_sid: <bound_sid> — wip: .conductor/branches/CD-NNN/wip.md
   ## Resume
   In a fresh session here: /conductor-cc:cd-init then /conductor-cc:cd-resume
   - Same CLAUDE_CONFIG_DIR (switched via /login): transcripts survive → branches resume with full context.
   - Different CLAUDE_CONFIG_DIR: transplant the transcript jsonl from the config dir above
     (cd-resume knows how), or restart fresh — SessionStart injects brief + wip.md.
   ```

5. Tell the user it is now safe to stop: switch account (`/login`, or relaunch with another
   `CLAUDE_CONFIG_DIR`), then in this project run `/conductor-cc:cd-init` →
   `/conductor-cc:cd-resume`.

Parking is cheap and non-destructive — it is also a fine end-of-day ritual, not only a
rate-limit escape hatch.
