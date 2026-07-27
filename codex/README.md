# codex engine adapter

Lets a conductor master drive **codex-powered branch panes** alongside claude-powered ones.
One master, mixed engines, one `.conductor/` directory.

## Why this is thin

The conductor kernel was already engine-agnostic: every piece of durable state is a plain file
(`registry.json`, `brief.md`, `wip.md`, `ledger.md`, `completion-report.md`, `INVARIANTS.md`,
`conventions.md`). The coordination substrate is **the filesystem**, not any agent runtime — so a
tmux pane running *any* CLI can be a branch. The only Claude coupling was in **delivery**: getting
the brief into a fresh session.

So each adapter remains a thin event shim. Shared behavior lives under
`../claude-code/scripts/`: `session-start.sh` wraps the shared branch context in Codex's
SessionStart envelope, while `posttooluse-sync.sh` delegates the guarded registry transition to
the shared registry helper.

## Install

codex reads hooks from the codex home, not from the project, so this is a one-time machine setup:

```bash
CH="${CODEX_HOME:-$HOME/.codex}"
DIR="$(pwd)/codex"                            # absolute paths required
cp "$CH/hooks.json" "$CH/hooks.json.bak"      # if you already have hooks
jq --arg ss "$DIR/session-start.sh" --arg stop "$DIR/stop-wip-nudge.sh" \
   --arg mg "$DIR/pretooluse-mergegate.sh" --arg post "$DIR/posttooluse-sync.sh" \
   '.hooks.SessionStart = [{"hooks":[{"type":"command","command":$ss,"timeout":10}]}]
  | .hooks.Stop         = [{"hooks":[{"type":"command","command":$stop,"timeout":10}]}]
  | .hooks.PreToolUse   = [{"hooks":[{"type":"command","command":$mg,"timeout":10}]}]
  | .hooks.PostToolUse  = [{"hooks":[{"type":"command","command":$post,"timeout":10}]}]' \
   "$CH/hooks.json" > /tmp/h.json && mv /tmp/h.json "$CH/hooks.json"
```

All four hooks are silent no-ops outside their trigger (`SessionStart`/`Stop` do nothing unless
the session is a conductor branch pane; `PreToolUse` merge-gate does nothing unless a `.merge-lock`
is set in a `.conductor/` above cwd; `PostToolUse` only reconciles the current branch when its
completion report exists), so installing them machine-wide is safe.

Then: `/conductor-cc:cd-enter <branch-id> codex` (ChatGPT subscription by default) or
`/conductor-cc:cd-enter <branch-id> codex api` for a custom API provider.

The backend names are portable: `chatgpt` means the built-in ChatGPT/OpenAI login route and
`api` means a user-configured Codex `model_provider`. The old `aigw` token is accepted as a
compatibility alias for `api`, but is not part of the conductor contract.

## Merge gate (PreToolUse) — cd-merge on codex

The claude side blocks a master from editing `master-snapshot.md` to *complete* a merge before the
branch's report is verified (`report.approved` sentinel), via a claude PreToolUse guard. codex has
its own `PreToolUse` event, so `codex/pretooluse-mergegate.sh` ports that enforcement: during an
active merge (lock set, no sentinel) it **denies** any tool call whose `tool_input` references
`master-snapshot.md` — including codex's `apply_patch`/shell edits (it text-matches the serialized
input, since codex has no clean `file_path` like claude's Edit/Write). So a codex master's cd-merge
is now enforced, not just self-disciplined: verify (spawn a codex sub-agent, or inline) → `touch
report.approved` → then edit the snapshot. **Trust caveat:** codex silently skips an untrusted hook,
so the gate only bites for a codex master started with `--dangerously-bypass-hook-trust` (how
`cd-enter` spawns panes) or one that has trusted the hook in `config.toml`.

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

## Stop hook — wip-nudge (ported)

codex **does** have a top-level `Stop` event. (An earlier note here claimed it did not — that was
an enumeration error: the codex binary carries a `stop.command.{input,output}` schema whose
`hook_event_name` const is `"Stop"`, sitting right beside `subagent-stop`. Full codex hook set is
**10** events: `PreToolUse` / `PermissionRequest` / `PostToolUse` / `PreCompact` / `PostCompact` /
`SessionStart` / **`Stop`** / `SubagentStart` / `SubagentStop` / `UserPromptSubmit`.)

Its `Stop` contract mirrors Claude Code's — verified against the codex binary 2026-07-21: input
carries `session_id` / `cwd` / `transcript_path` / `stop_hook_active`; output accepts
`{decision:"block", reason}`. So `stop-wip-nudge.sh` — the "your wip.md is stale, checkpoint now
while the cache is warm" nudge — ports with **one** engine-specific change: how you count tool-calls
in the un-checkpointed transcript tail. codex rollout JSONL records a tool call as a `response_item`
whose `payload.type` is `custom_tool_call` or `function_call`; Claude uses `assistant` / `tool_use`.

The shared logic (checkpoint rebase, 20-action threshold, 30-min cooldown, block output) lives in
`../claude-code/scripts/wip-nudge.sh`; `codex/stop-wip-nudge.sh` and the claude
`stop-wip-nudge.sh` are both thin shims that exec it with their engine name. Registered under the
`Stop` event in `$CODEX_HOME/hooks.json` (see Install). codex has no `SessionEnd`, but `Stop` (fires
at each turn end) is the one the nudge needs.

## PostToolUse hook — completion status sync

Claude's `PostToolUse` hook historically moved a branch to `report_ready` after
`completion-report.md` was written. Codex supports the same event, but Codex tools do not share a
single `file_path` input field. `posttooluse-sync.sh` therefore first requires the current branch's
canonical report suffix to appear in the successful tool's serialized input, then passes only
the resolved current branch to the engine-neutral transition in
`claude-code/scripts/registry.py`. A pane spawned by `cd-enter` supplies `CD_BRANCH`; an
off-tmux/manual `$cd-bind` session falls back to the binding that `lib.sh` resolves from the hook
payload's `session_id`. The core checks the report on disk and permits only
`active|completion_suggested → report_ready`. Missing or stale reports, sibling targets, repeat
delivery, and terminal or unknown states are safe no-ops. The hook remains subject to the same
trust rule described above.
