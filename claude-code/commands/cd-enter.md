---
description: "Start (or jump to) a branch in its own session — auto-opens a tmux pane beside the master when available. Optional args pick the engine (claude|codex) and, for claude, another account's CLAUDE_CONFIG_DIR."
argument-hint: "<branch-id> [engine: claude|codex] [account: alias like A | config dir path]"
allowed-tools: ["Read", "Bash"]
---

<!-- AUTO-GENERATED from commands-src/cd-enter.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

Brief for the branch (this is exactly what the branch session will receive):
!`A='$ARGUMENTS'; B="${A%% *}"; cat ".conductor/branches/$B/brief.md" 2>/dev/null || echo "No brief for $B — run /conductor-cc:cd-branch first."`

Environment (decides automatic vs manual start; resolves + validates the optional account):
!`S="$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" resolve-spawn '$ARGUMENTS')"; B="${S%%|*}"; R="${S#*|}"; ENG="${R%%|*}"; ACCT="${R#*|}"; echo "project-root: $PWD"; echo "branch: $B"; echo "engine: $ENG"; if [ "$ENG" = "codex" ]; then if command -v codex >/dev/null 2>&1; then echo "codex: $(codex --version 2>/dev/null) ✓"; else echo "codex: ⚠ NOT on PATH — cannot spawn a codex pane here"; fi; echo "codex-home: ${CODEX_HOME:-（unset — pane would fall back to ~/.codex; see Notes on the dual-home trap）}"; H="${CODEX_HOME:-$HOME/.codex}/hooks.json"; if [ -f "$H" ] && grep -qs 'SessionStart' "$H"; then echo "codex-hook: SessionStart present in $H ✓"; else echo "codex-hook: ⚠ no SessionStart hook in $H — the pane would start with NO brief. Install it first (one-time): see codex/README.md in the conductor repo."; fi; [ -n "$ACCT" ] && echo "account: ignored for codex (CLAUDE_CONFIG_DIR is Claude-specific)"; else if [ -n "$ACCT" ]; then if [ -d "$ACCT" ] && grep -qs '"conductor-cc@conductor-local"[[:space:]]*:[[:space:]]*true' "$ACCT/settings.json"; then echo "account: $ACCT — conductor-cc enabled ✓ (pane gets SessionStart auto-bind + read-firewall)"; else echo "account: $ACCT — ⚠ conductor-cc NOT confirmed enabled here (dir missing, or plugin not enabled in its settings.json). The pane would spawn WITHOUT auto-bind/read-firewall. Fix the precondition first (see Notes: symlink this dir's plugins+hooks to a shared dir that has conductor-cc, or enable it here), or re-run without the account arg."; fi; else echo "account: (master's own CLAUDE_CONFIG_DIR)"; fi; fi; if [ -n "$TMUX" ]; then P="$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" find-pane "$B" 2>/dev/null)"; if [ -n "$P" ]; then echo "tmux: pane ${P%%|*} is already titled '$B' — focus it, don't respawn (its engine and account are fixed at spawn; re-entering does not switch them)"; else echo "tmux: available, no pane titled '$B' yet — spawn it"; fi; else echo "tmux: NOT available — give the user the manual steps"; fi`

A branch is a **separate session the user drives directly** — the master never sees its
working history, only its final completion report. Do not do the branch's work here.

**Optional multi-account:** pass a second arg to run that pane under a different subscription —
either a **friendly alias** (`/conductor-cc:cd-enter CD-017 A` → resolves to the sibling
`config-A` next to the current `CLAUDE_CONFIG_DIR`; `config-A` and a bare `A` both work) or a
**full config-dir path** (`/conductor-cc:cd-enter CD-017 /path/to/config-A`). Different panes can
run different accounts to spread quota. **Precondition (resolved + validated in Environment
above):** that config dir MUST have the `conductor-cc` plugin + hooks enabled, or the pane gets no
SessionStart auto-bind and no read-firewall. If Environment flagged it ⚠, fix the precondition
before spawning (see Notes).

