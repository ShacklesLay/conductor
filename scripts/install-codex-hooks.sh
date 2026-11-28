#!/usr/bin/env bash
# install-codex-hooks.sh — idempotently merge Conductor hooks into ${CODEX_HOME:-$HOME/.codex}/hooks.json
# while preserving all existing Orca (orca-agent-hook-form=1), Feishu, and custom hooks.
set -euo pipefail

command -v jq >/dev/null 2>&1 || { echo "install-codex-hooks.sh: jq required" >&2; exit 2; }

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
codex_dir="$repo_root/codex"
codex_home="${CODEX_HOME:-$HOME/.codex}"
hooks_file="$codex_home/hooks.json"

mkdir -p "$codex_home"
chmod +x "$codex_dir/"*.sh 2>/dev/null || true

stamp="$(date +%Y%m%d-%H%M%S)"
if [[ ! -f "$hooks_file" ]] || ! jq -e . "$hooks_file" >/dev/null 2>&1; then
  printf '{"hooks":{}}\n' > "$hooks_file"
else
  cp "$hooks_file" "$hooks_file.bak-$stamp"
fi

tmp="$(mktemp)"
jq --arg ss "bash '$codex_dir/session-start.sh'" \
   --arg mg "bash '$codex_dir/pretooluse-mergegate.sh'" \
   --arg post "bash '$codex_dir/posttooluse-sync.sh'" \
   --arg stop "bash '$codex_dir/stop-wip-nudge.sh'" \
   '
   def strip_conductor:
     [ (. // [])[]
       | select(((.hooks // []) | any((.command // "") | test("(/codex/(session-start|pretooluse-mergegate|posttooluse-sync|stop-wip-nudge)\\.sh|wip-nudge\\.sh)"))) | not)
     ];
   def mk_entry($cmd):
     {"hooks":[{"type":"command","command":$cmd,"timeout":10}]};
   .hooks = (.hooks // {})
   | .hooks.SessionStart = ((.hooks.SessionStart | strip_conductor) + [mk_entry($ss)])
   | .hooks.PreToolUse   = ((.hooks.PreToolUse   | strip_conductor) + [mk_entry($mg)])
   | .hooks.PostToolUse  = ((.hooks.PostToolUse  | strip_conductor) + [mk_entry($post)])
   | .hooks.Stop         = ((.hooks.Stop         | strip_conductor) + [mk_entry($stop)])
   ' "$hooks_file" > "$tmp"
mv "$tmp" "$hooks_file"

echo "Merged Conductor hooks into: $hooks_file (Orca/Feishu/existing hooks preserved)"
