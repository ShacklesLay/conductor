#!/usr/bin/env bash
# install-agy.sh — install Conductor skills and non-destructively merge Conductor
# lifecycle hooks into Antigravity CLI (${AGY_CONFIG_DIR:-$HOME/.gemini/config}).
#
# Preserves all existing non-Conductor skills (e.g. orca-cli, orchestration) and
# all existing hooks.json top-level entries (e.g. orca-status). Re-runnable.
set -euo pipefail

command -v jq >/dev/null 2>&1 || { echo "install-agy.sh: jq required" >&2; exit 2; }

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
agy_dir="${AGY_CONFIG_DIR:-${AGY_PERSIST_ROOT:+$AGY_PERSIST_ROOT/.gemini/config}}"
agy_dir="${agy_dir:-$HOME/.gemini/config}"
skills_dst="$agy_dir/skills"
archive_root="$agy_dir/skills-archive"
shared_scripts_src="$repo_root/claude-code/scripts"
shared_scripts_dst="$skills_dst/shared_scripts"
hooks_file="$agy_dir/hooks.json"

skills=(conductor cd-complete cd-notify cd-bind cd-init cd-status cd-branch cd-propose
        cd-broadcast cd-merge cd-enter cd-refresh cd-explainer cd-secretary)
needs_scripts_link=(cd-init cd-propose cd-complete cd-bind cd-notify cd-broadcast cd-merge
                    cd-enter cd-refresh cd-explainer cd-secretary cd-branch cd-status)

mkdir -p "$skills_dst" "$archive_root"

contains() { local x="$1"; shift; for e in "$@"; do [[ "$e" == "$x" ]] && return 0; done; return 1; }

# Clean up legacy shared_scripts copy if present; link directly to canonical source
if [[ -e "$shared_scripts_dst" || -L "$shared_scripts_dst" ]]; then
  rm -rf "$shared_scripts_dst"
fi
chmod +x "$shared_scripts_src"/*.sh "$shared_scripts_src"/*.py 2>/dev/null || true

stamp="$(date +%Y%m%d-%H%M%S)"
for skill in "${skills[@]}"; do
  source_dir="$repo_root/antigravity/skills/$skill"
  target_dir="$skills_dst/$skill"

  if [[ ! -f "$source_dir/SKILL.md" ]]; then
    echo "Error: agy skill source not found or missing SKILL.md: $source_dir" >&2
    exit 1
  fi

  if [[ -e "$target_dir" || -L "$target_dir" ]]; then
    backup_dir="$archive_root/$skill.backup-$stamp"
    mv "$target_dir" "$backup_dir"
    echo "Existing $skill skill backed up to: $backup_dir"
  fi

  cp -R "$source_dir" "$target_dir"

  if contains "$skill" "${needs_scripts_link[@]}"; then
    ln -sfn "$shared_scripts_src" "$target_dir/scripts"
    echo "Linked $skill/scripts -> $shared_scripts_src"
  fi

  if [[ "$skill" == "cd-merge" && -f "$repo_root/claude-code/agents/cd-merge-verify.md" ]]; then
    mkdir -p "$target_dir/agents"
    cp "$repo_root/claude-code/agents/cd-merge-verify.md" "$target_dir/agents/cd-merge-verify.md"
    echo "Installed $skill/agents/cd-merge-verify.md"
  fi

  echo "Installed $skill skill to: $target_dir"
done

# Non-destructively merge .conductor into hooks.json while keeping orca-status intact
chmod +x "$repo_root/antigravity/"*.sh 2>/dev/null || true

if [[ ! -f "$hooks_file" ]] || ! jq -e . "$hooks_file" >/dev/null 2>&1; then
  printf '{}\n' > "$hooks_file"
else
  cp "$hooks_file" "$hooks_file.bak-$stamp"
fi

conductor_hooks="$(jq -nc --arg dir "$repo_root/antigravity" '{
  SessionStart: [
    {type: "command", command: ("bash '\''" + $dir + "/session-start.sh'\''"), timeout: 15}
  ],
  PreToolUse: [
    {
      matcher: "write_file|edit_file|run_command",
      hooks: [
        {type: "command", command: ("bash '\''" + $dir + "/pretooluse-guard.sh'\''"), timeout: 10}
      ]
    }
  ],
  PostToolUse: [
    {
      matcher: "write_file|edit_file|run_command",
      hooks: [
        {type: "command", command: ("bash '\''" + $dir + "/posttooluse-sync.sh'\''"), timeout: 10}
      ]
    }
  ],
  Stop: [
    {type: "command", command: ("bash '\''" + $dir + "/stop-wip-nudge.sh'\''"), timeout: 15}
  ]
}')"

tmp="$(mktemp)"
jq --argjson c "$conductor_hooks" '.conductor = $c' "$hooks_file" > "$tmp"
mv "$tmp" "$hooks_file"

echo
echo "Merged conductor hooks into: $hooks_file"
echo "All Antigravity Conductor skills installed: ${skills[*]}"
