---
description: "Start (or jump to) a branch in its own session — auto-opens a tmux pane beside the master when available. Optional args pick the engine (claude|codex), a codex backend (chatgpt|api), and an account alias picking another home (CLAUDE_CONFIG_DIR for claude, CODEX_HOME for codex)."
argument-hint: "<branch-id> [engine: claude|codex] [codex backend: chatgpt|api] [account: alias like A/B | home dir path — resolves against CLAUDE_CONFIG_DIR or CODEX_HOME per engine]"
allowed-tools: ["Read", "Bash"]
---

<!-- AUTO-GENERATED from commands-src/cd-enter.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

Brief for the branch (its master-provided contract; the branch also restores its own wip + ledger):
!`A='$ARGUMENTS'; B="${A%% *}"; cat ".conductor/branches/$B/brief.md" 2>/dev/null || echo "No brief for $B — run /conductor-cc:cd-branch first."`

Environment (decides automatic vs manual start; resolves + validates the optional account):
!`S="$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" resolve-spawn '$ARGUMENTS')"; B="${S%%|*}"; R="${S#*|}"; ENG="${R%%|*}"; R="${R#*|}"; ACCT="${R%%|*}"; PROFILE="${R#*|}"; echo "project-root: $PWD"; echo "branch: $B"; echo "engine: $ENG"; if [ "$ENG" = "codex" ]; then echo "codex-profile: ${PROFILE:-chatgpt}"; if command -v codex >/dev/null 2>&1; then echo "codex: $(codex --version 2>/dev/null) ✓"; else echo "codex: ⚠ NOT on PATH — cannot spawn a codex pane here"; fi; CH="${ACCT:-${CODEX_HOME:-}}"; if [ -n "$ACCT" ]; then if [ -d "$ACCT" ]; then echo "codex-account: $ACCT ✓ (overrides the masters own CODEX_HOME)"; else echo "codex-account: ⚠ $ACCT does not exist — create that codex home first, or re-run without the account arg"; fi; fi; echo "codex-home: ${CH:-（unset — pane would fall back to ~/.codex; see Notes on the dual-home trap）}"; H="${CH:-$HOME/.codex}/hooks.json"; if [ -f "$H" ] && grep -qs SessionStart "$H" && grep -qs PostToolUse "$H"; then echo "codex-hooks: SessionStart + PostToolUse present in $H ✓"; elif [ -f "$H" ] && grep -qs SessionStart "$H"; then echo "codex-hooks: ⚠ SessionStart present but PostToolUse missing in $H — cd-complete reports would remain active. Reinstall hooks from codex/README.md."; else echo "codex-hooks: ⚠ no SessionStart hook in $H — the pane would start with NO automatic branch context. Install hooks first (one-time): see codex/README.md in the conductor repo."; fi; true; else if [ -n "$ACCT" ]; then if [ -d "$ACCT" ] && grep -qs '"conductor-cc@conductor-local"[[:space:]]*:[[:space:]]*true' "$ACCT/settings.json"; then echo "account: $ACCT — conductor-cc enabled ✓ (pane gets SessionStart auto-bind + read-firewall)"; else echo "account: $ACCT — ⚠ conductor-cc NOT confirmed enabled here (dir missing, or plugin not enabled in its settings.json). The pane would spawn WITHOUT auto-bind/read-firewall. Fix the precondition first (see Notes: symlink this dir's plugins+hooks to a shared dir that has conductor-cc, or enable it here), or re-run without the account arg."; fi; else echo "account: (master's own CLAUDE_CONFIG_DIR)"; fi; fi; if [ -n "$TMUX" ]; then P="$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" find-pane "$B" 2>/dev/null)"; if [ -n "$P" ]; then echo "tmux: pane ${P%%|*} is already tagged '$B' — focus it, don't respawn (its engine and account are fixed at spawn; re-entering does not switch them)"; else echo "tmux: available, no pane for '$B' yet — spawn it"; fi; else echo "tmux: NOT available — give the user the manual steps"; fi`

A branch is a **separate session the user drives directly** — the master never sees its
working history, only its final completion report. Do not do the branch's work here.

