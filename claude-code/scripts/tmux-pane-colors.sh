#!/usr/bin/env bash
# Assign and persist pane-local tmux colours independently of application/branch identity.
set -euo pipefail

DEFAULT_PALETTE="colour117 colour150 colour215 colour183 colour210 colour222 colour109 colour147 colour39 colour114 colour203 colour141 colour179 colour168 colour45 colour99"

die() {
  printf 'tmux-pane-colors: %s\n' "$*" >&2
  exit 2
}

tmux_ready() {
  [[ -n "${TMUX:-}" ]] || die "TMUX is unset; run through tmux run-shell"
  tmux display-message -p '#{pid}' >/dev/null 2>&1 \
    || die "cannot reach the current tmux server"
}

state_file() {
  local configured
  configured="$(tmux show-options -gqv @pane-color-state 2>/dev/null || true)"
  [[ -n "$configured" ]] \
    || die "global option @pane-color-state is unset"
  printf '%s\n' "$configured"
}

load_palette() {
  local configured
  configured="$(tmux show-options -gqv @pane-color-palette 2>/dev/null || true)"
  read -r -a PALETTE <<< "${configured:-$DEFAULT_PALETTE}"
  ((${#PALETTE[@]} > 0)) || die "the pane colour palette is empty"
  local colour
  for colour in "${PALETTE[@]}"; do
    valid_colour "$colour" || die "invalid palette colour: $colour"
  done
}

valid_colour() {
  local colour="${1:-}" value
  if [[ "$colour" =~ ^colour([0-9]{1,3})$ ]]; then
    value="${BASH_REMATCH[1]}"
    ((10#$value <= 255))
    return
  fi
  [[ "$colour" =~ ^#[0-9A-Fa-f]{6}$ ]]
}

pane_option() {
  local target="$1" option="$2"
  tmux show-options -pqv -t "$target" "$option" 2>/dev/null || true
}

legacy_colour() {
  local target="$1" style candidate
  style="$(tmux show-options -pv -t "$target" window-style 2>/dev/null || true)"
  if [[ "$style" =~ (^|,)fg=(colour[0-9]{1,3}|#[0-9A-Fa-f]{6})($|,) ]]; then
    candidate="${BASH_REMATCH[2]}"
    valid_colour "$candidate" && printf '%s\n' "$candidate"
  fi
}

least_used_colour() {
  local colour used best best_count count
  declare -A counts=()
  for colour in "${PALETTE[@]}"; do
    counts["$colour"]=0
  done
  while IFS= read -r used; do
    [[ -n "$used" && -v "counts[$used]" ]] || continue
    counts["$used"]=$((counts["$used"] + 1))
  done < <(tmux list-panes -a -F '#{@pane_color}')

  best="${PALETTE[0]}"
  best_count="${counts[$best]}"
  for colour in "${PALETTE[@]}"; do
    count="${counts[$colour]}"
    if ((count < best_count)); then
      best="$colour"
      best_count="$count"
    fi
  done
  printf '%s\n' "$best"
}

apply_colour() {
  local target="$1" colour="$2"
  valid_colour "$colour" || return 1
  tmux set-option -p -t "$target" @pane_color "$colour"
  tmux set-option -p -t "$target" window-style "fg=$colour"
  tmux set-option -p -t "$target" window-active-style "fg=$colour"
}

assign_unlocked() {
  local target="$1" colour
  tmux display-message -p -t "$target" '#{pane_id}' >/dev/null 2>&1 || return 0
  colour="$(pane_option "$target" @pane_color)"
  if [[ -z "$colour" ]]; then
    # Preserve colours applied before this facility existed, then own them via
    # @pane_color so subsequent save/restore no longer depends on their origin.
    colour="$(legacy_colour "$target")"
  fi
  if [[ -z "$colour" ]]; then
    colour="$(least_used_colour)"
  fi
  apply_colour "$target" "$colour"
}

apply_all_unlocked() {
  local target
  while IFS= read -r target; do
    [[ -n "$target" ]] && assign_unlocked "$target"
  done < <(tmux list-panes -a -F '#{pane_id}')
}

save_unlocked() {
  local state tmp
  apply_all_unlocked
  state="$(state_file)"
  mkdir -p "$(dirname "$state")"
  tmp="$(mktemp "${state}.tmp.XXXXXX")"
  {
    printf 'version\t1\n'
    tmux list-panes -a -F $'pane\t#{session_name}\t#{window_index}\t#{pane_index}\t#{@pane_color}'
  } > "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$state"
}

restore_unlocked() {
  local state kind session window pane colour target
  state="$(state_file)"
  if [[ -f "$state" ]]; then
    while IFS=$'\t' read -r kind session window pane colour; do
      [[ "$kind" == "pane" ]] || continue
      valid_colour "$colour" || continue
      target="${session}:${window}.${pane}"
      tmux display-message -p -t "$target" '#{pane_id}' >/dev/null 2>&1 || continue
      apply_colour "$target" "$colour"
    done < "$state"
  fi
  # A restore into a non-empty server may contain panes absent from the snapshot.
  # Colour only those missing mappings after the saved mappings are back in place.
  apply_all_unlocked
}

with_lock() {
  local state lock_file
  state="$(state_file)"
  mkdir -p "$(dirname "$state")"
  lock_file="${state}.lock"
  exec 9>"$lock_file"
  flock 9
  "$@"
}

main() {
  local action="${1:-}" target="${2:-}"
  tmux_ready
  load_palette
  case "$action" in
    assign)
      [[ -n "$target" ]] || target="$(tmux display-message -p '#{pane_id}')"
      with_lock assign_unlocked "$target"
      ;;
    apply-all)
      with_lock apply_all_unlocked
      ;;
    save)
      # tmux-resurrect appends its layout snapshot path to post-save hooks. The
      # colour sidecar deliberately has one stable path, so that argument is ignored.
      with_lock save_unlocked
      ;;
    restore)
      with_lock restore_unlocked
      ;;
    *)
      die "usage: $0 {assign [pane]|apply-all|save|restore}"
      ;;
  esac
}

main "$@"
