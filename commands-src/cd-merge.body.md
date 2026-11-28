Steps (read ONLY `completion-report.md`; never read branch working history):

### Modes & Verification Tiers
- **Single card:** `/cd-merge CD-NNN [--light|--deep]`
- **Batch mode:** `/cd-merge --batch CD-AAA CD-BBB ...` (or `--batch --all-ready` for all `report_ready` cards):
  1. Step 0 already ran read-only preflight across all cards with no lock; exclude any `PREFLIGHT FAILED` card immediately and report its copy-pasteable fixes.
  2. Fan out isolated read-only verifiers in parallel across the passing cards. Each verifier returns `VERDICT: APPROVE|REJECT` and the exact `completion-report.md` SHA-256 it verified (read-only; nothing is written before the lock).
  3. **Serialize the lock-holding commit phase one card at a time**: for each APPROVED card, run `registry.py begin-merge ".conductor" "$B"` (acquires lock & wipes any pre-existing sentinel) → `registry.py approve-merge ".conductor" "$B" "<verified-sha256>"` (fails closed if `completion-report.md` changed since verification) → adjudicate & write `merge-record.md` → `registry.py finalize-merge` (re-checks the pinned digest) → `retire-branch "$B"`.
- **Verification tiering** (passed to the verifier; never skips independent verification):
  - **`--light` (Standard tier — routine cards):** localized scripts, docs, single-consumer changes — verify deliverables, run the card's own gates, confirm zero diff in forbidden areas, validate PGDs/invariants.
  - **`--deep` (Deep tier — framework / infra / shared-data / gate / scoreboard cards):** full adversarial verification — independent recomputation, meta-counterexample, and clean-checkout rebuild when applicable.

### Per-Card Merge Flow

1. **Check Step 0 — preflight first, then lifecycle.**
   - `VERDICT: FAIL` → lifecycle was never started: **no lock, no sentinel, so do NOT run `abort-merge`**. Return the fixes verbatim and stop. **Never spawn the verifier on a card that failed preflight.**
   - `PREFLIGHT COULD NOT RUN` → not a pass; tell the verifier to run mechanical checks itself.
   - **Gitignored data product:** re-run read-only with `--artifact <product path>` and require numbers locked to that digest.
   - Single-card mode must have succeeded in `begin-merge` (`report_ready → merge_pending`, `.conductor/.merge-lock` held). Never overwrite another branch's lock.

2. **Verify first.** @@VERIFY_STEP@@

3. **If REJECTED:** summarize what is missing, then release the lock (post-lock path only — never run on a preflight failure):
   ```bash
   python3 "@@PLUGIN_ROOT@@/scripts/registry.py" abort-merge ".conductor" "$B"
   ```

4. **If APPROVED, adjudicate every Proposed Global Decision explicitly.** Record one disposition per item: `accepted`, `rejected`, `deferred`, or `needs_user`, with reason and durable destination.
   - Generic default: `needs_user`; ask the user before treating as binding unless a project convention explicitly delegates low-risk acceptance.
   - `deferred` includes trigger/owner; `needs_user` states the unresolved question.
   - Accepted but task-specific/history-only decisions stay in the merge archive.
   - Only unresolved `deferred`/`needs_user` items affecting active work may temporarily enter `master-snapshot.md` (remove once resolved).

5. **Gate every non-empty candidate invariant.** Admit to `.conductor/INVARIANTS.md` only if **All six gates pass** (evidenced, never intuited):
   1. Cross-branch (≥2 future branches/task classes)
   2. Stable (not tied to ephemeral code/paths/policy)
   3. Global-startup value (forgetting at session start is materially worse than read-on-demand)
   4. High-cost recurrence (real recurrence or concrete counterfactual cost)
   5. Novel (not already covered by AGENTS/CLAUDE/INVARIANTS/skills/docs)
   6. Executable (one line: scope + trigger + action + tradeoff)

   Route otherwise to: existing invariant (dedupe/replace), existing doc/runbook, existing/new skill (follow-up branch if implementation is needed), or merge archive only.
   **Hard capacity:** at most **40 active invariant entries** and at most **10,000 Unicode code points** in `INVARIANTS.md` (at capacity, dedupe/replace/graduate/retire an existing entry in the same merge, else route/archive).

6. **Write canonical short merge record** at `.conductor/branches/<B>/merge-record.md` (compute `sha256sum` of `completion-report.md`):
   ```markdown
   # Merge Record: CD-NNN

   - merged_at: <UTC ISO-8601>
   - completion_report: .conductor/branches/CD-NNN/completion-report.md
   - completion_report_sha256: <64 lowercase hex>
   - verifier: APPROVE

   ## Summary
   <Suggested Merge Note, terminology-normalized, <=150 words>

   ## Proposed Global Decisions
   - none

   ## Candidate invariant dispositions
   - none

   ## Snapshot delta
   - none
   ```
   (For reopened branches, `finalize-merge` preserves the first archive and writes each later round under `.conductor/snapshots/merges/CD-NNN/<report-sha256>.md`.)

7. **Finalize through the engine-neutral core** (never edit archive or registry by hand):
   ```bash
   python3 "@@PLUGIN_ROOT@@/scripts/registry.py" finalize-merge \
     ".conductor" "$B" ".conductor/branches/$B/merge-record.md"
   ```

8. **Auto-retire merged Orca tab(s) & prune stale runtime state** (closes the finished branch's Orca tab and cleans stale `orca-panes.json` + `bindings/` while preserving `completion-report.md` and `merge-record.md` on disk):
   ```bash
   bash "@@PLUGIN_ROOT@@/scripts/cd-tmux.sh" retire-branch "$B" --prune-merged || true
   ```
   (In `--batch` mode, pass all merged IDs plus `--prune-merged` in one call.) Confirm the updated state with `/cd-status`.

Explainer-sidecar and secretary sessions never merge by default.