**If tmux is available** (per Environment above), open the branch session yourself:

- Pane already exists → just focus it (account stays whatever it spawned with):

  ```bash
  tmux select-window -t "$(tmux display-message -p -t '<pane-id>' '#{window_id}')" && tmux select-pane -t '<pane-id>'
  ```

- Otherwise spawn it as a **new pane in the master's own window** (one Bash call). Branches
  live as sibling panes beside the master, side by side:

  ```bash
  # Adaptive layout: >4 panes → two-row (master + CD-E01 explainer top, branches evened bottom);
  # ≤4 → even-horizontal. Logic lives in the shared script (slash-command $1/$2 substitution
  # would clobber an inline awk/function), run as a SEPARATE statement so a layout hiccup never
  # blocks the spawn. B = branch id, ACCT = optional account config dir (resolved from $ARGUMENTS:
  # a friendly alias like `A` becomes <parent-of-current-CONFIG_DIR>/config-A; absolute path as-is).
  S="$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" resolve-spawn '$ARGUMENTS')"; B="${S%%|*}"; R="${S#*|}"; ENG="${R%%|*}"; ACCT="${R#*|}"
  NP=$(tmux split-window -t "$TMUX_PANE" -PF '#{pane_id}' -c "<project-root from Environment>") && \
  tmux select-pane -t "$NP" -T "$B" && \
  tmux set -p -t "$NP" @cd_branch "$B" && \
  C=$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" pick-color "$B") && \
  tmux select-pane -t "$NP" -P "fg=colour$C" && \
  tmux set -w -t "$NP" pane-border-status top
  bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" relayout "$TMUX_PANE"
  PROMPT='Greet in the working language of the user: state which branch you are, summarize your brief in 2-3 sentences, then wait.'
  if [ "$ENG" = "codex" ]; then
    # codex does NOT emit an OSC title-set escape the way claude does, so its pane_title never
    # becomes the branch title (stays the cwd basename). Set @custom_title (the border format's
    # top priority) to the stable title so a codex pane's border matches claude's decorated look
    # instead of falling back to the bare id. claude panes need none of this — they self-title live.
    ST="$(jq -r --arg b "$B" '.branches[$b].stable_title // $b' .conductor/registry.json 2>/dev/null || echo "$B")"
    tmux set -p -t "$NP" @custom_title "$ST"
    tmux send-keys -t "$NP" "CD_BRANCH='$B'${CODEX_HOME:+ CODEX_HOME='$CODEX_HOME'} codex --dangerously-bypass-hook-trust \"$PROMPT\"" Enter
  else
    tmux send-keys -t "$NP" "CD_BRANCH='$B'${ACCT:+ CLAUDE_CONFIG_DIR='$ACCT'} claude \"$PROMPT\"" Enter
  fi
  ```

  Notes:
  - **Anchor on `$TMUX_PANE`** (this session's own pane), never the active pane — a bare
    `split-window` would split whatever the user happens to be looking at.
  - `CD_BRANCH=<id>` makes the SessionStart hook **auto-bind** the new session: it injects the
    brief (invisibly — SessionStart context does not render in the UI) and **renames the
    session to the branch's stable title**. The initial prompt makes the branch introduce
    itself, so the user gets visible confirmation the binding worked. If that intro does NOT
    mention the branch id, the auto-bind failed — type `/conductor-cc:cd-bind <branch-id>` there.
  - **Multi-account (`CLAUDE_CONFIG_DIR`):** when an account dir is passed it is prefixed onto the
    spawn so the pane runs as that account — directly using another subscription, no park/switch/
    resume dance, and several panes can run on different accounts at once to spread quota. The
    SessionStart auto-bind + read-firewall hooks only fire if that config dir **also has
    `conductor-cc` installed and enabled** (Environment validates this). Recommended setup: point
    each account's `plugins/` and `hooks/` at one shared dir (`ln -s ../shared/plugins <cfg>/plugins`,
    same for `hooks`) so every account shares one conductor install — then any config dir satisfies
    the precondition automatically. Without the account arg the pane inherits the master's own
    `CLAUDE_CONFIG_DIR`.
  - **Engine (`claude` | `codex`, default `claude`).** Only the `send-keys` line above differs;
    everything else — pane title, colour, layout, `CD_BRANCH` auto-bind, `.conductor/` state — is
    engine-agnostic, because the coordination substrate is the filesystem, not any agent runtime.
    Both engines receive **the same text**, produced by `scripts/branch-context.sh` (the single
    source of truth) and delivered through each engine's own `SessionStart` hook; codex implements
    the same `hookSpecificOutput.additionalContext` contract as Claude Code. Three codex-specific
    facts, all measured:
    - **Hook trust.** codex refuses to run a hook whose entry is not in `[hooks.state]` of
      `config.toml` — and it does so **silently**: no warning, the session just starts with no
      brief. Hence `--dangerously-bypass-hook-trust` on the spawn (the flag's documented purpose:
      "automation that already vets hook sources" — here the hook is conductor's own repo file).
      To drop the flag instead, trust the hook once in an interactive codex session.
    - **Dual codex home.** `CODEX_HOME` is exported by the user's shell profile; a pane that does
      not source the profile falls back to `~/.codex`, a *different* directory with its own
      `hooks.json`. The spawn therefore forwards the master's own resolved `CODEX_HOME` — pinning
      it explicitly is what makes the pane's hook resolution deterministic, exactly as
      `CLAUDE_CONFIG_DIR` does for claude panes.
    - **No `Stop` event.** codex has no `Stop` hook, so `stop-wip-nudge.sh` has no counterpart:
      codex branches get the wip discipline from the injected text but not the periodic nudge.
  - The new pane takes focus (deliberate — the user asked to *enter* the branch); the master
    keeps running beside it.
  - The pane is **titled with the branch id** and `pane-border-status top` makes the title
    visible as the pane's border label — `/conductor-cc:cd-broadcast` and the exists-check
    above both target panes by title, so don't retitle it manually. (claude itself rewrites
    the title to a decorated `… [CD-NNN][…] …` form once running; the matchers accept both
    the bare id and that decorated form, but a manual title without the id breaks targeting.)
  - Each branch pane gets a **deterministic accent color** (default-fg tint via
    `select-pane -P`, derived from the branch number) — CD-001 is the same color across
    respawns and restarts, so color works as the branch's visual identity. The master pane
    stays default-colored: uncolored = the clean control room.
  - **Layout adapts to pane count** (`cd_relayout`, applied on every spawn). With **≤4 panes** it's
    the classic full-height side-by-side columns (`even-horizontal`, the Agent Teams look). Once the
    window holds **>4 panes** (≈ master + >3 branches, the `CD-E01` explainer counted if present) it
    flips to a **two-row** layout: the low-traffic **master control room + explainer on the top row**,
    all task branches evened across the bottom row. Read a single pane's detail with a temporary zoom
    (`tmux resize-pane -Z`), not by widening. To force a grid instead: `tmux select-layout -t "$TMUX_PANE" tiled`.
  - If the branch needs **file isolation** (it overlaps an in-flight branch's files), create a
    `git worktree` first, use the worktree path for `-c`, and symlink the registry in so hooks
    still resolve the role: `ln -s <project-root>/.conductor <worktree>/.conductor`.

**Without tmux**, tell the user:

1. Open a new terminal tab/window in this project directory. To run under another account, export
   its config dir first: `export CLAUDE_CONFIG_DIR=/path/to/config-A` (that dir must have
   `conductor-cc` enabled — see the multi-account note above). Then run `claude`.
2. In that new session, run: `/conductor-cc:cd-bind <branch-id>`
   - This binds the session to the branch; its SessionStart will then inject **only** the brief above, and the read-firewall will not apply (a branch is allowed to be dirty).

Either way: the work happens there, interactively. When the user confirms it's done, they run
`/conductor-cc:cd-complete` in the branch session, then `/conductor-cc:cd-merge <branch-id>`
back here in the master.
