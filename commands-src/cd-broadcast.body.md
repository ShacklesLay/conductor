Request: `$ARGUMENTS`

`cd-broadcast` is now unified into `cd-notify` over Orca's native mailbox (`orca orchestration send --type status --body-file <file> --json`), preserving the size/pointer gate and `.conductor/notify-log.jsonl` audit trail.

Run in ONE call (write multiline text to a temp file and pass `--body-file` if needed):

```bash
# Broadcast to all active branches:
bash "@@PLUGIN_ROOT@@/scripts/cd-tmux.sh" notify --all-active "<message>"

# Or target specific branches (supports federated <project>/CD-NNN):
bash "@@PLUGIN_ROOT@@/scripts/cd-tmux.sh" notify --to "CD-AAA,CD-BBB" "<message>"
```

Report per target strictly from `DELIVERED` / `NOT-DELIVERED` lines and the exit code. **A partially-failed broadcast is not a successful broadcast** — never summarize a mixed batch as done. Never broadcast secrets.
