---
description: "Park the whole Conductor workspace before a rate-limit / account switch — zero-broadcast by default: mechanical WIP commits, master distills stale wip from transcript tails, a resume manifest lands on disk. Master only."
argument-hint: "[reason]"
allowed-tools: ["Bash", "Read", "Write", "Edit"]
---

Live state (wip staleness survey + identity):
!`echo "--- branch survey ---"; bash "${CLAUDE_PLUGIN_ROOT}/scripts/park-prep.sh" survey 2>/dev/null || echo "(no registry)"; echo "--- this master sid ---"; echo "${CLAUDE_SESSION_ID}"; echo "--- config dir (transcripts live here) ---"; echo "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; echo "--- tmux panes ---"; if [ -n "$TMUX" ]; then tmux list-panes -s -F '#{pane_id}  #{pane_title}  (#{pane_current_command})'; else echo "(not in tmux)"; fi`

Parking = force everything a future session needs onto disk. Live session contexts either
die (different `CLAUDE_CONFIG_DIR` next launch) or survive as resumable transcripts (same
config dir, `/login` switch) — the manifest records what both paths need.

**Do NOT broadcast a persist order to the branches.** Waking a cold branch re-reads its
entire context at full price (3 branches × 200K ≈ 600K+ uncached input — exactly the quota
you are parking to protect). Of the three things the old broadcast asked for, two are
mechanical (git commit, completion signal) and the third (wip.md) the Stop-hook discipline
keeps fresh — and when it didn't, YOU distill it from the transcript tail at ~1/20 the cost.

Do this:

1. **Commit all WIP mechanically** (project root + every dirty worktree — no branch wakes up):

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/park-prep.sh" commit "<reason from $ARGUMENTS>"
   ```

2. **Backfill wip.md for `STALE` / `MISSING` branches yourself** (skip every `FRESH` one).
   For each, pull the conversational tail and distill it:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/park-prep.sh" tail <bound_sid> 30
   ```

   Write `.conductor/branches/CD-NNN/wip.md` in the standard shape — bullets, ≤40 lines,
   ONLY what the repo cannot reconstruct: in progress / next step / key decisions / dead
   ends ruled out + why / verbal agreements with the user. First line must be:

   ```markdown
   > ⚠️ auto-distilled by master from transcript tail at park (<date>) — lower fidelity
   > than self-reported wip; cross-check against brief.md before trusting details.
   ```

   If the tail looks too thin to distill (branch barely started), say so in the wip and
   point at brief.md instead of inventing detail.

   **Sole exception — targeted broadcast:** a branch that is both `warm` in the survey
   (cache still hot → incremental cost only) AND discussion-heavy (its irreplaceable state
   is conversational nuance, not code) may instead be sent the persist order directly,
   tmux send-keys to ITS pane only (text and Enter as two separate sends), asking it to
   update its own wip.md, then create `.conductor/branches/<ID>/parked.ok` and stand by.
   If you use this, wait for that `parked.ok` (check once, don't busy-poll; report to the
   user if missing). Never send this to a cold branch.

3. **Snapshot the master**: bring `.conductor/master-snapshot.md` current (goal, wave,
   confirmed decisions, merge state — distilled).

4. **Write the resume manifest** `.conductor/parked.md`:

   ```markdown
   # Parked <date> — <reason from $ARGUMENTS>
   Master session id: <this master sid, from above>
   Config dir at park time: <from above — transcripts live under <it>/projects/>
   ## Active branches at park time
   - CD-NNN — <title> — wave <n> — old_sid: <bound_sid> — wip: .conductor/branches/CD-NNN/wip.md (self-maintained | auto-distilled)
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
rate-limit escape hatch. With the Stop-hook wip discipline doing its job, every branch
surveys `FRESH` and parking is a pure script run: a quota blowout, a crash, or a dropped
connection is then equivalent to a legal park.
