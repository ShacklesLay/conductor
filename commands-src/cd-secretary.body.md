The secretary (`CD-S01`, `[CD-S01][secretary] <project>`) is the project's **one fixed multi-branch coordinator**:
- **Read-only cross-branch & federated patrol** (exempt from read-firewall; reads `cd-status --all`, `federation.yaml`, `wip.md`, `ledger.md`, `brief.md`, and deliverables).
- **Decision aggregation & relay:** collects `[DECISION_NEEDED]` mailbox escalations into one batch queue for the user, and relays approved directives via `/cd-notify`.
- **Hard write-locked (enforced by hooks):** cannot edit business code, cannot edit Conductor master records (writes only `.conductor/branches/CD-S01/`), and never makes directional decisions on behalf of the user.

Run ONE call (reuses & focuses `CD-S01` if already live, otherwise opens a new tab in the current Orca workspace):

```bash
bash "@@PLUGIN_ROOT@@/scripts/cd-tmux.sh" spawn-secretary "$ARGUMENTS"
```

Off Orca, run `CD_ROLE=secretary agy --dangerously-skip-permissions` (or `codex --dangerously-bypass-hook-trust`) in a terminal in the project root.
