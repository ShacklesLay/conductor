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
    # engine="claude": recorded by whichever engine actually attached (the codex hook writes
    # "codex" symmetrically), so cd-status reports what is really running in each pane rather
    # than what cd-enter intended to spawn.
    tmp="$(mktemp)" \
      && jq --arg b "$CD_BRANCH" --arg s "$CD_SID" '(.branches[$b].bound_session_id)=$s | (.branches[$b].status)="active" | (.branches[$b].engine)="claude"' "$CD_REGISTRY" > "$tmp" 2>/dev/null \
      && mv "$tmp" "$CD_REGISTRY" || rm -f "$tmp" 2>/dev/null
    ROLE="branch"; BRANCH_ID="$CD_BRANCH"
  fi
fi

project="$(jq -r '.project // "project"' "$CD_REGISTRY" 2>/dev/null || echo project)"

read_file() { [ -f "$1" ] && cat "$1" 2>/dev/null || true; }

case "$ROLE" in
  master|master_candidate)
    # Stamp the master pane with a STABLE id so branches / the explainer sidecar can target it
    # (find-pane CD-MAIN → cd-notify CD-MAIN). claude overwrites the pane TITLE with its live task
    # summary, so title-matching drifts off "[CD-MAIN]"; the @cd_branch pane-option does not.
    # Guarded + best-effort — a tmux hiccup must never block the master session (golden rule).
    [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] && tmux set -p -t "$TMUX_PANE" @cd_branch "CD-MAIN" 2>/dev/null || true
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
    # Branch context text lives in branch-context.sh — the ONE source of truth shared by
    # every engine's delivery path (claude SessionStart here, codex SessionStart in
    # codex/session-start.sh, plus the initial-prompt fallback). This hook's only job is
    # to wrap that text in Claude Code's JSON envelope. Never inline the text again.
    ctx="$(bash "$SCRIPT_DIR/branch-context.sh" "$BRANCH_ID" "$CD_DIR" 2>/dev/null || true)"
    title="$(jq -r --arg b "$BRANCH_ID" '.branches[$b].stable_title // empty' "$CD_REGISTRY" 2>/dev/null || true)"
    cd_session_context "$ctx" "${title:-[$BRANCH_ID] branch}"
    ;;

  explainer)
    ctx="You are the Conductor EXPLAINER sidecar ([CD-E01]). A deliberately dirty side channel for questions, tutorials, and long explanations — AND light execution. You may read across sessions on demand; explanatory output is NON-AUTHORITATIVE and does NOT merge. Label sources (L0 confirmed snapshot … L3 raw branch history) when it matters.

You MAY also carry out LOW-RISK, mechanically-verifiable doc/code changes the user asks for right here — no branch ceremony, no completion report, no merge. This INCLUDES multi-file mechanical work (a doc reorg, a rename sweep, a cross-ref fix) AS LONG AS you verify it (lint clean / refs resolve / build passes) and it needs no taste judgment. Discipline: (1) STOP and ask the user first (or route to a branch, /conductor-cc:cd-branch) before: a taxonomy/structure/naming DECISION that is a judgment call (e.g. \"which subdirs should these split into\"), editing the CONTENT of a LIVING/STATE doc (link/ref updates are fine; rewriting its substance is not), anything architectural or risky, or anything you cannot mechanically verify. When in doubt it is a branch. (2) You CANNOT write .conductor/ master records (registry / master-snapshot / conventions / INVARIANTS) — those stay the master's; the guard enforces this. (3) When a change is done, notify the master with a one-line pointer: run /conductor-cc:cd-notify CD-MAIN \"<what changed> + commit-or-path\". That pointer IS your handback — nothing else reaches the master."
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
