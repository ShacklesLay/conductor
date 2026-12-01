---
name: cd-secretary
description: "Open (or focus) the fixed Conductor secretary CD-S01 — the persistent read-only multi-branch & federation coordinator that patrols cd-status --all, collects [DECISION_NEEDED] escalations, and relays user-approved directives."
---

<!-- AUTO-GENERATED from commands-src/cd-secretary.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — check if `CD-S01` secretary is already running:**
```bash
R="${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-secretary"; E="$(bash "$R/scripts/cd-tmux.sh" probe-env 2>/dev/null || echo none)"
echo "runtime: $E"
P="$(bash "$R/scripts/cd-tmux.sh" find-pane CD-S01 2>/dev/null)"
[ -n "$P" ] && echo "CD-S01 already live: ${P%%|*} (${P##*|})" || echo "CD-S01 not running"
```

The secretary (`CD-S01`, `[CD-S01][secretary] <project>`) is the project's **one fixed multi-branch coordinator**:
- **Read-only cross-branch & federated patrol** (exempt from read-firewall; reads `cd-status --all`, `federation.yaml`, `wip.md`, `ledger.md`, `brief.md`, and deliverables).
- **Decision aggregation & relay:** collects `[DECISION_NEEDED]` mailbox escalations into one batch queue for the user, and relays approved directives via `/cd-notify`.
- **Hard write-locked (enforced by hooks):** cannot edit business code, cannot edit Conductor master records (writes only `.conductor/branches/CD-S01/`), and never makes directional decisions on behalf of the user.

Run ONE call (reuses & focuses `CD-S01` if already live; otherwise opens `CD-S01` in its **own dedicated Orca sidebar workspace** `CD-S01 秘书 · <project>` by default):

```bash
bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-secretary/scripts/cd-tmux.sh" spawn-secretary "$ARGUMENTS"
```

Optional flags in `$ARGUMENTS`:
- `agy` / `codex` / `claude`: select engine (default `agy`).
- `--workspace <NAME>` / `--ws <NAME>` / `--workspace=<NAME>`: open/reuse a custom-named Orca sidebar workspace instead of `CD-S01 秘书 · <project>`.
- `--here` / `--same-workspace`: open in the current project workspace instead of a dedicated sidebar workspace.

Off Orca, run `CD_ROLE=secretary agy --dangerously-skip-permissions` (or `codex --dangerously-bypass-hook-trust`) in a terminal in the project root.
