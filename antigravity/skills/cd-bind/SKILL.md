---
name: cd-bind
description: "Bind THIS session to a branch (or secretary CD-S01), enforce the [CD-NNN] Orca title prefix, and restore its durable context."
---

<!-- AUTO-GENERATED from commands-src/cd-bind.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — bind THIS session, enforce `[CD-NNN]` Orca title, and restore durable context.** Run:

```bash
B="$ARGUMENTS"; D=".conductor"; R="${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-bind"
SID="$(bash "$R/scripts/cd-tmux.sh" session-id 2>/dev/null || true)"
if [ -z "$SID" ]; then echo "No conversationId — re-enter via /cd-enter."
elif [ "$B" = "secretary" ] || [ "$B" = "CD-S01" ]; then
  mkdir -p "$D/bindings" "$D/branches/CD-S01"
  printf '{"session_id":"%s","role":"secretary","branch_id":"CD-S01"}\n' "$SID" > "$D/bindings/$SID.json"
  bash "$R/scripts/cd-tmux.sh" sync-session-pane "$SID" CD-S01 "$D" >/dev/null 2>&1 || true
  echo "bound this session to CD-S01 (role=secretary, engine=agy)"
  bash "$R/scripts/secretary-context.sh"
elif [ ! -f "$D/branches/$B/brief.md" ]; then echo "No brief for $B — create it from master with /cd-branch first."
else
  mkdir -p "$D/bindings"
  printf '{"session_id":"%s","role":"branch","branch_id":"%s"}\n' "$SID" "$B" > "$D/bindings/$SID.json"
  tmp="$(mktemp)"; jq --arg b "$B" --arg s "$SID" --arg e "agy" '(.branches[$b].bound_session_id)=$s | (.branches[$b].status)="active" | (.branches[$b].engine)=$e' "$D/registry.json" > "$tmp" 2>/dev/null && mv "$tmp" "$D/registry.json"
  echo "bound this session to $B (role=branch, engine=agy)"
  bash "$R/scripts/cd-tmux.sh" sync-session-pane "$SID" "$B" "$D" >/dev/null 2>&1 || true
  P=".conductor/branches/$B/proposal.md"
  if [ -f "$P" ]; then
    DD="$(sed -n 's/^design_dir:[[:space:]]*\(.*[^[:space:]]\)[[:space:]]*$/\1/p' "$P" | head -1 | sed 's/^["'"'"']//; s/["'"'"']$//')"
    if [ -n "$DD" ] && [ -d "$DD" ]; then
      mkdir -p ".conductor/branches/$B/reviews"
      mv "$DD" ".conductor/branches/$B/reviews/" 2>/dev/null && echo "design_dir moved into branches/$B/reviews/ ($DD)"
    fi
  fi
  echo "--- restored branch context ---"
  bash "$R/scripts/branch-context.sh" "$B" "$D" 2>/dev/null
fi
```

If Step 0 did not print `bound this session to $ARGUMENTS`, write `.conductor/bindings/$(bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-bind/scripts/cd-tmux.sh" session-id).json` (`{"session_id":"$(bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-bind/scripts/cd-tmux.sh" session-id)","role":"branch","branch_id":"$ARGUMENTS"}`), update `.branches["$ARGUMENTS"]` (`status="active"`, `bound_session_id="$(bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-bind/scripts/cd-tmux.sh" session-id)"`, `engine="agy"`) in `.conductor/registry.json`, and run `bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-bind/scripts/cd-tmux.sh" brand-pane "$ARGUMENTS"` so the Orca tab carries the required `[CD-NNN]` title prefix.

You are now **`$ARGUMENTS`**. Reconcile `brief.md` + `ledger.md` + `wip.md` against actual repo/job state, state your continuation point briefly, and proceed with the user. When blocked on a user decision in a background tab, escalate `[DECISION_NEEDED]` to `secretary` (or `master`). When the user confirms completion, run `/cd-complete`.
