#!/usr/bin/env bash
# Antigravity CLI (agy) SessionStart hook: bind branch/explainer sessions and
# inject canonical Conductor context via injectSteps[0].systemMessage.systemMessage.
#
# Always prints valid JSON ({} on no-op) and exits 0 so non-Conductor agy sessions
# are never blocked or slowed down.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-agy.sh
. "$SCRIPT_DIR/lib-agy.sh"

emit_noop() {
  printf '{}\n'
  exit 0
}

emit_system_message() {
  local text="${1:-}"
  [ -n "$text" ] || emit_noop
  printf '%s' "$text" | jq -Rsc '{injectSteps:[{systemMessage:{systemMessage:.}}]}' 2>/dev/null || emit_noop
  exit 0
}

[ -n "$CD_DIR" ] || emit_noop

# CD_ROLE=explainer (no CD_BRANCH) -> fixed dirty-questions sidecar (CD-E01)
if [ -z "${CD_BRANCH:-}" ] && { [ "${CD_ROLE:-}" = "explainer" ] || [ "$ROLE" = "explainer" ]; }; then
  if [ -n "$CD_SID" ]; then
    mkdir -p "$CD_DIR/bindings" 2>/dev/null || true
    jq -nc --arg sid "$CD_SID" '{session_id:$sid, role:"explainer", branch_id:"CD-E01"}' \
      > "$CD_DIR/bindings/$CD_SID.json" 2>/dev/null || true
    CD_SID="$CD_SID" bash "$CD_CORE_SCRIPTS/cd-tmux.sh" sync-session-pane "$CD_SID" "CD-E01" "$CD_DIR" >/dev/null 2>&1 || true
  fi
  xctx="$(bash "$CD_CORE_SCRIPTS/explainer-context.sh" 2>/dev/null || true)"
  emit_system_message "$xctx"
fi

# CD_ROLE=secretary -> fixed multi-branch coordinator (CD-S01)
if [ "${CD_ROLE:-}" = "secretary" ] || [ "${CD_BRANCH:-}" = "CD-S01" ] || [ "$ROLE" = "secretary" ]; then
  if [ -n "$CD_SID" ]; then
    mkdir -p "$CD_DIR/bindings" "$CD_DIR/branches/CD-S01" 2>/dev/null || true
    jq -nc --arg sid "$CD_SID" '{session_id:$sid, role:"secretary", branch_id:"CD-S01"}' \
      > "$CD_DIR/bindings/$CD_SID.json" 2>/dev/null || true
    CD_SID="$CD_SID" bash "$CD_CORE_SCRIPTS/cd-tmux.sh" sync-session-pane "$CD_SID" "CD-S01" "$CD_DIR" >/dev/null 2>&1 || true
  fi
  sctx="$(bash "$CD_CORE_SCRIPTS/secretary-context.sh" 2>/dev/null || true)"
  emit_system_message "$sctx"
fi

# Existing master also needs Orca/tmux session-pane sync
if [ -n "$CD_SID" ] && [ -f "$CD_REGISTRY" ] && [ "$(jq -r '.master.session_id // empty' "$CD_REGISTRY" 2>/dev/null)" = "$CD_SID" ]; then
  CD_SID="$CD_SID" bash "$CD_CORE_SCRIPTS/cd-tmux.sh" sync-session-pane "$CD_SID" CD-MAIN "$CD_DIR" >/dev/null 2>&1 || true
  emit_noop
fi

# Resolve branch_id via binding / CD_BRANCH / Orca or tmux resume recovery
branch_id="$(
  bash "$CD_CORE_SCRIPTS/session-branch-id.sh" \
    "$CD_DIR" "${CD_BRANCH:-}" "$CD_SID" "startup" 2>/dev/null || true
)"

if [ -z "$branch_id" ]; then
  if [ -n "$CD_SID" ] && [ ! -f "$CD_DIR/bindings/$CD_SID.json" ]; then
    CD_SID="$CD_SID" bash "$CD_CORE_SCRIPTS/cd-tmux.sh" clear-session-pane "$CD_SID" >/dev/null 2>&1 || true
  fi
  emit_noop
fi

# Auto-bind branch session & record engine=agy in registry.json
if [ -n "$CD_SID" ]; then
  mkdir -p "$CD_DIR/bindings" 2>/dev/null || true
  jq -nc --arg sid "$CD_SID" --arg b "$branch_id" '{session_id:$sid, role:"branch", branch_id:$b}' \
    > "$CD_DIR/bindings/$CD_SID.json" 2>/dev/null || true
  if [ -f "$CD_REGISTRY" ]; then
    tmp="$(mktemp)" \
      && jq --arg b "$branch_id" --arg s "$CD_SID" \
           '(.branches[$b].bound_session_id)=$s | (.branches[$b].status)="active" | (.branches[$b].engine)="agy"' \
           "$CD_REGISTRY" > "$tmp" 2>/dev/null \
      && mv "$tmp" "$CD_REGISTRY" || rm -f "$tmp" 2>/dev/null
  fi
  CD_SID="$CD_SID" bash "$CD_CORE_SCRIPTS/cd-tmux.sh" sync-session-pane "$CD_SID" "$branch_id" "$CD_DIR" >/dev/null 2>&1 || true
fi

ctx="$(bash "$CD_CORE_SCRIPTS/branch-context.sh" "$branch_id" "$CD_DIR" 2>/dev/null || true)"
emit_system_message "$ctx"
