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
if [ "$ROLE" = "unbound" ] && [ "${CD_ROLE:-}" = "explainer" ]; then
  if printf '{"session_id":"%s","role":"explainer","branch_id":null}\n' "$CD_SID" > "$CD_DIR/bindings/$CD_SID.json" 2>/dev/null; then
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
    stale="$(jq -r --arg b "$BRANCH_ID" '.branches[$b].stale // false' "$CD_REGISTRY" 2>/dev/null || echo false)"
    title="$(jq -r --arg b "$BRANCH_ID" '.branches[$b].stable_title // empty' "$CD_REGISTRY" 2>/dev/null || true)"
    banner=""
    [ "$stale" = "true" ] && banner="⚠ YOUR BRIEF MAY BE STALE — the master snapshot advanced since this brief was written. Ask the master to refresh before relying on assumptions.

"
    ctx="${banner}You are Conductor branch ${BRANCH_ID}. Your ONLY context is the brief below. You cannot see the master session or sibling branches. Do not assume access to master history. Decisions you make here are not globally binding until confirmed in the master session. When done, the USER confirms completion, then run /conductor-cc:cd-complete.

Standing discipline: keep .conductor/branches/${BRANCH_ID}/wip.md current as you work — update it at every milestone (a decision made, a dead end ruled out, a step finished), in bullets, recording ONLY what the repo cannot reconstruct (decisions, dead ends + why, verbal agreements with the user, next step). A current wip.md makes a context-refresh near-free and survives any crash or rate-limit cutoff. (Enforced: a Stop hook blocks your turn-end with a reminder when wip.md lags your activity by 30+ minutes — updating immediately while context is warm costs almost nothing.)

=== BRANCH BRIEF ===
${brief:-（brief missing — ask the master to (re)create it）}${wip:+

=== YOUR SAVED WIP (your state from the last session — continue from here) ===
$wip}"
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
