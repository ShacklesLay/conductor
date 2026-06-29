#!/usr/bin/env bash
# SessionStart hook: inject role-appropriate context, enforcing isolation.
#   master    -> master-snapshot + Today View
#   branch    -> ONLY its brief (never master/siblings)
#   explainer -> non-authoritative sidecar note
#   unbound   -> guidance (esp. after /clear)
# Never blocks; emits additionalContext + sessionTitle or stays silent.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

[ "$ROLE" = "none" ] && exit 0

# Auto-bind: /conductor-cc:cd-enter spawns branch panes with CD_BRANCH=<id> in the env.
# Binding here (before role dispatch) means the very first SessionStart already injects the
# brief AND the sessionTitle — the session renames itself to the branch's stable title with
# no manual /conductor-cc:cd-bind step.
# CD_ROLE=explainer spawns the fixed dirty-questions sidecar — no brief required.
# branch_id is pinned to the explainer's fixed id "CD-E01" (NOT null): pretooluse-guard RULE C
# allows a branch/explainer to write only branches/$BRANCH_ID/*, so a null id degenerated to
# branches//* and hard-denied the explainer write access to its own .conductor/branches/CD-E01/
# workspace. role stays "explainer" (the case dispatch below + the Stop nudge key off role, not
# branch_id), so this only fixes the guard's allow-pattern without making the explainer a branch.
if [ "$ROLE" = "unbound" ] && [ "${CD_ROLE:-}" = "explainer" ]; then
  if printf '{"session_id":"%s","role":"explainer","branch_id":"CD-E01"}\n' "$CD_SID" > "$CD_DIR/bindings/$CD_SID.json" 2>/dev/null; then
    ROLE="explainer"
  fi
fi

if [ "$ROLE" = "unbound" ] && [ -n "${CD_BRANCH:-}" ] && [ -f "$CD_DIR/branches/$CD_BRANCH/brief.md" ]; then
  if printf '{"session_id":"%s","role":"branch","branch_id":"%s"}\n' "$CD_SID" "$CD_BRANCH" > "$CD_DIR/bindings/$CD_SID.json" 2>/dev/null; then
    tmp="$(mktemp)" \
      && jq --arg b "$CD_BRANCH" --arg s "$CD_SID" '(.branches[$b].bound_session_id)=$s | (.branches[$b].status)="active"' "$CD_REGISTRY" > "$tmp" 2>/dev/null \
      && mv "$tmp" "$CD_REGISTRY" || rm -f "$tmp" 2>/dev/null
    ROLE="branch"; BRANCH_ID="$CD_BRANCH"
  fi
fi

project="$(jq -r '.project // "project"' "$CD_REGISTRY" 2>/dev/null || echo project)"

read_file() { [ -f "$1" ] && cat "$1" 2>/dev/null || true; }

case "$ROLE" in
  master|master_candidate)
    snap="$(read_file "$CD_DIR/master-snapshot.md")"
    today="$(sed -n '/## Today View/,/## Wave Plan/p' "$CD_DIR/branch-map.md" 2>/dev/null || true)"
    ctx="You are the Conductor MASTER session (control room). Hold only goals, constraints, the branch map, confirmed decisions, risks, and approved summaries. Do NOT read raw branch history; branches return through completion reports. Broad/external reads are firewalled here — delegate them to the Explore subagent (codebase) or cd-research (web/papers). The master NEVER implements: when the user raises implementation-scale work here, route it to a branch (/conductor-cc:cd-branch + brief, then the user opens it via /conductor-cc:cd-enter) — do not edit project files, do not run task runners (e.g. trellis / task.py start), and do not drive implementation subagents from this session, even with a confirmed plan in hand.

=== MASTER SNAPSHOT ===
${snap:-（empty — run /conductor-cc:cd-status or record the goal）}

