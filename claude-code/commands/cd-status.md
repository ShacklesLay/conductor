---
description: "Show live Conductor Today View driven directly by Orca (`orca worktree ps --json`) + registry.json; supports `--all` across federated sub-conductors (`.conductor/federation.yaml`), `--json`, and `--unlock`/`--lock`."
argument-hint: "[--all] [--json] [--unlock] [--lock]"
allowed-tools: ["Bash", "Read"]
---

<!-- AUTO-GENERATED from commands-src/cd-status.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

!`bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" status $ARGUMENTS 2>/dev/null || echo "No .conductor — run /cd-init."`

Present the live Orca + registry output above as a compact **Today View** grouped by Working / Idle-Done / Report Ready / Planned-Blocked, calling out `[STALE]` branches, `[LINGERING-TAB]` closed branches whose tab can be retired (`retire-branch --prune-merged`), or long-idle tabs.

Flag handling for `$ARGUMENTS`:
- `--all`: show all projects declared in persistent `.conductor/federation.yaml` plus any other live Orca worktrees with a `.conductor/`.
- `--json`: machine-readable JSON output for patrol/secretary scripts.
- `--unlock`: `touch .conductor/.firewall-off` (downgrades master write/read guard from deny to ask).
- `--lock`: `rm -f .conductor/.firewall-off` (restores strict enforcement).
