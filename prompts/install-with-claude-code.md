# One-Shot Install Prompt For Claude Code

Copy this whole prompt into a Claude Code session to install the Conductor plugin.

```text
Please install the Conductor (conductor-cc) Claude Code plugin from this GitHub repository:

https://github.com/ShacklesLay/conductor

This is a heavily-modified fork of Jinghao67/conductor. You are installing the Claude Code
plugin that lives under `claude-code/` (a directory-source plugin: commands live-render from
source; hooks load from the install cache). This is not a code refactor.

Requirements:
- Clone the repo to a temporary or user-approved folder. The repo ROOT (not the claude-code/
  subdir) is the working directory.
- Validate the plugin manifest: `claude plugin validate ./claude-code`.
- Install the plugin. Either:
  (a) dev/try: run `claude --plugin-dir ./claude-code`, or
  (b) resident: add the local marketplace and install:
      /plugin marketplace add <absolute repo root path>
      /plugin install conductor-cc@conductor-local
- CRITICAL — wire the hooks so they are not stale. When installed via the marketplace, the 5
  hooks (SessionStart / PreToolUse / PostToolUse / Stop / PreCompact) run from the plugin CACHE
  (`<CLAUDE_CONFIG_DIR>/plugins/cache/conductor-local/conductor-cc/<ver>/`), NOT from source.
  Symlink the cache's `scripts/` and `hooks/` directories to the repo source so edits take
  effect and dependencies between hooks stay intact. Symlink the WHOLE directory, never a single
  file.
- Do not push, commit, or modify unrelated files.

Verify after install:
- `claude plugin validate ./claude-code` passes.
- In a project, `/conductor-cc:cd-init` creates a `.conductor/` directory.
- Opening a branch via `/conductor-cc:cd-enter <id>` spawns a tmux pane whose SessionStart hook
  injects the branch brief. If a branch opens with NO brief, the cache/hook wiring above is wrong.

Report:
- plugin install method (plugin-dir vs marketplace) and version
- the cache path you wired, and confirmation the scripts/hooks symlinks point at source
- whether validation passed
- how to make the current session a Conductor master (`/conductor-cc:cd-init`)

Reference: docs/AI_INSTALL.zh.md in the repo has the full, reproducible steps.
```