=== TODAY VIEW ===
${today:-（no branches yet — /conductor-cc:cd-branch to create one）}"
    cd_session_context "$ctx" "[CD-MAIN][master] $project"
    ;;

  branch)
    brief="$(read_file "$CD_DIR/branches/$BRANCH_ID/brief.md")"
    wip="$(read_file "$CD_DIR/branches/$BRANCH_ID/wip.md")"
    # Cross-branch invariants ledger (.conductor/INVARIANTS.md, OPTIONAL). It lives in
    # .conductor/ — a master record the master can append during cd-merge (branch writes are
    # firewalled), unlike a docs/ project file the master cannot edit. read_file's `[ -f ]`
    # guard means a project without the file yields "" → the ${invariants:+…} block below is
    # omitted entirely, so a missing/unreadable file NEVER blocks branch spawn and other
    # conductor-cc projects are unaffected. Branch-only by construction (we are inside `branch)`);
    # the master case is untouched. $CD_DIR is …/.conductor, so the path resolves regardless of cwd.
    invariants="$(read_file "$CD_DIR/INVARIANTS.md")"
    stale="$(jq -r --arg b "$BRANCH_ID" '.branches[$b].stale // false' "$CD_REGISTRY" 2>/dev/null || echo false)"
    title="$(jq -r --arg b "$BRANCH_ID" '.branches[$b].stable_title // empty' "$CD_REGISTRY" 2>/dev/null || true)"
    banner=""
    [ "$stale" = "true" ] && banner="⚠ YOUR BRIEF MAY BE STALE — the master snapshot advanced since this brief was written. Ask the master to refresh before relying on assumptions.

"
    ctx="${banner}You are Conductor branch ${BRANCH_ID}. Your ONLY context is the brief below. You cannot see the master session or sibling branches. Do not assume access to master history. Decisions you make here are not globally binding until confirmed in the master session. When done, the USER confirms completion, then run /conductor-cc:cd-complete.

Standing discipline: maintain TWO durable records as you work.
• ledger.md (.conductor/branches/${BRANCH_ID}/ledger.md) — APPEND-ONLY evidence: every measured score/result, decision + why, dead end + why, ruled-out config. Anything that cost a run to produce goes here and is NEVER pruned (only corrected if a past line was wrong). This is your branch's accumulated deliverable.
• wip.md — the VOLATILE control-state snapshot: in-progress / next step / current hypothesis / verbal agreements / paths+commands to re-run, plus a one-line pointer to ledger.md. Prune it to current state at every milestone.
Record in either ONLY what the repo cannot cheaply & deterministically reconstruct. A current wip.md + ledger.md makes a context-refresh near-free and survives any crash or rate-limit cutoff. (Enforced: a Stop hook reminds you when wip.md lags activity by 30+ minutes.)

=== BRANCH BRIEF ===
${brief:-（brief missing — ask the master to (re)create it）}${wip:+

=== YOUR SAVED WIP (your state from the last session — continue from here) ===
$wip}${invariants:+

=== PROJECT INVARIANTS (cross-branch ledger, always injected — treat as standing constraints unless your brief overrides) ===
$invariants}"
    cd_session_context "$ctx" "${title:-[$BRANCH_ID] branch}"
    ;;

  explainer)
    ctx="You are the Conductor EXPLAINER sidecar ([CD-E01]). This is a deliberately dirty learning zone for questions, tutorials, and long explanations. You may read across sessions on demand to answer, but your output is NON-AUTHORITATIVE and does NOT merge into the master session by default. Label sources (L0 confirmed snapshot … L3 raw branch history) when it matters."
    cd_session_context "$ctx" "[CD-E01][sidecar][explainer] Dirty questions"
    ;;

  unbound)
    if [ "$CD_SOURCE" = "clear" ]; then
      ctx="Conductor: this session is UNBOUND after /clear (its session id changed). If this is the master control room, run /conductor-cc:cd-init to re-adopt the existing registry. If this is branch CD-XXX, run /conductor-cc:cd-bind CD-XXX to re-attach (your brief will be re-injected)."
    else
      ctx="Conductor: this session is not bound to a role in this project. Run /conductor-cc:cd-init if it should be the master, or /conductor-cc:cd-bind <branch-id> if it is a branch. Until then, Conductor enforcement is inactive for this session."
    fi
    cd_session_context "$ctx"
    ;;

  *)
    exit 0
    ;;
esac