**Optional multi-account (both engines):** pass an account arg to run that pane under a
different subscription — either a **friendly alias** (`/conductor-cc:cd-enter CD-017 A` → the
sibling `config-A`; `config-A` and a bare `A` both work) or a **full home-dir path**. The alias
resolves against **the engine's own home**: `CLAUDE_CONFIG_DIR` for claude, `CODEX_HOME` for codex
(`/conductor-cc:cd-enter CD-017 codex B` → `<codex-parent>/config-B`). Different panes can run
different accounts to spread quota. **Precondition (resolved + validated in Environment above):**
a *claude* config dir MUST have the `conductor-cc` plugin + hooks enabled, and a *codex* home MUST
have `hooks.json` with SessionStart + PostToolUse — otherwise the pane gets no auto-bind (and, for
claude, no read-firewall). If Environment flagged it ⚠, fix the precondition before spawning
(see Notes).

**Codex backend:** when `codex` is selected, an optional `chatgpt` or `api` token chooses the
authentication backend (`chatgpt` is the default). Examples: `$cd-enter CD-017 codex` and
`$cd-enter CD-017 codex api`. The legacy `aigw` token is accepted as a compatibility alias for
`api`; these tokens are reserved and cannot be used as account aliases. The backend token and the
account arg are independent: `$cd-enter CD-017 codex api B` picks the API profile **and** the
`config-B` codex home.

**If tmux is available** (per Environment above), open the branch session yourself:

- Pane already exists → just focus it (account stays whatever it spawned with):

  ```bash
  tmux select-window -t "$(tmux display-message -p -t '<pane-id>' '#{window_id}')" && tmux select-pane -t '<pane-id>'
  ```

