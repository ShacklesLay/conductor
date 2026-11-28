#!/usr/bin/env bash
# SessionStart hook: inject role-appropriate context, enforcing isolation.
#   master    -> master-snapshot + Today View
#   branch    -> its brief + durable branch-local state (never master/siblings)
#   explainer -> non-authoritative sidecar note
#   unbound   -> guidance (esp. after /clear)
# Never blocks; emits additionalContext + sessionTitle or stays silent.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

[ "$ROLE" = "none" ] && exit 0

# Auto-bind: /conductor-cc:cd-enter spawns branch panes with CD_BRANCH=<id> in the env.
# Binding here (before role dispatch) means the very first SessionStart already injects the
# durable branch context AND the sessionTitle — the session renames itself to the branch's stable title with
# no manual /conductor-cc:cd-bind step.
# CD_ROLE=explainer spawns the fixed dirty-questions sidecar — no brief required.
# branch_id is pinned to the explainer's fixed id "CD-E01" (NOT null): pretooluse-guard RULE C
# allows a branch/explainer to write only branches/$BRANCH_ID/*, so a null id degenerated to
# branches//* and hard-denied the explainer write access to its own .conductor/branches/CD-E01/
# workspace. role stays "explainer" (the case dispatch below + the Stop nudge key off role, not
# branch_id), so this only fixes the guard's allow-pattern without making the explainer a branch.
if { [ "$ROLE" = "unbound" ] || [ "$ROLE" = "master_candidate" ]; } && [ "${CD_ROLE:-}" = "explainer" ]; then
  mkdir -p "$CD_DIR/bindings" 2>/dev/null || true
  if printf '{"session_id":"%s","role":"explainer","branch_id":"CD-E01"}\n' "$CD_SID" > "$CD_DIR/bindings/$CD_SID.json" 2>/dev/null; then
    ROLE="explainer"; BRANCH_ID="CD-E01"
  fi
fi

if { [ "$ROLE" = "unbound" ] || [ "$ROLE" = "master_candidate" ] || [ "$ROLE" = "secretary" ]; } && { [ "${CD_ROLE:-}" = "secretary" ] || [ "${CD_BRANCH:-}" = "CD-S01" ]; }; then
  mkdir -p "$CD_DIR/bindings" "$CD_DIR/branches/CD-S01" 2>/dev/null || true
  if [ -n "$CD_SID" ] && [ ! -f "$CD_DIR/bindings/$CD_SID.json" ]; then
    printf '{"session_id":"%s","role":"secretary","branch_id":"CD-S01"}\n' "$CD_SID" > "$CD_DIR/bindings/$CD_SID.json" 2>/dev/null || true
  fi
  ROLE="secretary"; BRANCH_ID="CD-S01"
fi

requested_branch=""
if [ "$ROLE" = "unbound" ]; then
  requested_branch="$(
    bash "$SCRIPT_DIR/session-branch-id.sh" "$CD_DIR" "${CD_BRANCH:-}" "$CD_SID" "$CD_SOURCE" \
      2>/dev/null || true
  )"
fi
if [ "$ROLE" = "unbound" ] && [ -n "$requested_branch" ]; then
  if printf '{"session_id":"%s","role":"branch","branch_id":"%s"}\n' "$CD_SID" "$requested_branch" > "$CD_DIR/bindings/$CD_SID.json" 2>/dev/null; then
    # engine="claude": recorded by whichever engine actually attached (the codex hook writes
    # "codex" symmetrically), so cd-status reports what is really running in each pane rather
    # than what cd-enter intended to spawn.
    tmp="$(mktemp)" \
      && jq --arg b "$requested_branch" --arg s "$CD_SID" '(.branches[$b].bound_session_id)=$s | (.branches[$b].status)="active" | (.branches[$b].engine)="claude"' "$CD_REGISTRY" > "$tmp" 2>/dev/null \
      && mv "$tmp" "$CD_REGISTRY" || rm -f "$tmp" 2>/dev/null
    ROLE="branch"; BRANCH_ID="$requested_branch"
  fi
fi

project="$(jq -r '.project // "project"' "$CD_REGISTRY" 2>/dev/null || echo project)"

if [ "$ROLE" = unbound ]; then
  bash "$SCRIPT_DIR/cd-tmux.sh" clear-session-pane "$CD_SID" >/dev/null 2>&1 || true
fi

read_file() { [ -f "$1" ] && cat "$1" 2>/dev/null || true; }

case "$ROLE" in
  master|master_candidate)
    # Stamp only an already-bound master. A master_candidate is merely the first
    # unbound session seen while registry.master.session_id is empty; stamping it
    # would corrupt a resumed branch pane's durable anchor. cd-init writes CD-MAIN
    # after it actually adopts the session as master.
    if [ "$ROLE" = "master" ]; then
      bash "$SCRIPT_DIR/cd-tmux.sh" sync-session-pane "$CD_SID" CD-MAIN "$CD_DIR" >/dev/null 2>&1 || true
    fi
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
    bash "$SCRIPT_DIR/cd-tmux.sh" sync-session-pane "$CD_SID" "$BRANCH_ID" "$CD_DIR" >/dev/null 2>&1 || true
    ctx="$(bash "$SCRIPT_DIR/branch-context.sh" "$BRANCH_ID" "$CD_DIR" 2>/dev/null || true)"
    title="$(jq -r --arg b "$BRANCH_ID" '.branches[$b].stable_title // empty' "$CD_REGISTRY" 2>/dev/null || true)"
    case "$title" in
      *"[$BRANCH_ID]"*) ;;
      "") title="[$BRANCH_ID] branch" ;;
      *)  title="[$BRANCH_ID] $title" ;;
    esac
    cd_session_context "$ctx" "$title"
    ;;

  explainer)
    bash "$SCRIPT_DIR/cd-tmux.sh" sync-session-pane "$CD_SID" CD-E01 "$CD_DIR" >/dev/null 2>&1 || true
    ctx="$(bash "$SCRIPT_DIR/explainer-context.sh" 2>/dev/null || true)"
    cd_session_context "$ctx" "[CD-E01][sidecar][explainer] Dirty questions"
    ;;

  secretary)
    bash "$SCRIPT_DIR/cd-tmux.sh" sync-session-pane "$CD_SID" CD-S01 "$CD_DIR" >/dev/null 2>&1 || true
    ctx="$(bash "$SCRIPT_DIR/secretary-context.sh" 2>/dev/null || true)"
    cd_session_context "$ctx" "[CD-S01][secretary] $project"
    ;;

  unbound)
    if [ "$CD_SOURCE" = "clear" ]; then
      ctx="Conductor: this session is UNBOUND after /clear (its session id changed). If this is the master control room, run /conductor-cc:cd-init to re-adopt the existing registry. If this is branch CD-XXX, run /conductor-cc:cd-bind CD-XXX to re-attach (its brief, ledger, and saved wip will be restored and reconciled)."
    else
      ctx="Conductor: this session is not bound to a role in this project. Run /conductor-cc:cd-init if it should be the master, or /conductor-cc:cd-bind <branch-id> if it is a branch. Until then, Conductor enforcement is inactive for this session."
    fi
    cd_session_context "$ctx"
    ;;

  *)
    exit 0
    ;;
esac
