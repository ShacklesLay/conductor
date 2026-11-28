> **REFERENCE** · status: **keep** · origin: Conductor v2 Orca-native migration

# Legacy tmux Runtime Notes (Archived Fallback)

> Conductor v2 is **Orca-native** (new tabs in the current Orca workspace by default, `orca orchestration send` mailbox delivery, live `orca worktree ps --json` addressing & status). For headless/non-Orca environments, `claude-code/scripts/cd-tmux.sh` retains low-level `tmux` fallback commands (`spawn-branch`, `find-pane`, `deliver`, `retire-branch`). Note that Orca-only subcommands (`notify`, `escalate`) require Orca; off-Orca tmux uses `cd-tmux.sh deliver` directly.

## Key tmux-only Behaviors (kept out of default prompts)

- **Pane identity (`@cd_branch` + `@cd_conductor`):** `tmux` panes are tagged with `@cd_branch` and physical `.conductor` path `@cd_conductor` via `cd-tmux.sh brand-pane` so Codex (which overwrites `pane_title` with cwd) remains findable and multi-conductor sessions do not cross-talk.
- **Anchor resolution (`session-pane.py`):** Under shared app servers, `$TMUX_PANE` may point to the launcher window; `spawn-branch` resolves the requesting session's real pane via `session-pane.py` before splitting.
- **Adaptive window layout (`relayout`):** ≤4 panes use `even-horizontal`; >4 panes switch to a two-row layout (master + `CD-E01` top, branches bottom).
- **PTY injection (`inject-message` / `composer-state`):** Off Orca, `cd-tmux.sh deliver` falls back to `tmux send-keys` with pre-flight empty-composer check (`pane_in_mode` + SGR-2 dim ghost-text stripping), delayed Enter + mandatory second bare Enter, and post-send screen verification (`rc=5/6/7`). In Orca, `orca orchestration send --type status --body-file <file> --json` replaces all PTY injection completely.
- **Manual fallback without Orca or tmux:** Open a terminal in the project directory, launch `agy --dangerously-skip-permissions` (or `codex --dangerously-bypass-hook-trust`), and run `/cd-bind <branch-id>`.
