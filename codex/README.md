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

SessionStart serializes restored context through stdin, so large branch ledgers do not
hit the operating system's per-argument size limit. Regression:
`bash tests/test-branch-context.sh` verifies the complete context, including Unicode and
quoted text, survives the real hook envelope without truncation.

## Install

Use the idempotent installer scripts so existing Orca (`orca-agent-hook-form=1`) and Feishu hooks in `$CODEX_HOME/hooks.json` are preserved cleanly:

```bash
bash scripts/install.sh               # installs skills/* + scripts symlinks into $CODEX_HOME/skills/
bash scripts/install-codex-hooks.sh   # appends Conductor entries into .hooks.{SessionStart,PreToolUse,PostToolUse,Stop}
```

Manual `jq` append equivalent (if merging into an existing `hooks.json` by hand — do NOT overwrite `.hooks.*` arrays that already hold Orca/Feishu handlers):

```bash
CH="${CODEX_HOME:-$HOME/.codex}"
DIR="$(pwd)/codex"                            # absolute paths required
cp "$CH/hooks.json" "$CH/hooks.json.bak"      # if you already have hooks
jq --arg ss "bash '$DIR/session-start.sh'" --arg stop "bash '$DIR/stop-wip-nudge.sh'" \
   --arg mg "bash '$DIR/pretooluse-mergegate.sh'" --arg post "bash '$DIR/posttooluse-sync.sh'" \
   '.hooks.SessionStart = ((.hooks.SessionStart // []) + [{"hooks":[{"type":"command","command":$ss,"timeout":10}]}])
  | .hooks.Stop         = ((.hooks.Stop         // []) + [{"hooks":[{"type":"command","command":$stop,"timeout":10}]}])
  | .hooks.PreToolUse   = ((.hooks.PreToolUse   // []) + [{"hooks":[{"type":"command","command":$mg,"timeout":10}]}])
  | .hooks.PostToolUse  = ((.hooks.PostToolUse  // []) + [{"hooks":[{"type":"command","command":$post,"timeout":10}]}])' \
   "$CH/hooks.json" > /tmp/h.json && mv /tmp/h.json "$CH/hooks.json"
```

All four hooks are silent no-ops outside their trigger (`SessionStart` only resolves a valid
branch identity; `Stop` only checks branch checkpoint freshness; `PreToolUse` only protects
actual merge-archive edit targets; `PostToolUse` stamps the terminal view of an already-bound
session and reconciles the current branch when its completion report exists), so installing
them machine-wide is safe.

### Skill-local `scripts` symlink

Codex has no plugin-root env, so a skill whose body shells out to the shared helpers reaches them
through a symlink inside its own installed skill dir:

```bash
CH="${CODEX_HOME:-$HOME/.codex}"
for s in $(grep -l '@@PLUGIN_ROOT@@' commands-src/*.meta.yaml | xargs -n1 basename | sed 's/\.meta\.yaml//'); do
  ln -sfn "$(pwd)/claude-code/scripts" "$CH/skills/$s/scripts"
done
```

The list is derived, not hand-kept: it is exactly the skills whose metadata declares the
`@@PLUGIN_ROOT@@` token. A skill that gains the token without gaining the link fails at runtime, so
every such body must **verify its effect rather than assume it** — `cd-bind` re-reads `@cd_branch`
after branding, `cd-merge` tests for `registry.py` before Step 0. `cd-bind` joined this list when
pane branding was added, so an install predating that needs the link created.

### Re-copy skills after changing a command

`$CODEX_HOME/skills/<name>/SKILL.md` is a **copy**, not a symlink. Editing `commands-src/` and running
`sync-commands.sh` updates the repo artifact but leaves the installed codex copy stale, silently — the
codex-side twin of the "I changed `scripts/` and nothing happened" trap. After any `sync-commands.sh`:

```bash
CH="${CODEX_HOME:-$HOME/.codex}"
for d in skills/*/; do n=$(basename "$d"); cmp -s "$d/SKILL.md" "$CH/skills/$n/SKILL.md" \
  || { cp "$d/SKILL.md" "$CH/skills/$n/SKILL.md"; echo "refreshed $n"; }; done
```

