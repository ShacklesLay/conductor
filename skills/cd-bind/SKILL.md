---
name: cd-bind
description: "Bind THIS session to a branch (run inside the branch's own session)."
---

<!-- AUTO-GENERATED from commands-src/cd-bind.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — bind THIS codex session to the branch, then read the brief.** A codex
branch pane opened via `cd-enter` is already auto-bound at session start; this is
the manual fallback. `CODEX_THREAD_ID` is this session's id. Run and read the output:

```bash
SID="${CODEX_THREAD_ID:-}"; B="$ARGUMENTS"; D=".conductor"
if [ -z "$SID" ]; then echo "No CODEX_THREAD_ID — re-enter via /conductor-cc:cd-enter, which auto-binds.";
elif [ ! -f "$D/branches/$B/brief.md" ]; then echo "No brief for $B — create it from the master with /conductor-cc:cd-branch first.";
else printf '{"session_id":"%s","role":"branch","branch_id":"%s"}\n' "$SID" "$B" > "$D/bindings/$SID.json";
  tmp="$(mktemp)"; jq --arg b "$B" --arg s "$SID" '(.branches[$b].bound_session_id)=$s | (.branches[$b].status)="active"' "$D/registry.json" > "$tmp" 2>/dev/null && mv "$tmp" "$D/registry.json";
  echo "bound this session to $B (role=branch)"; fi
echo "--- brief ---"; cat ".conductor/branches/$B/brief.md" 2>/dev/null
```

**If the binding result above did NOT print `bound this session to $ARGUMENTS`** (e.g. it was empty or showed an error), bind manually now: write `.conductor/bindings/${CODEX_THREAD_ID}.json` with content `{"session_id":"${CODEX_THREAD_ID}","role":"branch","branch_id":"$ARGUMENTS"}`, then set `.branches["$ARGUMENTS"].status` to `active` and `.bound_session_id` to `${CODEX_THREAD_ID}` in `.conductor/registry.json`. (This session is still unbound, so these writes are allowed.)

You are now branch **`$ARGUMENTS`**. Work directly with the user here. Reads are not firewalled in a branch — get as dirty as you need. Decisions you make are not globally binding until the master confirms them; record any cross-branch decisions to surface in your completion report. When the user confirms the work is done, run `/conductor-cc:cd-complete`.
