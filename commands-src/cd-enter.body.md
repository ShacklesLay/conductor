A branch is a **separate user-interactive session** — do not do the branch's work in the master session.

**Workspace & engine options:**
- **Default (`--here`):** opens a new terminal tab inside the **current (master) Orca workspace**, avoiding sidebar sprawl when running 10–20 concurrent branches.
- **`--workspace <name>` (alias `--ws <name>`):** opens the tab inside a topic/sub-project Orca workspace matching `<name>` (reuses existing workspace or creates one with `displayName=<name>`).
- **`--worktree` / `--new-workspace`:** opt-in dedicated git worktree named `<branch-id> <short title>` with `.conductor/` symlinked back — use **only** when overlapping edits require file isolation.
- **Engine:** `agy` (default, `agy --dangerously-skip-permissions`), `codex` (`codex --dangerously-bypass-hook-trust`, optional backend `chatgpt` default | `api`), or `claude` (`claude -n <title>`), plus optional account alias `A`/`B` or home dir.
- **Fixed roles:** passing `secretary` (`CD-S01`) or `explainer` (`CD-E01`) delegates automatically to their fixed-role launchers.

**Execute (ONE shell call):**

- If Step 0 found a live tab for `<branch-id>` → focus it (do not spawn a duplicate):
  ```bash
  bash "@@PLUGIN_ROOT@@/scripts/cd-tmux.sh" focus-branch "<branch-id>"
  ```

- Otherwise spawn atomically in ONE call (sets `CD_BRANCH=<id>`, guarantees `[CD-NNN]` bracketed tab title, and auto-binds on SessionStart):
  ```bash
  bash "@@PLUGIN_ROOT@@/scripts/cd-tmux.sh" spawn-branch "$ARGUMENTS"
  ```
  Do **not** hand-inline separate `orca` commands — dropping `CD_BRANCH` causes the new tab to start unbound.

**Without Orca:** tell the user to open a new terminal in this project, run `agy --dangerously-skip-permissions` (or `codex --dangerously-bypass-hook-trust`), and run `/cd-bind <branch-id>`. (Legacy tmux notes live in `docs/legacy-tmux.md`.)

When the user confirms the branch is done, run `/cd-complete` in that tab, then `/cd-merge <branch-id>` back in the master.
