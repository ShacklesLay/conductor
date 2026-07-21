#!/usr/bin/env bash
# Claude Code Stop-hook entry — thin shim over the engine-neutral wip-nudge.sh core.
# The full logic (shared with codex/stop-wip-nudge.sh) lives in wip-nudge.sh; this
# only pins the engine so the correct transcript-counting filter is used. exec
# preserves stdin, so the hook JSON flows straight through to the core.
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/wip-nudge.sh" claude
