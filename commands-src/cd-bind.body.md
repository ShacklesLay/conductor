**If the binding result above did NOT print `bound this session to $ARGUMENTS`** (e.g. it was empty or showed an error), bind manually now: write `.conductor/bindings/@@SID@@.json` with content `{"session_id":"@@SID@@","role":"branch","branch_id":"$ARGUMENTS"}`, then set `.branches["$ARGUMENTS"].status` to `active`, `.bound_session_id` to `@@SID@@`, and `.engine` to `"@@ENGINE@@"` in `.conductor/registry.json`. (This session is still unbound, so these writes are allowed.)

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
