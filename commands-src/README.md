# commands-src/ — single source for engine-neutral conductor commands

One canonical body per branch-facing command lives here. `../sync-commands.sh`
generates BOTH engine artifacts from it, so a command is maintained in **one**
place and the two engines can never drift.

```
commands-src/cd-<x>.body.md   ← the shared instructions (engine-neutral)
commands-src/cd-<x>.meta.yaml  ← metadata + per-engine preamble + path substitution
        │
        └─ sync-commands.sh ──┬─► claude-code/commands/cd-<x>.md   (claude slash-command)
                              └─► skills/cd-<x>/SKILL.md           (codex skill)
                                  skills/cd-<x>/agents/openai.yaml
```

Generated files carry an `AUTO-GENERATED … DO NOT EDIT` header. **Never hand-edit
them** — they are overwritten on every run.

## SOP — change a command

1. Edit the **instructions** in `cd-<x>.body.md`, and/or **metadata** (description,
   frontmatter, per-engine preamble, path substitution) in `cd-<x>.meta.yaml`.
2. Regenerate: `./sync-commands.sh`
3. Verify no drift / idempotent: `./sync-commands.sh --check`
4. If you changed a codex skill, reinstall it and start a NEW codex session (skills
   are cataloged at session start): `./scripts/install.sh`
5. Commit the source **and** the regenerated artifacts together.

## SOP — add a new command

1. Create `cd-<x>.body.md` (pure body, no engine frontmatter) and `cd-<x>.meta.yaml`.
2. If the body shells out to a shared script, reference it via the `@@CD_SCRIPTS@@`
   token and map it per engine under `substitutions:` in the meta (see `cd-notify`).
   Add the skill to `scripts/install.sh` (and to `needs_scripts_link` if it uses
   `@@CD_SCRIPTS@@`, so the installer wires the `scripts` symlink).
3. `./sync-commands.sh` then `./scripts/install.sh`.

## Why a generator (and not a runtime shim like the hooks)

The hook layer (`branch-context.sh`, `wip-nudge.sh`) is single-sourced with a
**runtime** shim: one shared script + a thin per-engine envelope, resolved when the
hook fires. Commands can't work that way — they are **static files each engine
discovers in its own root** (`claude-code/commands/` vs `$CODEX_HOME/skills/`), so
the single source is reconciled at **build time** by this generator. Same spirit
(one SoT, thin per-engine adapters), different mechanism (a file, not a hook call).

## The two genuinely engine-specific bits (everything else is shared)

- **Preamble.** claude auto-runs a `` !`…` `` block at load time and injects its
  output; a codex skill has no `!`, so the same logic runs as an explicit Step the
  model executes. Kept in `meta.claude_preamble` / `meta.codex_preamble`.
- **Shared-script path.** claude resolves `${CLAUDE_PLUGIN_ROOT}/scripts`; codex has
  no plugin-root env, so it reaches the SAME `claude-code/scripts/cd-tmux.sh` through
  a `$CODEX_HOME/skills/<skill>/scripts` symlink the installer creates. Declared as a
  per-engine `substitutions` mapping. Zero script duplication → no drift.

Frontmatter differs by engine too (claude: `description`/`argument-hint`/
`allowed-tools`; codex: `name`/`description` + `agents/openai.yaml`), but that is
derived mechanically by the generator from the neutral meta fields.
