---
name: cd-merge
description: "Verify a branch report, adjudicate durable outcomes, archive it, and finalize lifecycle state (master only)."
---

<!-- AUTO-GENERATED from commands-src/cd-merge.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — run the mechanical preflight, then (only if it did not fail) atomically begin the lifecycle and load
the completion report (your ONLY branch artifact).** The preflight deliberately runs BEFORE the lock: a card
certain to be rejected must not hold the global merge lock while other cards queue. Run and read the output:

```bash
B="$ARGUMENTS"; D=".conductor"; R="${CODEX_HOME:-$HOME/.codex}/skills/cd-merge"
python3 "$R/scripts/merge_preflight.py" "$D" "$B"; PF=$?
if [ "$PF" -eq 1 ]; then
  echo "PREFLIGHT FAILED — lifecycle NOT started: no lock, no sentinel, nothing to abort."
  echo "Return the fixes above to the branch and stop."
else
  if [ "$PF" -ne 0 ]; then
    echo "PREFLIGHT COULD NOT RUN (exit $PF) — this is NOT a pass; the verifier must run the mechanical checks itself."
  fi
  if python3 "$R/scripts/registry.py" begin-merge "$D" "$B"; then
    echo "=== completion-report.md ($B) ==="
    cat "$D/branches/$B/completion-report.md"
  else
    echo "BEGIN MERGE FAILED — stop without verification or mutation."
  fi
fi
```

Steps (the completion report is the only branch artifact you may read; never read branch working history):

1. **Check Step 0 — preflight first, then the lifecycle.**

   a. **Preflight (mechanical, no lock).** `scripts/merge_preflight.py` ran before `begin-merge`
      and checked the shared index for staged ghost entries, the report for its mandatory
      sections, each commit's file list, any declared artifact digest, and the invariants
      ledger against the format limits declared in its own header (the project's own checker
      is what runs; projects without a ledger or a checker are unaffected).

      - `VERDICT: FAIL` → the lifecycle was never started: **no lock, no sentinel, so do NOT run
        `abort-merge`** — there is nothing to abort. Return the printed fixes to the branch
        verbatim (they are copy-pasteable) and stop. **Never spawn the verifier on a card that
        failed preflight**: a card certain to be rejected must not hold the global merge lock
        while other cards queue, and a 10–30 minute verify pass must not be spent on a defect a
        one-second check already named.
      - `PREFLIGHT COULD NOT RUN` → not a pass. Proceed, but tell the verifier to perform the
        mechanical checks itself.
      - Warnings are not blocking, but each one is a question the verify pass must answer.
      - **If the card writes a gitignored data product**, re-run it read-only (it takes no lock)
        with `--artifact <product path>` and require every number in the report to be locked to
        that digest before verifying anything else. `git status` cannot see a product being
        rewritten after the report measured it.

      Repo root, subdirectory prefix and ignore rules are derived from git, so nothing about a
      project is hardcoded. A project that wants extra mandatory report sections or standing
      artifact paths declares them in the optional `.conductor/preflight.json`
      (`extra_report_sections`, `artifact_paths`); its absence is the normal case.

   b. **Lifecycle.** The preamble must then have successfully run `begin-merge`, which atomically
      acquired `.conductor/.merge-lock` and changed `report_ready → merge_pending`. If it reported
      an error, stop; never overwrite another branch's lock.

2. **Verify first.** Spawn an isolated Codex verifier with `spawn_agent` and wait for its result with `wait_agent`; inline verification in the master session is forbidden. Give the verifier the branch id `$ARGUMENTS`, the brief path `.conductor/branches/$ARGUMENTS/brief.md`, the report path `.conductor/branches/$ARGUMENTS/completion-report.md`, and the Step 0 preflight result. Instruct it to adversarially confirm every mandatory section is present and truthful, deliverables are real (spot-check paths/commits), decisions expose all disposition inputs, candidate invariants contain all six evidence fields, and claims are evidenced by ITS OWN recomputation rather than the report's echo; it must not read the branch's working history (wip/ledger/reviews/transcript) and must not mutate the repository — it may and should read source, run the project's gates, and experiment inside a scratch dir. Apply the same bar as the `cd-merge-verify` agent, including its verification tiers and techniques (see `claude-code/agents/cd-merge-verify.md` — read it). If no isolated sub-agent is available, stop and report blocked verification rather than falling back inline. Only after APPROVE may the master run `touch .conductor/branches/$ARGUMENTS/report.approved`; on REJECT, follow Step 3. The engine-neutral finalizer independently requires this sentinel.

3. **If REJECTED:** do not merge. Summarize what is missing, then run:

   ```bash
   B="$ARGUMENTS"
   python3 "${CODEX_HOME:-$HOME/.codex}/skills/cd-merge/scripts/registry.py" abort-merge ".conductor" "$B"
   ```

   This returns `merge_pending → report_ready`, removes this attempt's approval sentinel, and
   releases only this branch's lock. Stop after reporting the rejection. (This is the
   post-lock path — a verifier REJECT. A **preflight** failure never took the lock and must not
   be aborted; see Step 1a.)

4. **If APPROVED, adjudicate every Proposed Global Decision explicitly.** Record exactly one
   disposition per item: `accepted`, `rejected`, `deferred`, or `needs_user`, with a short reason
   and durable destination.

   - Generic default: `needs_user`; ask the user before treating the decision as binding.
   - A project convention may explicitly delegate **low-risk acceptance** to the master. Without
     that explicit delegation, do not infer permission.
   - `deferred` must include its trigger/owner. `needs_user` must state the unresolved question.
   - Accepted but task-specific/history-only decisions stay in the merge archive.
   - Only unresolved `deferred`/`needs_user` items that affect current work may temporarily enter
     `master-snapshot.md`. Remove them when resolved. A completed branch summary or accepted
     decision never enters the active snapshot merely because a merge happened.