Then: `/conductor-cc:cd-enter <branch-id> codex` (ChatGPT subscription by default) or
`/conductor-cc:cd-enter <branch-id> codex api` for a custom API provider.

The backend names are portable: `chatgpt` means the built-in ChatGPT/OpenAI login route and
`api` means a user-configured Codex `model_provider`. The old `aigw` token is accepted as a
compatibility alias for `api`, but is not part of the conductor contract.

## Merge lifecycle and immutable archive

Codex and Claude use the same `registry.py` lifecycle core:
`begin-merge → isolated verification → finalize-merge` (or `abort-merge`). The finalizer
independently requires the branch lock and `report.approved`, validates the canonical merge-record
and completion-report digest, creates `snapshots/merges/CD-NNN.md` without overwrite, then commits
`merged` and clears binding/lock. Editing `master-snapshot.md` has no lifecycle side effect.

Reopened branches retain the first `snapshots/merges/CD-NNN.md`; later closeouts use
`snapshots/merges/CD-NNN/<report-sha256>.md`. The core requires the latest `reopen_history`
entry to name the previous archive's digest and `previous_status=merged`, then records the
new relative `merge_archive_path` in the registry. Each archive remains immutable and exact
replay stays idempotent; a conflicting record without matching reopen evidence is refused.

`codex/pretooluse-mergegate.sh` is now a narrow archive guard: for `apply_patch` it inspects only
actual patch target headers, not arbitrary prose, and rejects direct targets under the merge archive.
The core remains the authority even if a machine-wide hook is untrusted or absent.

## Five measured gotchas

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

**4. Long tmux injections can retain the first Enter.** After text is pasted with
`tmux send-keys`, a TUI can treat the first delayed Enter as a newline and leave the message in
the composer, even though tmux returned success. Reproduced in multiple node-backed panes, and in
a claude pane once the Enter lands inside the paste-ingest window; it becomes more likely with
long text and with a loaded machine, which makes it a race rather than a length threshold.
`cd-notify` and `cd-broadcast` therefore route through `cd-tmux.sh deliver`, which wraps
`inject-message`: capture after the first Enter, always send a second bare Enter, capture again,
then **read the pane's cursor line back** and retry bare Enters until the composer is empty. An
extra Enter is a no-op on an already-empty composer, so none of this guesses the target engine —
and neither does the check, which asks only "is anything left on the cursor line after the prompt
glyph", never what the glyph is. A composer that never clears is a non-zero exit, not a printed
capture for someone to eyeball.

**5. Resume changes session ids.** A resumed process can receive a new session id, so its old
`bindings/<session>.json` no longer resolves. Both SessionStart adapters recover only when the
event explicitly says `source=resume`, the current session is otherwise unbound, a real master
already exists, and its verified terminal view has a valid `@cd_branch` naming a registry branch.
They then rebuild the binding and set the branch active. New threads never inherit a pane's old
branch. Manual launches and unlabelled panes remain unbound and require `cd-bind`.

**6. Shared app-server environments do not identify the UI pane.** Magpie and detached Codex
app-servers may pass their launcher's `TMUX_PANE` to unrelated threads. `session-pane.py` locates
the UI by its session UUID (the full `@cd_session` option or the UUID at the end of Codex's title,
including an unambiguous truncated UUID), or proves direct terminal ownership through the
process ancestry. An ambiguous or absent view stays unstamped. Task-title text never determines
branch identity: bindings remain authoritative. SessionStart stamps known masters and branches;
PostToolUse retries the stamp if the UI title was not available at startup. `cd-init`, `cd-bind`
and `cd-propose` use this same resolver. `cd-enter` also resolves the requesting UI before
splitting and laying out its window; an unresolved or ambiguous UI aborts without spawning,
rather than falling back to the daemon's pane or the user's currently focused window.
The notification gate checks foreground wrapper
descendants so `clip-wrap → codex` works without accepting arbitrary Python workers or a
`magpie web` server as agent terminals.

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
