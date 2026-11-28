---
name: cd-merge
description: "Verify one or --batch branch reports (light/standard vs deep tier), adjudicate durable outcomes, archive immutably, finalize lifecycle state, and auto-retire Orca tabs (master only)."
---

<!-- AUTO-GENERATED from commands-src/cd-merge.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — run mechanical preflight BEFORE taking the lock, then begin lifecycle (single) or list passing batch cards (`--batch`).** Run and read:

```bash
RAW="$ARGUMENTS"; D=".conductor"; R="${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-merge"
BATCH=0; TIER="auto"; CARDS=""
for tok in $RAW; do
  case "$tok" in
    --batch) BATCH=1 ;;
    --light) TIER="standard" ;;
    --deep) TIER="deep" ;;
    --all-ready) CARDS="$CARDS $(jq -r '.branches|to_entries[]|select(.value.status=="report_ready")|.key' "$D/registry.json" 2>/dev/null)" ;;
    *) CARDS="$CARDS $tok" ;;
  esac
done
CARDS="$(echo $CARDS)"; CNT="$(wc -w <<<"$CARDS")"
echo "mode: $([ "$BATCH" -eq 1 ] && echo batch || echo single)  tier: $TIER  cards: ${CARDS:-(none)}"
if [ "$BATCH" -eq 1 ]; then
  if [ "$CNT" -eq 0 ]; then
    echo "no report_ready cards to merge."
  else
    for B in $CARDS; do
      echo "=== PREFLIGHT $B ==="
      python3 "$R/scripts/merge_preflight.py" "$D" "$B"; PF=$?
      if [ "$PF" -eq 1 ]; then
        echo "PREFLIGHT FAILED ($B) — excluded from batch (no lock taken)."
      elif [ "$PF" -ne 0 ]; then
        echo "PREFLIGHT COULD NOT RUN ($B, exit $PF) — verifier must run mechanical checks."
      else
        echo "PREFLIGHT PASS ($B) — ready for isolated verify + serialized begin-merge."
      fi
    done
  fi
elif [ "$CNT" -ne 1 ]; then
  echo "SINGLE MODE ERROR: expected 1 branch id, got $CNT ('$CARDS') — pass --batch for multiple cards."
else
  B="$CARDS"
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
fi
```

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

2. **Verify first.** Spawn an isolated verifier subagent with `invoke_subagent` (`TypeName: "research"` for read-only verification, or `"self"` when test/scratch execution is required; `Role: "Conductor Merge Gate Verifier"`) — inline master review is forbidden. Instruct it to follow `${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-merge/agents/cd-merge-verify.md`, pass branch id, brief path, completion-report path, `.conductor/INVARIANTS.md` (if present), Step 0 preflight result, and requested tier (`--light` -> Standard tier; `--deep` -> Deep tier; default auto). Forbid reading working history (`wip.md`/`ledger.md`/`reviews/`/transcript) or mutating project files. Require `VERDICT: APPROVE|REJECT` plus the exact `completion-report.md` SHA-256 it verified. Only after `VERDICT: APPROVE` and holding the lock (`begin-merge`) run `python3 "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-merge/scripts/registry.py" approve-merge ".conductor" "$B" "<verified-sha256>"` (verifies report bytes did not change and writes the hash-bound sentinel); on `VERDICT: REJECT` follow Step 3.

3. **If REJECTED:** summarize what is missing, then release the lock (post-lock path only — never run on a preflight failure):
   ```bash
   python3 "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-merge/scripts/registry.py" abort-merge ".conductor" "$B"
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
   python3 "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-merge/scripts/registry.py" finalize-merge \
     ".conductor" "$B" ".conductor/branches/$B/merge-record.md"
   ```

8. **Auto-retire merged Orca tab(s) & prune stale runtime state** (closes the finished branch's Orca tab and cleans stale `orca-panes.json` + `bindings/` while preserving `completion-report.md` and `merge-record.md` on disk):
   ```bash
   bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-merge/scripts/cd-tmux.sh" retire-branch "$B" --prune-merged || true
   ```
   (In `--batch` mode, pass all merged IDs plus `--prune-merged` in one call.) Confirm the updated state with `/cd-status`.

Explainer-sidecar and secretary sessions never merge by default.