5. **Gate every non-empty candidate invariant before choosing a destination.** It may enter
   `.conductor/INVARIANTS.md` only when all six answers are evidenced:

   1. **Cross-branch:** names at least two future branches or recurring task classes that will use it.
   2. **Stable:** does not depend on code, paths, services, or policy expected to change soon.
   3. **Global-startup value:** forgetting it at session start is materially worse than discovering
      it from the relevant doc/runbook/skill when triggered.
   4. **High-cost recurrence:** cites a real recurrence or a concrete counterfactual failure and cost.
   5. **Novel:** checks current AGENTS/CLAUDE instructions, active invariants, skill descriptions,
      and natural docs/runbooks; semantic coverage counts even when wording differs.
   6. **Executable:** one line states scope + trigger + required action + tradeoff.

   Missing evidence means “do not inject globally,” not “fill it in from intuition.” Route each
   candidate explicitly:

   | Destination | Use when |
   |---|---|
   | Existing invariant (dedupe/replace) | Same rule already exists; update provenance only if useful. |
   | `INVARIANTS.md` | All six gates pass and the rule is a compact awareness constraint. |
   | Existing doc/runbook | Domain-local or read-on-demand knowledge has a natural SoT. |
   | Existing/new skill | A reusable multi-step invoked workflow; check semantic overlap before creating one. |
   | Merge archive only | Task-specific, unstable, redundant, or insufficiently evidenced. |

   Project-file or skill changes still obey the master write firewall: create a follow-up branch
   when routing requires implementation. Do not temporarily park such content in INVARIANTS.

   **Hard capacity after this merge:** at most **40 active invariant entries** and at most **10,000
   Unicode code points** in `INVARIANTS.md`. At capacity, admit a new entry only by deduping,
   replacing, graduating, or explicitly retiring an existing entry in this same merge; otherwise
   archive/re-route the candidate. Never exceed either limit, even transiently in the final file.

6. **Write the canonical short merge record** at
   `.conductor/branches/$ARGUMENTS/merge-record.md`. Compute the report digest with
   `sha256sum`. Use this exact structure:

   ```markdown
   # Merge Record: CD-NNN

   - merged_at: <UTC ISO-8601>
   - completion_report: .conductor/branches/CD-NNN/completion-report.md
   - completion_report_sha256: <64 lowercase hex>
   - verifier: APPROVE

   ## Summary
   <the report's Suggested Merge Note, terminology-normalized, <=150 words>

   ## Proposed Global Decisions
   <one line per decision:
   "- <decision>: accepted|rejected|deferred|needs_user — <reason>; destination=<path/layer>";
   or exactly "- none">

   ## Candidate invariant dispositions
   <one line per candidate:
   "- <candidate>: deduped|admitted|routed|archived|retired — <evidence/destination>";
   or exactly "- none">

   ## Snapshot delta
   - none
   ```

   `Snapshot delta` lists only active unresolved items added/updated/removed during this merge.
   The default is `none`. The branch-local record is the source for an immutable deterministic
   archive at `.conductor/snapshots/merges/CD-NNN.md`.
   For a reopened branch, the core preserves that first archive and creates each later
   closeout under `.conductor/snapshots/merges/CD-NNN/<report-sha256>.md`. It requires
   `reopen_history` evidence matching the previous archive and records the current archive
   in the branch's `merge_archive_path` (relative to `.conductor`). Never remove or rewrite
   an earlier archive to make a second merge fit.

7. **Finalize through the engine-neutral core** (never edit the archive or registry by hand):

   ```bash
   B="$ARGUMENTS"
   python3 "${CODEX_HOME:-$HOME/.codex}/skills/cd-merge/scripts/registry.py" finalize-merge \
     ".conductor" "$B" ".conductor/branches/$B/merge-record.md"
   ```

   Finalization checks the lock, approval sentinel, canonical record path, and report SHA; creates
   the immutable archive before marking `merged`; then clears the registry binding, binding file,
   and lock. A failure remains safely retryable. Re-running succeeds only for byte-identical
   archives. Confirm the Today View with `/conductor-cc:cd-status`.

8. **Retire the merged branch (graceful; tmux pane cleanup is a no-op off-tmux).** Run as ONE Bash call:

   ```bash
   B="$ARGUMENTS"
   # Keep the branch's working files as its detailed run record. completion-report.md and
   # merge-record.md remain on disk; the immutable short record is under snapshots/merges/.
   if [ -n "$TMUX" ]; then
     line=$(bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-merge/scripts/cd-tmux.sh" find-pane "$B")
     pid=${line%%|*}; cmd=${line##*|}
     if [ -z "$pid" ]; then
       echo "no pane for $B — nothing to retire"
     elif [ "$cmd" != "claude" ] && [ "$cmd" != "node" ] && [ "$cmd" != "codex" ]; then
       echo "pane $pid ($B) runs '$cmd', not an agent session — leaving it"
     else
       tmux send-keys -t "$pid" "/exit"; sleep 0.3; tmux send-keys -t "$pid" Enter
       for i in 1 2 3 4 5 6; do
         sleep 1
         c=$(tmux display-message -p -t "$pid" '#{pane_current_command}' 2>/dev/null) || { pid=""; break; }
         [ "$c" = "claude" ] || [ "$c" = "node" ] || [ "$c" = "codex" ] || break
       done
       [ -n "$pid" ] && tmux kill-pane -t "$pid" 2>/dev/null && echo "retired pane for $B"
     fi
   fi
   ```

Explainer-sidecar reports never merge by default.
