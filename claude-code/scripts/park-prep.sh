#!/usr/bin/env bash
# Mechanical half of /conductor-cc:cd-park. Not a hook — a CLI the master calls.
# Everything here costs zero LLM tokens; the only cognitive work left in parking
# is distilling wip.md for branches whose own wip went stale (the master does
# that from `tail` output, instead of waking a cold 200K-token branch).
#
#   park-prep.sh survey            per-branch wip staleness + warmth table
#   park-prep.sh commit [reason]   WIP-commit project root + all dirty worktrees
#   park-prep.sh tail <sid> [n]    last n conversational entries of a transcript
#                                  (tool noise stripped) for master distillation

set -uo pipefail

CFG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
ROOT="${CLAUDE_PROJECT_DIR:-$PWD}"
CD_DIR="$ROOT/.conductor"
REG="$CD_DIR/registry.json"

STALE_AFTER=1800  # wip lagging transcript by more than this (s) => STALE
WARM_WINDOW=300   # transcript touched within this (s) => prompt cache likely warm

mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0; }

find_transcript() { # $1=sid -> path or empty
  [ -n "$1" ] && find "$CFG/projects" -name "$1.jsonl" 2>/dev/null | head -1
}

cmd_survey() {
  [ -f "$REG" ] || { echo "no registry at $REG"; return 1; }
  local now; now="$(date +%s)"
  printf '%-8s %-12s %-7s %s\n' "BRANCH" "WIP" "WARMTH" "DETAIL"
  jq -r '.branches | to_entries[] | select(.value.status=="active")
         | "\(.key)\t\(.value.bound_session_id // "")"' "$REG" |
  while IFS="$(printf '\t')" read -r bid sid; do
    local wip="$CD_DIR/branches/$bid/wip.md" tr verdict warmth detail=""
    tr="$(find_transcript "$sid")"
    if [ -z "$tr" ]; then
      verdict="NO_TRSCRPT"; warmth="-"; detail="sid=${sid:-none}; only wip/brief can survive"
    else
      local tm wm; tm="$(mtime "$tr")"; wm="$(mtime "$wip")"
      [ $(( now - tm )) -le "$WARM_WINDOW" ] && warmth="warm" || warmth="cold"
      if [ ! -f "$wip" ]; then verdict="MISSING"; detail="distill from: $tr"
      elif [ $(( tm - wm )) -gt "$STALE_AFTER" ]; then
        verdict="STALE"; detail="lags $(( (tm - wm) / 60 ))min; distill from: $tr"
      else verdict="FRESH"; detail="nothing to do"
      fi
    fi
    printf '%-8s %-12s %-7s %s\n' "$bid" "$verdict" "$warmth" "$detail"
  done
}

cmd_commit() {
  local reason="${1:-park}" wt rc=0
  git -C "$ROOT" worktree list --porcelain 2>/dev/null | awk '/^worktree /{print $2}' |
  while read -r wt; do
    [ -n "$(git -C "$wt" status --porcelain 2>/dev/null)" ] || { echo "clean: $wt"; continue; }
    git -C "$wt" add -A &&
      git -C "$wt" commit -q -m "WIP(park): $reason" &&
      echo "committed: $wt ($(git -C "$wt" rev-parse --short HEAD))" ||
      { echo "FAILED to commit: $wt" >&2; rc=1; }
  done
  return "$rc"
}

cmd_tail() { # $1=sid $2=n
  local sid="$1" n="${2:-30}" tr
  tr="$(find_transcript "$sid")"
  [ -n "$tr" ] || { echo "no transcript for sid $sid under $CFG/projects" >&2; return 1; }
  # Last n conversational entries; tool_use/tool_result noise stripped, texts truncated.
  tail -n 800 "$tr" | jq -r '
    select(.type=="user" or .type=="assistant") | .message as $m
    | (if ($m.content|type)=="string" then $m.content
       else ([$m.content[]? | select(.type=="text") | .text] | join("\n")) end) as $t
    | select(($t|length) > 0)
    | "[\($m.role)] \($t[0:1500])"' 2>/dev/null | tail -n "$n"
}

case "${1:-}" in
  survey) cmd_survey ;;
  commit) shift; cmd_commit "$*" ;;
  tail)   shift; cmd_tail "$@" ;;
  *) echo "usage: park-prep.sh survey | commit [reason] | tail <sid> [n]" >&2; exit 2 ;;
esac
