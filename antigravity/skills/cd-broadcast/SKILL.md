---
name: cd-broadcast
description: "Compatibility alias for cd-notify --all-active: push a one-way Orca mailbox message to multiple or all active branches (no reply returns)."
---

<!-- AUTO-GENERATED from commands-src/cd-broadcast.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — list live Orca targets.** Run:
```bash
bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-broadcast/scripts/cd-tmux.sh" list-panes 2>/dev/null || true
```

Request: `$ARGUMENTS`

`cd-broadcast` is now unified into `cd-notify` over Orca's native mailbox (`orca orchestration send --type status --body-file <file> --json`), preserving the size/pointer gate and `.conductor/notify-log.jsonl` audit trail.

Run in ONE call (write multiline text to a temp file and pass `--body-file` if needed):

```bash
# Broadcast to all active branches:
bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-broadcast/scripts/cd-tmux.sh" notify --all-active "<message>"

# Or target specific branches (supports federated <project>/CD-NNN):
bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-broadcast/scripts/cd-tmux.sh" notify --to "CD-AAA,CD-BBB" "<message>"
```

Report per target strictly from `DELIVERED` / `NOT-DELIVERED` lines and the exit code. **A partially-failed broadcast is not a successful broadcast** — never summarize a mixed batch as done. Never broadcast secrets.
