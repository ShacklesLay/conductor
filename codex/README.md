# codex engine adapter

Lets a conductor master drive **codex-powered branch panes** alongside claude-powered ones.
One master, mixed engines, one `.conductor/` directory.

## Why this is thin

The conductor kernel was already engine-agnostic: every piece of durable state is a plain file
(`registry.json`, `brief.md`, `wip.md`, `ledger.md`, `completion-report.md`, `INVARIANTS.md`,
`conventions.md`). The coordination substrate is **the filesystem**, not any agent runtime — so a
tmux pane running *any* CLI can be a branch. The only Claude coupling was in **delivery**: getting
the brief into a fresh session.

So the adapter is one file. All context text comes from `../claude-code/scripts/branch-context.sh`,
the single source of truth shared by both engines; `session-start.sh` only wraps it in codex's
SessionStart envelope — which uses the same `hookSpecificOutput.additionalContext` schema as
Claude Code.

## Install

codex reads hooks from the codex home, not from the project, so this is a one-time machine setup:

```bash
CH="${CODEX_HOME:-$HOME/.codex}"
HOOK="$(pwd)/codex/session-start.sh"          # absolute path required
cp "$CH/hooks.json" "$CH/hooks.json.bak"      # if you already have hooks
jq --arg cmd "$HOOK" \
   '.hooks.SessionStart = [{"hooks":[{"type":"command","command":$cmd,"timeout":10}]}]' \
   "$CH/hooks.json" > /tmp/h.json && mv /tmp/h.json "$CH/hooks.json"
```

The hook is a silent no-op for every codex session that is not a branch pane (no `CD_BRANCH`, no
`.conductor/` above cwd, no brief), so installing it machine-wide is safe.

Then: `/conductor-cc:cd-enter <branch-id> codex`

## Three measured gotchas

**1. Hook trust — fails silently.** codex only runs hooks whose entry is recorded under
`[hooks.state]` in `config.toml`, keyed `"<hooks.json path>:<event>:<i>:<j>"` with a
`trusted_hash`. An untrusted hook does not warn, does not prompt in non-interactive mode — the
session just starts **with no brief**, looking exactly like a working session that ignored its
instructions. `cd-enter` therefore spawns codex panes with `--dangerously-bypass-hook-trust`,
which is that flag's documented purpose ("automation that already vets hook sources" — the hook
is this repo's own file). To drop the flag, trust the hook once from an interactive codex session.

**2. Two codex homes.** `CODEX_HOME` is exported from the shell profile. A pane that does not
source the profile falls back to `~/.codex` — a *different* directory with its own `hooks.json`,
so the hook silently applies or not depending on how the shell started. `cd-enter` forwards the
master's own resolved `CODEX_HOME` into the pane, which removes the ambiguity structurally
(exactly what `CLAUDE_CONFIG_DIR` already does for claude panes). Keeping the two homes in sync
is still worth doing if you use both.

**3. codex overwrites the tmux pane title.** Claude Code rewrites a pane title to a decorated
`… [CD-NNN][role] …` form that still contains the branch id; codex replaces it with its own text
and keeps no id. Every master→branch mechanism that located panes by title
(`cd-broadcast`, `cd-notify`, the `cd-enter` already-exists check) went blind to codex panes.
Fixed by stamping the `@cd_branch` **tmux pane option** at spawn and matching on that first —
conductor's own metadata, which no agent CLI touches. Title matching remains as a fallback for
panes spawned before the change.

## Known gap

codex has **no `Stop` event** (its hooks are `PreToolUse` / `PermissionRequest` / `PostToolUse` /
`PreCompact` / `PostCompact` / `SessionStart` / `SubagentStart` / `SubagentStop` /
`UserPromptSubmit`). `stop-wip-nudge.sh` therefore has no counterpart on codex branches: they get
the wip/ledger discipline from the injected text, but not the periodic "your wip.md is stale"
nudge. A `PostToolUse` counter could approximate it if that turns out to matter in practice.
