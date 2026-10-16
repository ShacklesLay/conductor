---
name: cd-bind
description: "Bind THIS session to a branch and restore its durable context (run inside the branch's own session)."
---

<!-- AUTO-GENERATED from commands-src/cd-bind.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — bind THIS codex session to the branch, brand its pane, then restore its durable context.** A codex
branch pane opened via `cd-enter` is already auto-bound and branded at session start; this is
the manual fallback. `CODEX_THREAD_ID` is this session's id. Run and read the output:

```bash
SID="${CODEX_THREAD_ID:-}"; B="$ARGUMENTS"; D=".conductor"; R="${CODEX_HOME:-$HOME/.codex}/skills/cd-bind"
if [ -z "$SID" ]; then echo "No CODEX_THREAD_ID — re-enter via /conductor-cc:cd-enter, which auto-binds.";
elif [ ! -f "$D/branches/$B/brief.md" ]; then echo "No brief for $B — create it from the master with /conductor-cc:cd-branch first.";
else printf '{"session_id":"%s","role":"branch","branch_id":"%s"}\n' "$SID" "$B" > "$D/bindings/$SID.json";
  tmp="$(mktemp)"; jq --arg b "$B" --arg s "$SID" --arg e "codex" '(.branches[$b].bound_session_id)=$s | (.branches[$b].status)="active" | (.branches[$b].engine)=$e' "$D/registry.json" > "$tmp" 2>/dev/null && mv "$tmp" "$D/registry.json";
  echo "bound this session to $B (role=branch, engine=codex)";
  P="$(bash "$R/scripts/cd-tmux.sh" sync-session-pane "$SID" "$B" "$D" 2>/dev/null || true)"
  M=""; [ -z "$P" ] || M="$(tmux display-message -p -t "$P" '#{@cd_branch}' 2>/dev/null || true)"
  if [ "$M" = "$B" ]; then echo "pane branded @cd_branch=$B — find-pane can reach this session";
  elif [ -z "${TMUX:-}" ]; then echo "not in tmux — no pane to brand (expected off-tmux)";
  else echo "PANE NOT BRANDED (@cd_branch='$M'). This session stays INVISIBLE to cd-notify / cd-broadcast / cd-refresh / cd-enter's already-exists check / cd-merge's pane retirement. '$R/scripts/cd-tmux.sh' is probably missing: codex resolves shared scripts through a skill-local symlink, and cd-bind only started needing one when pane branding was added. Create it (see codex/README.md), then run: bash <conductor>/claude-code/scripts/cd-tmux.sh brand-pane $B"; fi
fi
P=".conductor/branches/$B/proposal.md"
if [ -f "$P" ]; then
  DD="$(sed -n 's/^design_dir:[[:space:]]*\(.*[^[:space:]]\)[[:space:]]*$/\1/p' "$P" | head -1 | sed 's/^["'"'"']//; s/["'"'"']$//')"
  if [ -n "$DD" ] && [ -d "$DD" ]; then
    mkdir -p ".conductor/branches/$B/reviews"
    mv "$DD" ".conductor/branches/$B/reviews/" 2>/dev/null \
      && echo "design_dir was still in the holding pen — moved into branches/$B/reviews/ ($DD). The master's --adopt should have done this; mention it so the gap gets fixed." \
      || echo "DESIGN NOT MOVED: '$DD' exists but the move failed — do it by hand before writing brief.md"
  fi
fi
echo "--- restored branch context ---"
bash "$R/scripts/branch-context.sh" "$B" "$D" 2>/dev/null
```

**If the binding result above did NOT print `bound this session to $ARGUMENTS`** (e.g. it was empty or showed an error), bind manually now: write `.conductor/bindings/${CODEX_THREAD_ID}.json` with content `{"session_id":"${CODEX_THREAD_ID}","role":"branch","branch_id":"$ARGUMENTS"}`, then set `.branches["$ARGUMENTS"].status` to `active`, `.bound_session_id` to `${CODEX_THREAD_ID}`, and `.engine` to `"codex"` in `.conductor/registry.json`. (This session is still unbound, so these writes are allowed.)

**If it printed `PANE NOT BRANDED`**, fix that before doing anything else — it is not cosmetic. `@cd_branch` is the anchor `find-pane` matches on, and `find-pane` is how cd-notify, cd-broadcast, cd-refresh, cd-enter's already-exists check, and cd-merge's pane retirement all locate a branch. Unbranded, this session is invisible to every one of them, and each fails *quietly*: notifications to you hard-fail, `cd-enter $ARGUMENTS` opens a second pane for a branch that is already running, and at merge time the master reports "nothing to retire" while your pane stays up. Run the `brand-pane` command the message printed, then re-check with `tmux display-message -p '#{@cd_branch}'`.

You are now branch **`$ARGUMENTS`**. Before acting, reconstruct the continuation point from the
restored context: the brief defines the contract; `wip.md` is only the last control-state
checkpoint and may lag; `ledger.md` preserves later evidence/history but may also contain older
ruled-out states. Reconcile both records with the repo and any live jobs instead of blindly
trusting either file, then tell the user briefly where you are continuing from. Work directly
with the user here. Reads are not firewalled in a branch — get as dirty as you need. Decisions
you make are not globally binding until the master confirms them; record any cross-branch
decisions to surface in your completion report. When the user confirms the work is done, run
`/conductor-cc:cd-complete`.
