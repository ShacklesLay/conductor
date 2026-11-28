The explainer (`CD-E01`) is the project's **one fixed dirty-questions sidecar** — for tutorials, conceptual clarifications, and low-risk mechanically-verifiable doc/code sweeps (lint/refs/build clean, no taste/architecture judgment calls). Explanations are non-authoritative and never merge; real edits hand back via `/cd-notify CD-MAIN "<what changed> + commit/path"`. Cannot write `.conductor/` master records.

Run ONE call (reuses & focuses `CD-E01` if already live, otherwise spawns a new tab in the current Orca workspace; default `agy`, pass `codex` for Codex):

```bash
bash "@@PLUGIN_ROOT@@/scripts/cd-tmux.sh" spawn-explainer '$ARGUMENTS'
```

Off Orca, run `CD_ROLE=explainer agy --dangerously-skip-permissions` (or `codex --dangerously-bypass-hook-trust`) in a terminal in the project root.
