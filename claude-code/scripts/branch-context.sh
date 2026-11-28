#!/usr/bin/env bash
# branch-context.sh <branch-id> [conductor-dir]
#
# Print EVERYTHING a branch session should be told, on stdout. This is the single
# source of truth for branch context, shared by every delivery path:
#
#   claude-code : scripts/session-start.sh  (SessionStart hook -> additionalContext)
#   codex       : codex/session-start.sh    (SessionStart hook -> additionalContext)
#   fallback    : `codex "$(branch-context.sh CD-101)"` as an initial prompt
#
# WHY A SEPARATE SCRIPT: the conductor kernel is already engine-agnostic — all durable
# state is plain files (registry.json / brief.md / wip.md / ledger.md / INVARIANTS.md).
# The ONLY Claude coupling was in delivery. Keeping the context TEXT here, and letting
# each engine's hook do nothing but wrap it in that engine's JSON envelope, means a new
# engine costs one thin adapter and can never drift from what Claude branches are told.
#
# Contract: always exit 0 and print something usable. A branch spawn must never be
# blocked by a missing/unreadable file — that is the same golden rule the hooks follow.
set -uo pipefail

BRANCH_ID="${1:-}"
CD_DIR="${2:-}"

if [ -z "$BRANCH_ID" ]; then
  echo "usage: branch-context.sh <branch-id> [conductor-dir]" >&2
  exit 2
fi

# Resolve .conductor: explicit arg > CLAUDE_PROJECT_DIR > walk up from cwd.
if [ -z "$CD_DIR" ]; then
  if [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -d "$CLAUDE_PROJECT_DIR/.conductor" ]; then
    CD_DIR="$CLAUDE_PROJECT_DIR/.conductor"
  else
    d="$PWD"
    while [ -n "$d" ] && [ "$d" != "/" ]; do
      [ -d "$d/.conductor" ] && { CD_DIR="$d/.conductor"; break; }
      d="$(dirname "$d")"
    done
  fi
fi

read_file() { [ -f "$1" ] && cat "$1" 2>/dev/null || true; }

brief_path="$CD_DIR/branches/$BRANCH_ID/brief.md"
wip_path="$CD_DIR/branches/$BRANCH_ID/wip.md"
ledger_path="$CD_DIR/branches/$BRANCH_ID/ledger.md"
brief="$(read_file "$brief_path")"
wip="$(read_file "$wip_path")"
ledger="$(read_file "$ledger_path")"
# Cross-branch invariants ledger (.conductor/INVARIANTS.md, OPTIONAL). Lives in .conductor/
# so the master can append during cd-merge (branch writes are firewalled). Missing file ->
# empty -> the ${invariants:+…} block below vanishes entirely, so projects without one are
# unaffected and a branch spawn is never blocked.
invariants="$(read_file "$CD_DIR/INVARIANTS.md")"

stale="$(jq -r --arg b "$BRANCH_ID" '.branches[$b].stale // false' "$CD_DIR/registry.json" 2>/dev/null || echo false)"
banner=""
[ "$stale" = "true" ] && banner="⚠ YOUR BRIEF MAY BE STALE — the master snapshot advanced since this brief was written. Ask the master to refresh before relying on assumptions.

"
recovery_note=""
if [ -f "$ledger_path" ] && { [ ! -f "$wip_path" ] || [ "$ledger_path" -nt "$wip_path" ]; }; then
  recovery_note="⚠ RECOVERY NOTE: ledger.md is newer than wip.md (or wip.md is missing). Treat wip as an older checkpoint; inspect the ledger's latest entries and the actual repo/live-job state before choosing the next action.

"
fi

printf '%s' "${banner}${recovery_note}You are Conductor branch ${BRANCH_ID}. Your restored context is the branch brief plus its durable branch-local records below. You cannot see the master session or sibling branches. Do not assume access to master history. Decisions you make here are not globally binding until confirmed in the master session. When done, the USER confirms completion, then run /cd-complete.

Read all restored records before acting. The brief defines the contract. wip.md is only the last control-state checkpoint and is NOT guaranteed to be current. ledger.md is append-only evidence/history: its latest entries can postdate wip, while older entries can describe dead ends or superseded states. Reconstruct the real continuation point by reconciling both with the repo and any live jobs; do not blindly trust either file.

Standing discipline: maintain TWO durable records as you work.
• ledger.md (.conductor/branches/${BRANCH_ID}/ledger.md) — APPEND-ONLY evidence: every measured score/result, decision + why, dead end + why, ruled-out config. Anything that cost a run to produce goes here and is NEVER pruned (only corrected if a past line was wrong). This is your branch's accumulated deliverable.
• wip.md — the VOLATILE control-state snapshot: in-progress / next step / current hypothesis / verbal agreements / paths+commands to re-run, plus a one-line pointer to ledger.md. Prune it to current state at every milestone.
• Decision escalation ([DECISION_NEEDED]): when blocked on a question or directional call requiring user sign-off (e.g. before pausing or invoking ask_question in a background tab), proactively escalate a concise summary (question + recommended option + impact) to the live secretary (or master) via cd-tmux.sh escalate --options '<rec>' --impact '<scope>' '<question>' (or /cd-notify secretary '[DECISION_NEEDED] ...') so your tab never silently idles unnoticed.
Record in either ONLY what the repo cannot cheaply & deterministically reconstruct. A current wip.md + ledger.md makes a context-refresh near-free and survives any crash or rate-limit cutoff. (Enforced: a Stop hook reminds you when wip.md lags activity by 30+ minutes.)

=== BRANCH BRIEF ===
${brief:-（brief missing — ask the master to (re)create it）}${wip:+

=== YOUR SAVED WIP CHECKPOINT (may lag ledger.md; do not assume it is current) ===
$wip}${ledger:+

=== YOUR EVIDENCE LEDGER (append-only history; inspect the latest entries for post-WIP progress) ===
$ledger}${invariants:+

=== PROJECT INVARIANTS (cross-branch ledger, always injected — treat as standing constraints unless your brief overrides) ===
$invariants}"
