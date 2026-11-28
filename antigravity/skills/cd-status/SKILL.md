---
name: cd-status
description: "Show live Conductor Today View driven directly by Orca (`orca worktree ps --json`) + registry.json; supports `--all` across federated sub-conductors (`.conductor/federation.yaml`), `--json`, and `--unlock`/`--lock`."
---

<!-- AUTO-GENERATED from commands-src/cd-status.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — query live Orca runtime + Conductor registry** (pass `--all` for federated projects in `.conductor/federation.yaml`, or `--json` for raw output):

```bash
bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-status/scripts/cd-tmux.sh" status $ARGUMENTS
```

Present the live Orca + registry output above as a compact **Today View** grouped by Working / Idle-Done / Report Ready / Planned-Blocked, calling out `[STALE]` branches, `[LINGERING-TAB]` closed branches whose tab can be retired (`retire-branch --prune-merged`), or long-idle tabs.

Flag handling for `$ARGUMENTS`:
- `--all`: show all projects declared in persistent `.conductor/federation.yaml` plus any other live Orca worktrees with a `.conductor/`.
- `--json`: machine-readable JSON output for patrol/secretary scripts.
- `--unlock`: `touch .conductor/.firewall-off` (downgrades master write/read guard from deny to ask).
- `--lock`: `rm -f .conductor/.firewall-off` (restores strict enforcement).
