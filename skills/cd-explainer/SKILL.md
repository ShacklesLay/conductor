---
name: cd-explainer
description: "Open (or jump to) the fixed explainer sidecar CD-E01 — the dirty-questions session whose output never merges into the master. One per project."
---

<!-- AUTO-GENERATED from commands-src/cd-explainer.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — probe the environment** (is CD-E01 already open? is Orca/tmux available?). Run and
read the output (`$CODEX_HOME/skills/cd-explainer/scripts` is a symlink to the shared
scripts):

```bash
R="${CODEX_HOME:-$HOME/.codex}/skills/cd-explainer"; E="$(bash "$R/scripts/cd-tmux.sh" probe-env 2>/dev/null || echo none)"
echo "project-root: $PWD"; echo "runtime: $E"
if [ "$E" != "none" ]; then P="$(bash "$R/scripts/cd-tmux.sh" find-pane "CD-E01" 2>/dev/null)"; if [ -n "$P" ]; then echo "tab/pane: ${P%%|*} (${P##*|}) is already CD-E01 — retire/reset or focus it"; else echo "tab/pane: available ($E), no CD-E01 yet — spawn it"; fi; else echo "runtime: NOT available — give the user the manual steps"; fi
```

The explainer (`CD-E01`) is the project's **one fixed dirty-questions sidecar** — for tutorials, conceptual clarifications, and low-risk mechanically-verifiable doc/code sweeps (lint/refs/build clean, no taste/architecture judgment calls). Explanations are non-authoritative and never merge; real edits hand back via `/cd-notify CD-MAIN "<what changed> + commit/path"`. Cannot write `.conductor/` master records.

Run ONE call (reuses & focuses `CD-E01` if already live, otherwise spawns a new tab in the current Orca workspace; default `agy`, pass `codex` for Codex):

```bash
bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-explainer/scripts/cd-tmux.sh" spawn-explainer '$ARGUMENTS'
```

Off Orca, run `CD_ROLE=explainer agy --dangerously-skip-permissions` (or `codex --dangerously-bypass-hook-trust`) in a terminal in the project root.
