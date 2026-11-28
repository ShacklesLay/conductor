---
name: cd-enter
description: "Start (or focus) a branch in its own session — in Orca, opens a new tab in the current workspace by default (--here); pass --workspace NAME to group by topic/sub-project, or --worktree only when file isolation is needed. Optional args pick engine (agy|codex|claude, default agy), codex backend (chatgpt|api), and account alias."
---

<!-- AUTO-GENERATED from commands-src/cd-enter.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — load brief & probe Orca runtime.** Run and read:

```bash
A="$ARGUMENTS"; R="${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-enter"
S="$(bash "$R/scripts/cd-tmux.sh" resolve-spawn "$A")"; B="${S%%|*}"; rest="${S#*|}"; ENG="${rest%%|*}"; rest="${rest#*|}"; ACCT="${rest%%|*}"; PROFILE="${rest#*|}"
echo "--- brief ($B) ---"; cat ".conductor/branches/$B/brief.md" 2>/dev/null || echo "No brief for $B — run /cd-branch first."
echo "project-root: $PWD  branch: $B  engine: $ENG${PROFILE:+  profile: $PROFILE}${ACCT:+  account: $ACCT}"
if [ "$ENG" = "codex" ]; then H="${ACCT:-${CODEX_HOME:-$HOME/.codex}}/hooks.json"; [ -f "$H" ] && grep -qs SessionStart "$H" && grep -qs PostToolUse "$H" && echo "codex-hooks: SessionStart + PostToolUse present in $H ✓" || echo "codex-hooks: ⚠ missing hooks in $H"; else H="${ACCT:-${AGY_CONFIG_DIR:-$HOME/.gemini/config}}/hooks.json"; [ -f "$H" ] && jq -e '.conductor.SessionStart and .conductor.PostToolUse' "$H" >/dev/null 2>&1 && echo "agy-hooks: conductor hooks present in $H ✓" || echo "agy-hooks: ⚠ missing hooks in $H"; fi
E="$(bash "$R/scripts/cd-tmux.sh" probe-env 2>/dev/null || echo none)"
if [ "$E" != "none" ]; then P="$(bash "$R/scripts/cd-tmux.sh" find-pane "$B" 2>/dev/null)"; [ -n "$P" ] && echo "runtime ($E): tab ${P%%|*} (${P##*|}) already live for $B — focus it" || echo "runtime ($E): ready, no live tab for $B — spawn it"; else echo "runtime: none — give manual steps"; fi
```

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
  bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-enter/scripts/cd-tmux.sh" focus-branch "<branch-id>"
  ```

- Otherwise spawn atomically in ONE call (sets `CD_BRANCH=<id>`, guarantees `[CD-NNN]` bracketed tab title, and auto-binds on SessionStart):
  ```bash
  bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-enter/scripts/cd-tmux.sh" spawn-branch "$ARGUMENTS"
  ```
  Do **not** hand-inline separate `orca` commands — dropping `CD_BRANCH` causes the new tab to start unbound.

**Without Orca:** tell the user to open a new terminal in this project, run `agy --dangerously-skip-permissions` (or `codex --dangerously-bypass-hook-trust`), and run `/cd-bind <branch-id>`. (Legacy tmux notes live in `docs/legacy-tmux.md`.)

When the user confirms the branch is done, run `/cd-complete` in that tab, then `/cd-merge <branch-id>` back in the master.