- Otherwise spawn it as a **new pane in the master's own window** — **ONE Bash call**; the shared
  script does the whole spawn atomically. Branches live as sibling panes beside the master:

  ```bash
  bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" spawn-branch '$ARGUMENTS'
  ```

  That single call resolves the branch id / engine / account from `$ARGUMENTS`, splits a new pane
  off the requesting session's verified UI pane, gives it an initial title + stable
  `@cd_branch` identity, relayouts,
  and launches the engine with **`CD_BRANCH` set** (plus best-effort `@custom_title` metadata for
  codex, `CLAUDE_CONFIG_DIR` for a claude account) — so the branch auto-binds and receives its
  brief. It prints the new pane id.
  **Do NOT hand-inline these steps as separate `tmux` commands.** When they were inline, a codex
  master dropped `CD_BRANCH` mid-sequence and the spawned pane came up as an *unbound master* with
  the wrong context; the one-script-call form is exactly what makes the spawn reliable no matter
  which engine drives it. (Off-tmux or an unresolved id → the call exits non-zero; fall back to the
  "Without tmux" manual steps below.)

  Notes:
  - **Anchor on this session's actual UI pane**, resolved by `session-pane.py` from the
    session UUID or proven direct process ancestry. A shared app-server's inherited
    `$TMUX_PANE` can point to its launcher in a different window; do not use it or the
    currently focused pane as a fallback. Split and relayout use the same resolved anchor.
    If the session view is missing or ambiguous, fail before creating anything; identify
    the intended terminal rather than guessing or starting a duplicate session.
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
  - **Engine (`claude` | `codex`, default `claude`).** Inside `spawn-branch` only the final launch
    line differs by engine; everything else — stable pane identity metadata, layout,
    `CD_BRANCH` auto-bind, `.conductor/` state — is engine-agnostic, because the coordination
    substrate is the filesystem, not any agent runtime.
    Both engines receive **the same text**, produced by `scripts/branch-context.sh` (the single
    source of truth) and delivered through each engine's own `SessionStart` hook; codex implements
    the same `hookSpecificOutput.additionalContext` contract as Claude Code. Six codex-specific
    facts, all measured:
    - **Hook trust.** codex refuses to run a hook whose entry is not in `[hooks.state]` of
      `config.toml` — and it does so **silently**: no warning, the session just starts with no
      brief. Hence `--dangerously-bypass-hook-trust` on the spawn (the flag's documented purpose:
      "automation that already vets hook sources" — here the hook is conductor's own repo file).
      To drop the flag instead, trust the hook once in an interactive codex session.
    - **Dual codex home.** `CODEX_HOME` is exported by the user's shell profile; a pane that does
      not source the profile falls back to `~/.codex`, a *different* directory with its own
      `hooks.json`. The spawn therefore pins `CODEX_HOME` explicitly — the account arg's resolved
      home when one was passed, else the master's own — which is what makes the pane's hook
      resolution deterministic, exactly as `CLAUDE_CONFIG_DIR` does for claude panes.
      ⚠ The override lands on the **codex process**, not on the pane's shell: verify it with
      `tr '\0' '\n' < /proc/<codex-pid>/environ | grep CODEX_HOME`, not by reading the screen.
    - **Per-session backend.** A codex spawn receives `--profile chatgpt` by default; pass the
      `api` token after `codex` to route that pane to the custom API profile. The shared base config
      remains unchanged, so existing sessions are not restarted or re-authenticated by a spawn.
      The legacy `aigw` token is normalized to the same `api` profile.
    - **Stop hook uses an adapter.** codex does have a top-level `Stop` event. Its rollout JSONL
      represents tool calls differently from Claude transcripts, so `codex/stop-wip-nudge.sh`
      selects the codex counter while sharing the same checkpoint/cooldown core. Do not repeat the
      retired claim that codex has no Stop hook.
    - **Long injected messages need a second Enter.** After `tmux send-keys` pastes text, the Codex
      TUI can absorb the first delayed Enter as a newline instead of submitting, while tmux still
      returns success — and so can claude's, once the Enter lands inside its paste-ingest window.
      `cd-notify` and `cd-broadcast` therefore go through `deliver`, which wraps `inject-message`:
      capture after the first Enter, always send a second bare Enter, capture again, then read the
      pane's cursor line back and retry until the composer is empty. The extra Enter is a no-op on
      an already-empty composer, and the check never asks which glyph the prompt uses, so this
      stays engine-neutral. A composer that never clears exits non-zero — nobody has to eyeball it.
    - **`pane_title` is not a branch id in codex.** Codex overwrites tmux's title with a generic
      repo/cwd label (for example, several branches may all read `streaming`). Human pane lists
      must show `@cd_branch`; all targeting uses `find-pane`, which matches that stable option
      first. Claude's decorated title still contains the branch id, but title matching is only a
      legacy fallback.
  - The new pane takes focus (deliberate — the user asked to *enter* the branch); the master
    keeps running beside it.
  - The pane is **identified by `@cd_branch=<id>`**, not by its mutable title. Claude rewrites
    `pane_title` to a decorated `… [CD-NNN][…] …` form; Codex overwrites it with a generic
    repo/cwd label that carries no branch id. `pane-border-status top` still shows the runtime
    title, while command preambles show `@cd_branch` alongside it for human identification.
    `find-pane` targets the stable option first and accepts branch-bearing titles only for legacy
    panes spawned before the option existed.
  - Pane colour is deliberately **not** a conductor responsibility. The user's tmux lifecycle
    hooks assign and persist pane-local colours for every pane; `cd-enter` only owns branch
    identity (`@cd_branch`), layout, and process launch.
  - **Layout adapts to pane count** (`cd_relayout`, applied on every spawn). With **≤4 panes** it's
    the classic full-height side-by-side columns (`even-horizontal`, the Agent Teams look). Once the
    window holds **>4 panes** (≈ master + >3 branches, the `CD-E01` explainer counted if present) it
    flips to a **two-row** layout: the low-traffic **master control room + explainer on the top row**,
    all task branches evened across the bottom row. Read a single pane's detail with a temporary zoom
    (`tmux resize-pane -Z`), not by widening. To force a grid instead, use
    `tmux select-layout -t '<verified-pane-id>' tiled`.
  - If the branch needs **file isolation** (it overlaps an in-flight branch's files), create a
    `git worktree` first, use the worktree path for `-c`, and symlink the registry in so hooks
    still resolve the role: `ln -s <project-root>/.conductor <worktree>/.conductor`.

**Without tmux**, tell the user:

1. Open a new terminal tab/window in this project directory. To run under another account, export
   its config dir first: `export CLAUDE_CONFIG_DIR=/path/to/config-A` (that dir must have
   `conductor-cc` enabled — see the multi-account note above). Then run `claude`.
2. In that new session, run: `/conductor-cc:cd-bind <branch-id>`
   - This binds the session to the branch and restores the brief plus its own saved wip and
     ledger; the read-firewall will not apply (a branch is allowed to be dirty).

Either way: the work happens there, interactively. When the user confirms it's done, they run
`/conductor-cc:cd-complete` in the branch session, then `/conductor-cc:cd-merge <branch-id>`
back here in the master.
