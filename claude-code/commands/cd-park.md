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
   skip panes whose `pane_current_command` is a bare shell):

   ```bash
   tmux send-keys -t "<pane-id>" "限额将至，请立即收尾：把当前状态写到 .conductor/branches/<你的ID>/wip.md，必须覆盖：已完成 / 进行中 / 下一步 / 关键决策 / 已排除的死胡同及原因 / 你读过的关键文件清单 / 与用户达成的口头约定。然后 git add -A && git commit 你的工作（未完成也提交为 WIP）。完成后停手待命。" Enter
   ```

2. **Verify on files, not replies**: poll `ls .conductor/branches/*/wip.md` and
   `git log --oneline -5` until every active branch has its wip.md and a fresh commit.
   Report any straggler to the user so they can nudge that pane directly.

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
