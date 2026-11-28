Present the live Orca + registry output above as a compact **Today View** grouped by Working / Idle-Done / Report Ready / Planned-Blocked, calling out `[STALE]` branches, `[LINGERING-TAB]` closed branches whose tab can be retired (`retire-branch --prune-merged`), or long-idle tabs.

Flag handling for `$ARGUMENTS`:
- `--all`: show all projects declared in persistent `.conductor/federation.yaml` plus any other live Orca worktrees with a `.conductor/`.
- `--json`: machine-readable JSON output for patrol/secretary scripts.
- `--unlock`: `touch .conductor/.firewall-off` (downgrades master write/read guard from deny to ask).
- `--lock`: `rm -f .conductor/.firewall-off` (restores strict enforcement).
