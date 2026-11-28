#!/usr/bin/env bash
# Codex SessionStart hook: give a codex-driven branch pane exactly the context a
# Claude-driven one gets.
#
# It is deliberately THIN. All context text comes from claude-code/scripts/branch-context.sh
# (the engine-neutral SoT); this script only does the codex-specific parts:
#   1. parse codex's stdin hook JSON (session_id / cwd)
#   2. auto-bind the session to CD_BRANCH (same bindings/<session_id>.json the claude side uses —
#      codex passes session_id on stdin, so that mechanism carries over unchanged)
#   3. wrap the text in the SessionStart envelope, which codex implements with the same
#      schema as Claude Code (hookSpecificOutput.additionalContext)
#
# INSTALLATION NOTE: codex hooks are configured at the codex HOME level ($CODEX_HOME/hooks.json),
# so this fires for EVERY codex session on the machine. It must therefore be a silent no-op
# outside a conductor branch pane — hence the early exits below. Golden rule inherited from the
# claude hooks: always exit 0, never block a session over a missing/unreadable file.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BRANCH_CONTEXT="$SCRIPT_DIR/../claude-code/scripts/branch-context.sh"

INPUT="$(cat 2>/dev/null || true)"
sid="$(printf '%s' "$INPUT" | jq -r '.session_id // empty' 2>/dev/null || true)"
cwd="$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null || true)"
source="$(printf '%s' "$INPUT" | jq -r '.source // empty' 2>/dev/null || true)"

# CD_ROLE=explainer (no CD_BRANCH) -> the fixed dirty-questions sidecar (CD-E01).
if [ -z "${CD_BRANCH:-}" ] && [ "${CD_ROLE:-}" = "explainer" ]; then
  xdir=""
  d="${cwd:-$PWD}"
  while [ -n "$d" ] && [ "$d" != "/" ]; do
    [ -d "$d/.conductor" ] && { xdir="$d/.conductor"; break; }
    d="$(dirname "$d")"
  done
  [ -n "$xdir" ] || exit 0
  if [ -n "$sid" ]; then
    mkdir -p "$xdir/bindings" 2>/dev/null
    printf '{"session_id":"%s","role":"explainer","branch_id":"CD-E01"}\n' "$sid" \
      > "$xdir/bindings/$sid.json" 2>/dev/null || true
    bash "$SCRIPT_DIR/../claude-code/scripts/cd-tmux.sh" sync-session-pane "$sid" CD-E01 "$xdir" >/dev/null 2>&1 || true
  fi
  xctx="$(bash "$SCRIPT_DIR/../claude-code/scripts/explainer-context.sh" 2>/dev/null || true)"
  [ -n "$xctx" ] || exit 0
  printf '%s' "$xctx" | jq -Rsc \
    '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:.}}' 2>/dev/null || exit 0
  exit 0
fi

# CD_ROLE=secretary or CD_BRANCH=CD-S01 -> fixed multi-branch coordinator (CD-S01).
if [ "${CD_ROLE:-}" = "secretary" ] || [ "${CD_BRANCH:-}" = "CD-S01" ]; then
  sdir=""
  d="${cwd:-$PWD}"
  while [ -n "$d" ] && [ "$d" != "/" ]; do
    [ -d "$d/.conductor" ] && { sdir="$d/.conductor"; break; }
    d="$(dirname "$d")"
  done
  [ -n "$sdir" ] || exit 0
  if [ -n "$sid" ]; then
    mkdir -p "$sdir/bindings" "$sdir/branches/CD-S01" 2>/dev/null
    printf '{"session_id":"%s","role":"secretary","branch_id":"CD-S01"}\n' "$sid" \
      > "$sdir/bindings/$sid.json" 2>/dev/null || true
    bash "$SCRIPT_DIR/../claude-code/scripts/cd-tmux.sh" sync-session-pane "$sid" CD-S01 "$sdir" >/dev/null 2>&1 || true
  fi
  sctx="$(bash "$SCRIPT_DIR/../claude-code/scripts/secretary-context.sh" 2>/dev/null || true)"
  [ -n "$sctx" ] || exit 0
  printf '%s' "$sctx" | jq -Rsc \
    '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:.}}' 2>/dev/null || exit 0
  exit 0
fi

# Locate .conductor by walking up from the session cwd.
CD_DIR=""
d="${cwd:-$PWD}"
while [ -n "$d" ] && [ "$d" != "/" ]; do
  [ -d "$d/.conductor" ] && { CD_DIR="$d/.conductor"; break; }
  d="$(dirname "$d")"
done
[ -n "$CD_DIR" ] || exit 0

# Existing masters also need a pane stamp, including CLI views of daemon sessions.
if [ -n "$sid" ] && [ "$(jq -r '.master.session_id // empty' "$CD_DIR/registry.json" 2>/dev/null)" = "$sid" ]; then
  bash "$SCRIPT_DIR/../claude-code/scripts/cd-tmux.sh" sync-session-pane "$sid" CD-MAIN "$CD_DIR" >/dev/null 2>&1 || true
  exit 0
fi

# Reuse an existing binding or, after a resume changes session_id, recover from
# cd-enter's stable tmux pane anchor. The shared resolver deliberately refuses
# pane recovery while this session could still be master_candidate.
branch_id="$(
  bash "$SCRIPT_DIR/../claude-code/scripts/session-branch-id.sh" \
    "$CD_DIR" "${CD_BRANCH:-}" "$sid" "$source" 2>/dev/null || true
)"
if [ -z "$branch_id" ]; then
  # Preserve explicit sidecar/dispatch bindings; only unbound threads clear old marks.
  if [ ! -f "$CD_DIR/bindings/$sid.json" ]; then
    bash "$SCRIPT_DIR/../claude-code/scripts/cd-tmux.sh" clear-session-pane "$sid" >/dev/null 2>&1 || true
  fi
  exit 0
fi

# Auto-bind, mirroring scripts/session-start.sh. Best-effort: a failed bind still injects
# context below, so the branch is usable even if the registry write loses a race.
if [ -n "$sid" ]; then
  mkdir -p "$CD_DIR/bindings" 2>/dev/null
  printf '{"session_id":"%s","role":"branch","branch_id":"%s"}\n' "$sid" "$branch_id" \
    > "$CD_DIR/bindings/$sid.json" 2>/dev/null || true
  tmp="$(mktemp)" \
    && jq --arg b "$branch_id" --arg s "$sid" \
         '(.branches[$b].bound_session_id)=$s | (.branches[$b].status)="active" | (.branches[$b].engine)="codex"' \
         "$CD_DIR/registry.json" > "$tmp" 2>/dev/null \
    && mv "$tmp" "$CD_DIR/registry.json" || rm -f "$tmp" 2>/dev/null
fi

bash "$SCRIPT_DIR/../claude-code/scripts/cd-tmux.sh" sync-session-pane "$sid" "$branch_id" "$CD_DIR" >/dev/null 2>&1 || true

ctx="$(bash "$BRANCH_CONTEXT" "$branch_id" "$CD_DIR" 2>/dev/null || true)"
[ -n "$ctx" ] || exit 0

# Keep the full context off argv: a long branch ledger can exceed the OS's
# per-argument size limit, silently leaving a bound session without its brief.
printf '%s' "$ctx" | jq -Rsc \
  '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:.}}' 2>/dev/null \
  || exit 0
exit 0
