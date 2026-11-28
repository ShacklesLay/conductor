#!/usr/bin/env bash
# Shared tmux helpers for conductor-cc command files.
#
# WHY THIS EXISTS: slash-command argument substitution rewrites $1/$2/…/$9 (and
# $ARGUMENTS) inside a command body BEFORE bash ever sees it. Inline awk like
# `awk '$2==b'` or a helper `cd_relayout(){ local me="$1"; … }` therefore has its
# field refs / positional args silently clobbered (→ `awk '==b'` syntax errors,
# → "pane: none" misjudgments, → broken layout). Moving the logic into a real
# script makes $1/$2 ordinary bash positionals again, immune to that rewrite.
# Command files call this; they keep only $ARGUMENTS / $TMUX_PANE substitutions.
set -uo pipefail

_cd_proj_root() {
  # nearest ancestor of $PWD containing .conductor/ ; fall back to git toplevel, then cwd
  local d; d=$(pwd)
  while [ "$d" != "/" ]; do
    [ -d "$d/.conductor" ] && { printf '%s\n' "$d"; return 0; }
    d=$(dirname "$d")
  done
  git rev-parse --show-toplevel 2>/dev/null || pwd
}

# --- pane ownership (which .conductor a pane belongs to) -------------------------
# WHY: branch ids are only unique WITHIN one .conductor — every registry allocates from CD-001
# and every master is stamped CD-MAIN. A repo may hold several conductors (one per module
# working dir, e.g. <repo>/moduleA/.conductor beside <repo>/.conductor), and their panes can
# share one tmux session. find-pane scans the whole session (`list-panes -s`), so without an
# owner check `deliver CD-003` / `deliver master` could land in ANOTHER conductor's pane and
# report success. Every pane therefore also carries @cd_conductor = the PHYSICAL path of the
# .conductor dir it belongs to. Physical (pwd -P) so a worktree that symlinks the project's
# .conductor (see cd-enter Notes) resolves to the same owner as the master it serves.

_cd_conductor_of() {
  # _cd_conductor_of <path> -> physical path of the nearest ancestor .conductor dir; empty if none.
  local d="${1:-}"
  [ -n "$d" ] || return 0
  while [ -n "$d" ] && [ "$d" != "/" ]; do
    if [ -d "$d/.conductor" ]; then (cd "$d/.conductor" 2>/dev/null && pwd -P); return 0; fi
    d=$(dirname "$d")
  done
}

_cd_pane_owner() {
  # _cd_pane_owner <@cd_conductor value> <pane_current_path> -> the pane's owning .conductor.
  # Stamped panes answer from the stamp. Panes stamped before this existed (or by a path that
  # never stamps) fall back to the conductor their working directory sits in — a pane spawned by
  # cd-enter starts in its project root, so that is the same answer for every legacy branch pane.
  if [ -n "${1:-}" ]; then printf '%s' "$1"; else _cd_conductor_of "${2:-}"; fi
}

_cd_use_orca() {
  [ "${CD_ORCA_DISABLE:-0}" = "1" ] && return 1
  [ "${CD_RUNTIME_BACKEND:-}" = "orca" ] && return 0
  [ "${CD_RUNTIME_BACKEND:-}" = "tmux" ] && return 1
  [ -n "${TMUX:-}" ] && return 1
  if [ -z "${ORCA_PANE_KEY:-}${ORCA_TERMINAL_HANDLE:-}" ] && [ "${TERM_PROGRAM:-}" != "Orca" ]; then
    return 1
  fi
  local wt="${ORCA_WORKTREE_ID:-}"
  case "$wt" in
    *::*)
      local wt_path="${wt#*::}" cwd_real wt_real cd_parent cd_wt
      wt_path="${wt_path%%::*}"
      cwd_real="$(pwd -P 2>/dev/null || pwd)"
      wt_real="$(cd "$wt_path" 2>/dev/null && pwd -P || printf '%s' "$wt_path")"
      case "$cwd_real" in "$wt_real"|"$wt_real"/*) return 0 ;; esac
      case "$wt_real" in "$cwd_real"|"$cwd_real"/*) return 0 ;; esac
      cd_parent="$(_cd_conductor_of "$cwd_real")"
      if [ -n "$cd_parent" ]; then
        cd_wt="$(_cd_conductor_of "$wt_real")"
        [ -n "$cd_wt" ] && [ "$cd_wt" = "$cd_parent" ] && return 0
      fi
      return 1
      ;;
  esac
  return 0
}

_cd_session_id() {
  if [ -n "${CD_SID:-}" ]; then printf '%s' "$CD_SID"; return 0; fi
  if [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then printf '%s' "$CLAUDE_CODE_SESSION_ID"; return 0; fi
  if [ -n "${CLAUDE_SESSION_ID:-}" ]; then printf '%s' "$CLAUDE_SESSION_ID"; return 0; fi
  if [ -n "${CODEX_THREAD_ID:-}" ]; then printf '%s' "$CODEX_THREAD_ID"; return 0; fi
  if [ -n "${ANTIGRAVITY_SOURCE_METADATA:-}" ]; then
    python3 -c 'import json,os
try:
  d=json.loads(os.environ.get("ANTIGRAVITY_SOURCE_METADATA",""))
  print(((d.get("tool") or {}).get("conversationId") or d.get("conversationId") or "").strip(), end="")
except Exception:
  pass' 2>/dev/null
  fi
}

# --- delivery verification ----------------------------------------------------
# WHY: `tmux send-keys` returns 0 whenever *tmux* accepted the keystrokes. It says
# nothing about whether the target TUI SUBMITTED them, and the gap is real: with the
# Enter landing inside the TUI's paste-ingest window the text stays in the composer
# while every exit code on the path still reads 0. The only honest evidence is the
# target pane's own screen, so read it.
#
# THE CRITERION IS DELIBERATELY ENGINE-NEUTRAL. tmux reports the pane's cursor
# position, and every TUI parks its cursor on the input caret. Take the line the
# cursor sits on, strip the leading run of whitespace and symbols (the prompt glyph,
# whatever it happens to be), and ask whether anything is left: empty = the composer
# submitted and cleared, non-empty = it is still holding text. Three tempting
# alternatives are wrong here:
#   - matching a prompt-glyph table (`❯`, codex's, …) — codex's glyph is not testable
#     from a claude pane, and a wrong table turns every codex notify into a false red;
#   - matching known stuck strings ("paste again to expand") — covers only the failure
#     modes already seen, so the next one goes back to passing silently;
#   - asking "is the message text on screen" — a SUBMITTED message is on screen too
#     (claude renders sent history behind the same `❯` prefix), so it cannot discriminate.
#
# TWO THINGS THE CURSOR LINE ALONE CANNOT TELL YOU, both measured on live panes:
#   - tmux COPY-MODE. Scrolling a pane back (prefix + `[`, the normal way to copy text out of
#     an agent pane) leaves cursor_y and capture-pane answering perfectly normally — about the
#     scrolled view. The composer reads "clear" while every keystroke sent goes to copy-mode's
#     own key table and reaches the agent never. Measured: DELIVERED, exit 0, zero occurrences
#     of the message in the receiver's scrollback. `pane_in_mode` is the only honest signal.
#   - GHOST TEXT. Claude Code renders a suggested next instruction inside the composer, dimmed
#     and unaccepted; a plain capture cannot tell it from something a human typed, so the pane
#     reads "holding" and delivery is refused forever. Measured on 7 live panes at once,
#     branch panes included — a false RED that silences the whole channel while looking like
#     correct caution. The distinction only survives with `capture-pane -e`: ghost text sits
#     inside an SGR 2 (dim) span, typed text never does.
_cd_strip_prompt() {
  # stdin -> the line with its leading prompt glyph / whitespace / punctuation removed
  LC_ALL="${CD_TMUX_LOCALE:-C.UTF-8}" sed -E 's/^[[:space:]]*//; s/^[^[:alnum:]]*//; s/[[:space:]]*$//'
}

_cd_visible_text() {
  # stdin: ONE `capture-pane -e` line -> stdout: only what a human actually typed.
  # Drops every character printed while SGR 2 (dim) is in effect, then removes the escape
  # sequences themselves. Parsing the parameters properly is load-bearing, not pedantry:
  # `38;5;2` is *colour index 2*, and a scan that merely looks for a "2" among the parameters
  # would read the prompt's own colour as dimness and silently blank the whole line.
  python3 -c '
import sys
data = sys.stdin.read()
out, dim, i, n = [], False, 0, len(data)
while i < n:
    c = data[i]
    if c == "\x1b" and i + 1 < n and data[i+1] == "[":
        j = i + 2
        while j < n and not ("\x40" <= data[j] <= "\x7e"):
            j += 1
        if j >= n:
            break
        if data[j] == "m":
            p = data[i+2:j].split(";")
            k = 0
            while k < len(p):
                v = int(p[k]) if p[k].isdigit() else 0
                if v in (38, 48, 58):
                    nxt = p[k+1] if k + 1 < len(p) else ""
                    k += 3 if nxt == "5" else 5 if nxt == "2" else 1
                elif v == 2:
                    dim = True; k += 1
                elif v in (0, 22):
                    dim = False; k += 1
                else:
                    k += 1
        i = j + 1
        continue
    if c == "\x1b":
        i += 1
        continue
    if not dim:
        out.append(c)
    i += 1
sys.stdout.write("".join(out))
' 2>/dev/null
}

_cd_reader_usable() {
  # Probe both halves of the read instead of assuming them, with one sample that fails loudly
  # if either breaks: a dim ghost suggestion that must disappear, and CJK that must survive.
  # The sed strip is only correct in a UTF-8 locale (under LC_ALL=C, [[:alnum:]] is ASCII-only,
  # so a composer full of Chinese strips to empty and a HELD message reads as delivered), and
  # without python3 the dim span cannot be removed at all.
  command -v python3 >/dev/null 2>&1 || return 1
  [ "$(printf '\033[38;5;246m❯ \033[2m建议文本\033[0m 真实文字' | _cd_visible_text | _cd_strip_prompt)" = "真实文字" ]
}

_cd_composer_state() {
  # _cd_composer_state <pane> -> prints "clear" | "holding"; exit 2 = cannot be read.
  # Callers MUST treat exit 2 as "not delivered": an unverifiable send is indistinguishable
  # from a failed one, and guessing "probably fine" is how this whole class of bug survives.
  local pane="$1" cy line mode
  _cd_reader_usable || return 2
  mode="$(tmux display-message -p -t "$pane" '#{pane_in_mode}' 2>/dev/null)" || return 2
  case "$mode" in ''|*[!0-9]*) return 2 ;; esac
  # In a mode (copy-mode, view-mode, …) the pane is not accepting input at all, so nothing may
  # be sent — and the screen it shows is the scrolled view, not the composer, so the rest of
  # this function would be reading the wrong thing anyway.
  [ "$mode" != "0" ] && { printf 'holding\n'; return 0; }
  cy="$(tmux display-message -p -t "$pane" '#{cursor_y}' 2>/dev/null)" || return 2
  case "$cy" in ''|*[!0-9]*) return 2 ;; esac
  line="$(tmux capture-pane -e -t "$pane" -p 2>/dev/null | sed -n "$((cy + 1))p")" || return 2
  if [ -z "$(printf '%s' "$line" | _cd_visible_text | _cd_strip_prompt)" ]; then
    printf 'clear\n'
  else
    printf 'holding\n'
  fi
}

sub="${1:-}"; [ "$#" -gt 0 ] && shift

case "$sub" in
  find-pane)
    if _cd_use_orca; then
      exec python3 "$(dirname "$0")/cd-orca.py" find-pane "$@"
    fi
    # find-pane <branch-id> -> prints "<pane_id>|<pane_current_command>" for that branch's pane.
    # Prints nothing on no match / off-tmux.
    #
    # Two matchers, in order:
    #   1. the @cd_branch tmux PANE OPTION, stamped by `brand-pane` — which runs both at spawn
    #      (cd-enter) and at bind (cd-bind). This is the reliable anchor: it is conductor's own
    #      metadata, and no agent CLI ever touches it.
    #   2. legacy title match — exact id, or the decorated "[CD-NNN]…" form.
    #
    # WHY (1) EXISTS: titles are NOT engine-neutral. Claude Code rewrites a bare pane title to
    # "… [CD-NNN][role] …", which still contains the id, so matcher (2) worked as long as every
    # pane was claude. codex overwrites the title with its own text (the repo/cwd name) and keeps
    # NO branch id, so a codex pane became invisible to cd-broadcast / cd-notify / the cd-enter
    # already-exists check. Matcher (2) stays for panes spawned before this change.
    b="${1:-}"; [ -n "$b" ] || exit 0
    # "master" is the natural word callers use for the control-room pane, but that pane is stamped
    # @cd_branch=CD-MAIN (session-start.sh), not "master". Accept "master" as an alias so a branch's
    # cd-notify/broadcast resolves the master without the caller having to know the CD-MAIN id.
    [ "$b" = "master" ] && b="CD-MAIN"
    [ -n "${TMUX:-}" ] || exit 0
    # Only panes owned by THIS conductor are candidates (see "pane ownership" above). Off any
    # conductor (no .conductor above cwd) there is nothing to scope by, so the filter is skipped.
    mine="$(_cd_conductor_of "$(pwd -P)")"
    # Two passes so a stamped match always beats a legacy title match, whatever the pane order.
    # title is read last so a '|' inside it cannot shift the earlier fields.
    panes="$(tmux list-panes -s -F '#{pane_id}|#{pane_current_command}|#{@cd_branch}|#{@cd_conductor}|#{pane_current_path}|#{pane_title}' 2>/dev/null)"
    for pass in mark title; do
      while IFS='|' read -r pid cur mark owner path title; do
        [ -n "$pid" ] || continue
        if [ "$pass" = mark ]; then
          [ "$mark" = "$b" ] || continue
        else
          case "$title" in "$b"|*"[$b]"*) ;; *) continue ;; esac
        fi
        [ -z "$mine" ] || [ "$(_cd_pane_owner "$owner" "$path")" = "$mine" ] || continue
        printf '%s|%s\n' "$pid" "$cur"; exit 0
      done <<< "$panes"
    done
    exit 0
    ;;
  brand-pane)
    if _cd_use_orca; then
      exec python3 "$(dirname "$0")/cd-orca.py" brand-pane "$@"
    fi
    # brand-pane <branch-id> [<pane>] -> stamp conductor's IDENTITY metadata onto a pane.
    # <pane> defaults to $TMUX_PANE (the caller's own pane) — that default is what lets cd-bind
    # brand the session it is running in without the command body knowing any tmux syntax.
    #
    # WHY THIS EXISTS: @cd_branch is the anchor find-pane matches on, and find-pane is the SHARED
    # lookup behind cd-notify, cd-broadcast, cd-refresh, cd-explainer, cd-enter's already-exists
    # check, and cd-merge's pane retirement. Until now ONLY spawn-branch stamped it, so a session
    # bound through cd-bind (the "discuss first, bind later" flow) was invisible to every one of
    # them — and invisible SILENTLY: cd-notify hard-failed, cd-enter opened a second pane for a
    # branch already running, and cd-merge printed "nothing to retire" while leaving the pane up.
    # spawn-branch now calls this too, so the stamping has exactly ONE implementation.
    #
    # SCOPE IS IDENTITY/LABELLING ONLY. Two neighbours are deliberately NOT here:
    #   * layout -> `relayout`, its own subcommand. spawn-branch calls it separately because a NEW
    #     pane changes the window geometry; re-arranging the window under an already-working pane
    #     (the cd-bind case) would be a disruption, not a service.
    #   * colour -> tmux's own global hooks (after-split-window / after-new-window /
    #     after-new-session -> tmux-pane-colors.sh assign). EVERY pane is coloured that way,
    #     including panes conductor never created, and 49d3aa9 deliberately decoupled pane-local
    #     colour from branch identity. Re-adding colour here would duplicate a tmux hook and
    #     reverse that refactor.
    b="${1:-}"; [ -n "$b" ] || { echo "brand-pane: branch id required" >&2; exit 2; }
    pane="${2:-$(python3 "$(dirname "$0")/session-pane.py" "${CODEX_THREAD_ID:-${CD_SID:-${CLAUDE_SESSION_ID:-}}}")}"
    { [ -n "${TMUX:-}" ] && [ -n "$pane" ]; } || exit 0   # off-tmux: silent no-op, as elsewhere here
    root="$(_cd_proj_root)"
    st="$(jq -r --arg x "$b" '.branches[$x].stable_title // $x' \
          "$root/.conductor/registry.json" 2>/dev/null || echo "$b")"
    [ -n "$st" ] || st="$b"
    tmux set -p -t "$pane" @cd_branch "$b" 2>/dev/null || true
    bash "$0" stamp-conductor "$pane" 2>/dev/null || true
    # @custom_title is stamped for EVERY engine, not just codex. Nothing in conductor reads it
    # (targeting always goes through @cd_branch); it is purely a human label for tmux configs that
    # render one. Codex needs it because codex overwrites pane_title with a generic cwd label — but
    # a CLAUDE pane bound via cd-bind is in the same position, since its own title carries no
    # branch id until the next SessionStart renames the session.
    tmux set -p -t "$pane" @custom_title "$st" 2>/dev/null || true
    tmux select-pane -t "$pane" -T "$b" 2>/dev/null || true
    tmux set -w -t "$pane" pane-border-status top 2>/dev/null || true
    exit 0
    ;;
  sync-session-pane)
    if _cd_use_orca; then
      exec python3 "$(dirname "$0")/cd-orca.py" sync-session-pane "$@"
    fi
    # A binding is authoritative; the pane is only its terminal view. Never stamp
    # a shared server's inherited TMUX_PANE when this session has no proven view.
    sid="${1:-}"; b="${2:-}"; owner="${3:-}"
    [ -n "$sid" ] && [ -n "$b" ] || exit 1
    pane="$(python3 "$(dirname "$0")/session-pane.py" "$sid")"
    [ -n "$pane" ] || exit 1
    bash "$0" brand-pane "$b" "$pane" || exit 1
    tmux set -p -t "$pane" @cd_session "$sid" 2>/dev/null || exit 1
    [ -z "$owner" ] || bash "$0" stamp-conductor "$pane" "$owner"
    printf '%s\n' "$pane"
    ;;
  clear-session-pane)
    if _cd_use_orca; then
      exec python3 "$(dirname "$0")/cd-orca.py" clear-session-pane "$@"
    fi
    # A terminal reused for an unbound thread must stop advertising its old branch.
    sid="${1:-}"; [ -n "$sid" ] || exit 1
    pane="$(python3 "$(dirname "$0")/session-pane.py" "$sid")"
    [ -n "$pane" ] || exit 1
    old="$(tmux show-options -p -t "$pane" -v @cd_branch 2>/dev/null || true)"
    title="$(tmux display-message -p -t "$pane" '#{pane_title}' 2>/dev/null || true)"
    for option in @cd_branch @cd_conductor @cd_session @custom_title; do
      tmux set-option -p -u -t "$pane" "$option" 2>/dev/null || true
    done
    if [ -n "$old" ]; then
      case "$title" in "$old"|*"[$old]"*) tmux select-pane -t "$pane" -T unbound 2>/dev/null || true ;; esac
    fi
    ;;
  stamp-conductor)
    if _cd_use_orca; then
      exec python3 "$(dirname "$0")/cd-orca.py" stamp-conductor "$@"
    fi
    # stamp-conductor [<pane>] [<conductor-dir>] -> set @cd_conductor (the pane's owner, see
    # "pane ownership" above). <pane> defaults to $TMUX_PANE; <conductor-dir> defaults to the
    # .conductor above cwd. Called by brand-pane and by every path that stamps @cd_branch
    # without it (cd-init's CD-MAIN, the session-start master stamp, cd-explainer's CD-E01).
    pane="${1:-${TMUX_PANE:-}}"
    { [ -n "${TMUX:-}" ] && [ -n "$pane" ]; } || exit 0
    if [ -n "${2:-}" ]; then
      owner="$(cd "$2" 2>/dev/null && pwd -P)"
    else
      owner="$(_cd_conductor_of "$(pwd -P)")"
    fi
    [ -n "$owner" ] || exit 0
    tmux set -p -t "$pane" @cd_conductor "$owner" 2>/dev/null || true
    exit 0
    ;;
  relayout)
    # relayout <master-pane> -> adaptive layout. >4 panes in the window => two-row
    # (master + CD-E01 explainer top, branch panes evened across bottom); <=4 =>
    # even-horizontal columns. No-op in Orca / off-tmux / on resolution failure.
    _cd_use_orca && exit 0
    me="${1:-}"; [ -n "$me" ] || exit 0
    [ -n "${TMUX:-}" ] || exit 0
    win=$(tmux display-message -p -t "$me" '#{window_id}' 2>/dev/null) || exit 0
    if [ "$(tmux list-panes -t "$win" 2>/dev/null | wc -l)" -le 4 ]; then
      tmux select-layout -t "$win" even-horizontal 2>/dev/null; exit 0
    fi
    tmux select-layout -t "$win" main-horizontal 2>/dev/null
    # Find the explainer pane by @cd_branch FIRST (conductor's own metadata, codex-proof), then
    # fall back to a title match for legacy panes. A codex explainer overwrites pane_title with its
    # cwd name, so a title-only match missed it and the two-row layout kept recurring — same root
    # cause as find-pane's matcher (origin: CD-E01 diag 2026-07-24).
    # Ownership-scoped like find-pane: another conductor's explainer in the same window is not ours.
    exp=""
    mine="$(_cd_conductor_of "$(pwd -P)")"
    while IFS='|' read -r pid mark owner path title; do
      [ -z "$mine" ] || [ "$(_cd_pane_owner "$owner" "$path")" = "$mine" ] || continue
      [ "$mark" = "CD-E01" ] && { exp="$pid"; break; }
      case "$title" in *CD-E01*) exp="$pid"; break ;; esac
    done < <(tmux list-panes -t "$win" -F '#{pane_id}|#{@cd_branch}|#{@cd_conductor}|#{pane_current_path}|#{pane_title}' 2>/dev/null)
    if [ -n "$exp" ] && [ "$exp" != "$me" ]; then
      tmux join-pane -h -s "$exp" -t "$me" 2>/dev/null
      btop=$(tmux list-panes -t "$win" -F '#{pane_top}' 2>/dev/null | sort -n | tail -1)
      bottom=()
      while IFS= read -r pid; do [ -n "$pid" ] && bottom+=("$pid"); done \
        < <(tmux list-panes -t "$win" -f "#{==:#{pane_top},$btop}" -F '#{pane_id}' 2>/dev/null)
      n=${#bottom[@]}
      ww=$(tmux display-message -p -t "$win" '#{window_width}' 2>/dev/null)
      if [ "$n" -gt 1 ] && [ -n "$ww" ]; then
        even=$(( (ww - (n - 1)) / n ))
        i=0
        while [ "$i" -lt $(( n - 1 )) ]; do
          tmux resize-pane -t "${bottom[$i]}" -x "$even" 2>/dev/null
          i=$(( i + 1 ))
        done
      fi
    fi
    exit 0
    ;;
  resolve-account)
    # resolve-account <arg> [base-dir] -> print the resolved account home for a friendly
    # account arg, so `/cd-enter CD-001 A` works without typing a full path.
    # [base-dir] is the CURRENT home to resolve siblings against; it defaults to
    # CLAUDE_CONFIG_DIR (claude engine). A codex spawn passes CODEX_HOME instead, so the
    # same `A`/`B` alias picks `<codex-parent>/config-B` — one alias scheme, both engines.
    #   absolute path (/...)  -> printed as-is
    #   otherwise             -> resolved against the *parent* of the current
    #                            CLAUDE_CONFIG_DIR (sibling config dirs): tries
    #                            "<parent>/<arg>" then "<parent>/config-<arg>",
    #                            printing the first that EXISTS; if neither exists,
    #                            prints "<parent>/<arg>" as a best guess so the caller
    #                            can report it as not-found.
    #   empty arg             -> prints nothing.
    a="${1:-}"; [ -n "$a" ] || exit 0
    case "$a" in
      /*) printf '%s\n' "$a"; exit 0 ;;
    esac
    cfg="${2:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}"; parent="$(dirname "$cfg")"
    for cand in "$parent/$a" "$parent/config-$a"; do
      [ -d "$cand" ] && { printf '%s\n' "$cand"; exit 0; }
    done
    printf '%s\n' "$parent/$a"
    exit 0
    ;;
  resolve-spawn)
    # resolve-spawn <raw $ARGUMENTS> -> print "<branch>|<engine>|<account-config-dir>|<codex-profile>".
    #
    # Accepted forms (engine and account are both optional, engine may come in either slot
    # so old muscle memory keeps working):
    #   CD-001                    -> CD-001|claude||
    #   CD-001 codex              -> CD-001|codex||chatgpt
    #   CD-001 codex api          -> CD-001|codex||api
    #   CD-001 codex aigw         -> CD-001|codex||api (legacy alias)
    #   CD-001 A                  -> CD-001|claude|<parent>/config-A| (legacy 2-arg form)
    #   CD-001 claude A           -> CD-001|claude|<parent>/config-A|
    #   CD-001 A codex            -> CD-001|codex|<parent>/config-A|chatgpt
    #
    #   CD-001 codex B            -> CD-001|codex|<codex-parent>/config-B|chatgpt
    #
    # Engine is matched by exact token, so an account literally named "codex" is the only
    # ambiguity — name accounts anything else. Account resolution reuses resolve-account
    # against the ENGINE'S OWN home: CLAUDE_CONFIG_DIR for claude, CODEX_HOME for codex.
    # The account field therefore carries a CLAUDE_CONFIG_DIR or a CODEX_HOME depending on
    # the engine, and spawn-branch exports whichever one matches.
    raw="$*"
    b=""; eng=""; acct_raw=""; profile=""; skip_next=0
    for tok in $raw; do
      if [ "$skip_next" -eq 1 ]; then skip_next=0; continue; fi
      case "$tok" in
        --workspace|--ws) skip_next=1; continue ;;
        --workspace=*|--ws=*|--worktree|--new-workspace|--here|--same-workspace) continue ;;
      esac
      if [ -z "$b" ]; then b="$tok"; continue; fi
      case "$tok" in
        agy|antigravity) eng="agy" ;;
        claude|codex) eng="$tok" ;;
        api|chatgpt) profile="$tok" ;;
        aigw) profile="api" ;;
        *) [ -z "$acct_raw" ] && acct_raw="$tok" ;;
      esac
    done
    [ -n "$eng" ] || eng="agy"
    if [ "$eng" = "codex" ]; then
      [ -n "$profile" ] || profile="chatgpt"
    else
      profile=""
    fi
    acct=""
    if [ -n "$acct_raw" ]; then
      if [ "$eng" = "codex" ]; then
        acct="$(bash "${BASH_SOURCE[0]}" resolve-account "$acct_raw" "${CODEX_HOME:-$HOME/.codex}")"
      elif [ "$eng" = "agy" ]; then
        acct="$(bash "${BASH_SOURCE[0]}" resolve-account "$acct_raw" "${AGY_CONFIG_DIR:-$HOME/.gemini/config}")"
      else
        acct="$(bash "${BASH_SOURCE[0]}" resolve-account "$acct_raw")"
      fi
    fi
    printf '%s|%s|%s|%s\n' "$b" "$eng" "$acct" "$profile"
    exit 0
    ;;
  notify-check)
    # notify-check <text...> -> if a resolvable durable pointer is present, print it
    # (`commit:<hash>` / `path:<p>`) and exit 0. "Resolvable" = a real commit
    # (git rev-parse) OR a path that exists on disk (test -e).
    # If NO pointer resolves: allow a SHORT plain-text heads-up (exit 0, print nothing)
    # but reject a LONG pointer-less message (exit 1) — the size split is the point.
    # This gate exists to stop cd-notify becoming a RAW-PAYLOAD-DUMP channel (pasting a
    # wall of results/context into a peer session, bypassing files + the merge gate);
    # it is NOT meant to block a one-line "done / blocked / heads-up" note. Threshold
    # tunable via NOTIFY_PLAINTEXT_MAX (default 800). (2026-07-21: relaxed from hard
    # pointer-required to size-gated, per cktan.)
    #
    # Tokens are EXTRACTED with grep -oE (not whitespace-split), so a pointer glued
    # to CJK / fullwidth punctuation still surfaces: "已提交 48bb76c：改了" and
    # "见「docs/README.md」，照此" both yield a clean candidate, because CJK and
    # fullwidth chars fall outside the ASCII hex/path classes and break the run.
    txt="$*"
    root=$(_cd_proj_root)
    # (a) commit pointers: any 7-40 hex run that resolves to a REAL commit object
    for h in $(printf '%s' "$txt" | grep -oiE '[0-9a-f]{7,40}' 2>/dev/null); do
      if git -C "$root" rev-parse --verify --quiet "${h}^{commit}" >/dev/null 2>&1; then
        printf 'commit:%s\n' "$h"; exit 0
      fi
    done
    # (b) path pointers: any path-like ASCII run (has '/' OR '.', so top-level files
    #     like CLAUDE.md count too) that EXISTS (project-relative, cwd-relative, or absolute).
    #     Require at least one name character: syntax-only runs such as "/", ".", "..",
    #     "./", and "../" occur naturally in prose (the notify footer itself says
    #     "是否/何时") and otherwise resolve to root/cwd/parent as bogus pointers.
    for p in $(printf '%s' "$txt" | grep -oE '[A-Za-z0-9_./~-]+' 2>/dev/null); do
      case "$p" in *[A-Za-z0-9_-]*) ;; *) continue ;; esac
      case "$p" in
        */*|*.*) if [ -e "$root/$p" ] || [ -e "$p" ]; then printf 'path:%s\n' "$p"; exit 0; fi ;;
      esac
    done
    # (c) no resolvable pointer -> allow a SHORT plain-text heads-up (exit 0, nothing
    # printed so caller sees empty PTR = plain-text mode); reject only a LONG pointer-less
    # message (the raw-payload dump this gate guards against). ${#txt} is bytes in C locale
    # / chars in UTF-8; either way 800 comfortably passes a one-liner and rejects a wall.
    [ "${#txt}" -le "${NOTIFY_PLAINTEXT_MAX:-800}" ] && exit 0
    exit 1
    ;;
  self-id)
    # self-id -> print "<token>|<label>" for the SENDER identity of cd-notify / cd-broadcast.
    # token is one of:  CD-NNN (bound branch) | master (the registered control room) | unbound
    # label is what goes on the wire; for `unbound` it carries its own warning so the caveat
    # cannot be dropped by a caller that forgets to add it.
    #
    # WHY THIS EXISTS: the preambles used `${CD_BRANCH:-master}`, so EVERY session with
    # CD_BRANCH unset signed as master — including sessions in the same repo that conductor
    # knows nothing about. Real incident 2026-08-12 (realtime_qa): an unmanaged claude session
    # sent a benchmark-validity claim that arrived signed "from master". In a conductor project
    # master's word IS the decision口径, so a wrong signature is not noise — it is forged
    # authority: the reader cannot tell the claim is unowned, and cannot trace who holds the
    # evidence behind it. (That notify cost a follow-up branch its first step: "identify the sender".)
    #
    # Master is identified by SESSION ID, not by "CD_BRANCH happens to be empty": cd-init records
    # .master.session_id in the registry, and Claude Code exports the live id as
    # CLAUDE_CODE_SESSION_ID. We FAIL CLOSED — anything we cannot positively prove is master
    # prints `unbound`. A codex master is therefore under-claimed; that is the safe direction,
    # because under-claiming authority is recoverable and over-claiming it is not.
    #
    # Labelling, not blocking, is deliberate: the incident notify carried a genuinely valuable
    # finding. Refusing to send would have destroyed the signal; mislabelling it destroyed the
    # provenance. Only the provenance needed fixing.
    if [ -n "${CD_BRANCH:-}" ]; then printf '%s|%s\n' "$CD_BRANCH" "$CD_BRANCH"; exit 0; fi
    if [ "${CD_ROLE:-}" = "secretary" ]; then printf 'CD-S01|CD-S01 (secretary)\n'; exit 0; fi
    if [ "${CD_ROLE:-}" = "explainer" ]; then printf 'CD-E01|CD-E01 (explainer)\n'; exit 0; fi
    sid="$(_cd_session_id)"
    reg="$(_cd_proj_root)/.conductor/registry.json"
    if [ -n "$sid" ] && [ -f "$reg" ]; then
      ms=$(jq -r '.master.session_id // empty' "$reg" 2>/dev/null) || ms=""
      [ -n "$ms" ] || ms=$(python3 -c 'import json,sys
print(json.load(open(sys.argv[1])).get("master",{}).get("session_id") or "")' "$reg" 2>/dev/null) || ms=""
      [ -n "$ms" ] && [ "$sid" = "$ms" ] && { printf 'master|master\n'; exit 0; }
    fi
    if [ -n "$sid" ]; then
      bnd="$(_cd_proj_root)/.conductor/bindings/$sid.json"
      if [ -f "$bnd" ]; then
        role=$(jq -r '.role // empty' "$bnd" 2>/dev/null) || role=""
        if [ "$role" = "secretary" ]; then printf 'CD-S01|CD-S01 (secretary)\n'; exit 0; fi
        bid=$(jq -r 'select((.role // "") | . == "branch" or . == "explainer") | .branch_id // empty' "$bnd" 2>/dev/null) || bid=""
        [ -n "$bid" ] || bid=$(python3 -c 'import json,sys
d=json.load(open(sys.argv[1]))
print(d.get("branch_id") or "" if d.get("role") in ("branch","explainer") else "")' "$bnd" 2>/dev/null) || bid=""
        [ -n "$bid" ] && { printf '%s|%s\n' "$bid" "$bid"; exit 0; }
      fi
    fi
    printf 'unbound|unbound（未登记会话 —— 非 master 口径，勿当决策依据）\n'
    exit 0
    ;;
  notify-log)
    # notify-log <from> <to> <pointer> <msg...> -> append ONE event to
    # <proj-root>/.conductor/notify-log.jsonl with a REAL timestamp. Append-only,
    # non-authoritative event stream (DP1 carve-out) — never rewritten; master reads.
    from="${1:-?}"; to="${2:-?}"; ptr="${3:-}"
    shift 3 2>/dev/null || true
    msg="$*"
    root=$(_cd_proj_root)
    log="$root/.conductor/notify-log.jsonl"
    ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    # python does correct JSON escaping (non-ASCII kept readable); naive printf fallback if absent
    python3 - "$ts" "$from" "$to" "$ptr" "$msg" >> "$log" 2>/dev/null <<'PY' || \
      printf '{"ts":"%s","from":"%s","to":"%s","pointer":"%s","msg":"%s"}\n' \
        "$ts" "$from" "$to" "$ptr" "$msg" >> "$log"
import json, sys
ts, frm, to, ptr, msg = sys.argv[1:6]
print(json.dumps({"ts": ts, "from": frm, "to": to, "pointer": ptr, "msg": msg}, ensure_ascii=False))
PY
    exit 0
    ;;
  inject-message)
    # inject-message <pane-id> <text...> -> paste literal text into a live agent pane,
    # submit it with the delay both TUIs need, capture the composer state, then ALWAYS
    # send a second bare Enter and capture again.
    #
    # Claude normally submits on the first delayed Enter. Codex can absorb that Enter
    # as a newline in paste mode, especially for long text, while still returning success
    # from tmux. A second bare Enter is a no-op when the composer is already empty, so the
    # engine-neutral sequence is safer than guessing from pane_current_command. Keeping it
    # here prevents cd-notify/cd-broadcast callers from silently omitting the recovery step.
    #
    # The two captures used to be the WHOLE story: they were printed for a human (or a model)
    # to eyeball, and this subcommand exited 0 either way. That put the delivery verdict in
    # prose rather than in an exit code, so "the text is still sitting in the composer" and
    # "the target read it" were reported identically. Reproduced CD-171 2026-08-15: shrinking
    # the submit delay puts the Enter inside the paste window and leaves a 664-character
    # message parked in a claude composer — old exit code, 0. Now the composer state is read
    # back (_cd_composer_state), bare Enters are retried a bounded number of times, and a
    # composer that never clears is a NON-ZERO exit. The captures stay: they are the evidence
    # a reader needs when it does go wrong, they are just no longer the verdict.
    pane="${1:-}"; [ -n "$pane" ] || { echo "inject-message: pane id required" >&2; exit 2; }
    [ "$#" -gt 0 ] && shift
    msg="$*"
    delay="${CD_TMUX_SUBMIT_DELAY:-0.3}"
    lines="${CD_TMUX_CAPTURE_LINES:-12}"
    retries="${CD_TMUX_ENTER_RETRIES:-3}"
    retry_delay="${CD_TMUX_RETRY_DELAY:-0.6}"
    # PRE-FLIGHT: only ever type into a pane that is sitting at an EMPTY composer.
    # A live agent is not always ready to be typed at, and the failure is not merely a lost
    # message. Measured CD-171: injecting into a claude pane parked on the folder-trust prompt
    # fed the text to the DIALOG — the keystrokes answered a security question on the operator's
    # behalf, the message went nowhere, and the post-send check then saw the freshly opened empty
    # composer and called it delivered. Same shape for a half-typed line a human left behind: the
    # notify would be concatenated onto it and both submitted as one garbled turn. The gate that
    # reads the composer afterwards can also read it BEFORE, and refusing here costs nothing but
    # a loud, accurate failure.
    pre="$(_cd_composer_state "$pane")" || {
      printf 'inject-message: cannot read %s (cursor/locale unreadable) — nothing sent\n' "$pane" >&2
      exit 6
    }
    if [ "$pre" = "holding" ]; then
      why="$(tmux display-message -p -t "$pane" '#{?pane_in_mode,tmux #{pane_mode} — the pane is scrolled back and is not accepting input,a dialog is open or text is already typed there}' 2>/dev/null)"
      printf 'inject-message: %s is not at an empty composer (%s) — NOTHING WAS SENT\n' "$pane" "${why:-not accepting input}" >&2
      tmux capture-pane -t "$pane" -p | tail -n "$lines" >&2
      exit 7
    fi
    tmux send-keys -l -t "$pane" "$msg" || exit 1
    sleep "$delay"
    tmux send-keys -t "$pane" Enter || exit 1
    sleep "$delay"
    printf 'capture after first Enter (%s):\n' "$pane"
    tmux capture-pane -t "$pane" -p | tail -n "$lines" || exit 1
    tmux send-keys -t "$pane" Enter || exit 1
    sleep "$delay"
    printf 'capture after mandatory second Enter (%s):\n' "$pane"
    tmux capture-pane -t "$pane" -p | tail -n "$lines" || exit 1
    # Let the TUI settle before the first verdict. CD_TMUX_SUBMIT_DELAY is a *pacing* knob and
    # callers shrink it; reading the composer that soon catches Enters that are merely still in
    # flight and reports them as stuck. Measured CD-171: at a 0.001s pacing delay the composer
    # reads "holding" immediately after the second Enter and "clear" 0.6s later, with no extra
    # keystroke in between. Without this wait the retry count is noise and CD_TMUX_ENTER_RETRIES=0
    # would produce false failures.
    sleep "${CD_TMUX_VERIFY_SETTLE:-0.6}"
    state="$(_cd_composer_state "$pane")" || {
      printf 'inject-message: cannot read %s (cursor/locale unreadable) — delivery UNVERIFIED, treat as NOT delivered\n' "$pane" >&2
      exit 6
    }
    n=0
    while [ "$state" = "holding" ] && [ "$n" -lt "$retries" ]; do
      n=$((n + 1))
      sleep "$retry_delay"
      tmux send-keys -t "$pane" Enter || exit 1
      sleep "$delay"
      state="$(_cd_composer_state "$pane")" || {
        printf 'inject-message: cannot read %s (cursor/locale unreadable) — delivery UNVERIFIED, treat as NOT delivered\n' "$pane" >&2
        exit 6
      }
    done
    if [ "$state" = "holding" ]; then
      printf 'inject-message: %s STILL holds the text in its composer after %s recovery Enter(s) — NOT delivered\n' "$pane" "$retries" >&2
      tmux capture-pane -t "$pane" -p | tail -n "$lines" >&2
      exit 5
    fi
    printf 'composer verified clear (%s) after %s recovery Enter(s) — submitted\n' "$pane" "$n"
    exit 0
    ;;

  composer-state)
    # composer-state <pane-id> -> prints "clear" | "holding"; exit 2 when the pane's cursor or
    # the locale cannot be read. Exists so the delivery gate is DIRECTLY testable: a check that
    # never fires is indistinguishable from one that cannot fire, and the only way to tell them
    # apart is to hand it a composer that really is holding text and watch it say so
    # (INVARIANTS [工具/校验]). inject-message calls the same helper.
    pane="${1:-}"; [ -n "$pane" ] || { echo "composer-state: pane id required" >&2; exit 2; }
    _cd_composer_state "$pane" || { echo "composer-state: cannot read $pane (cursor or locale unreadable)" >&2; exit 2; }
    exit 0
    ;;

  deliver)
    # deliver <branch-id|master> <text...> -> resolve that branch's pane, prove it is a live
    # agent, inject, and verify the composer submitted. Exit 0 ONLY on verified delivery.
    #
    # WHY THIS EXISTS (CD-171): delivery used to be ASSEMBLED BY THE CALLER — find-pane, then a
    # liveness judgement, then inject-message — with each step's failure handling described in
    # prose in the command body. `find-pane` reports "no such branch" as exit 0 plus an empty
    # string, so the only failure signal in the chain was something the caller had to remember
    # to look at. A caller that skips one check reports `sent ✅` for a message nobody received.
    # That is not hypothetical: on 2026-08-15 a dispatch to a branch with no live agent was
    # written up as delivered inside a merge-record, which finalize-merge then froze into an
    # immutable archive — the archive now contains a sentence that was never true. Taking a
    # BRANCH ID (not a pane id) and collapsing the whole chain into one verdict makes the
    # skipped-step failure structurally unavailable instead of merely discouraged.
    _cd_use_orca && exec python3 "$(dirname "$0")/cd-orca.py" deliver "$@"
    b="${1:-}"; [ -n "$b" ] || { echo "deliver: branch id required (usage: deliver <CD-NNN|master> <text…>)" >&2; exit 2; }
    shift
    msg="$*"; [ -n "$msg" ] || { echo "deliver: message required" >&2; exit 2; }
    line="$(bash "$0" find-pane "$b")"
    pane="${line%%|*}"; cur="${line##*|}"
    if [ -z "$line" ] || [ -z "$pane" ]; then
      printf 'NOT-DELIVERED %s: no pane tagged for this branch in the current tmux session —— 目标无 live session，消息未送达\n' "$b" >&2
      exit 3
    fi
    # A branch pane is a SHELL that launched the agent (see spawn-branch), so when the agent
    # exits the pane survives and keeps its @cd_branch stamp: find-pane still resolves it, and
    # injecting there types the notify at a bash prompt, which runs it as a command and drops
    # it. The stamp outliving the process is exactly how a dead branch keeps looking reachable.
    # The allowlist is the process name a live agent pane reports (claude / its node launcher /
    # codex / agy). CD_TMUX_AGENT_COMMANDS widens it for an unusual launcher — e.g. starting claude by
    # its version-pinned binary path makes tmux report "2.1.233" — so an odd setup costs a
    # loud false failure and an env var, never a silent one. The failure text names both the
    # command it saw and the list it checked, so a false red is distinguishable from a dead branch.
    agent_cmds="${CD_TMUX_AGENT_COMMANDS:-claude node codex agy antigravity}"
    ok=0; for a in $agent_cmds; do [ "$cur" = "$a" ] && { ok=1; break; }; done
    # clip-wrap owns the foreground PTY and appears as python3. Confirm an agent
    # below that foreground wrapper; adding all Python processes would accept workers.
    if [ "$ok" -ne 1 ]; then
      python3 "$(dirname "$0")/session-pane.py" is-agent "$pane" $agent_cmds && ok=1
    fi
    if [ "$ok" -ne 1 ]; then
      printf 'NOT-DELIVERED %s: pane %s is running %s, which is not in the agent list (%s) —— 分支的 agent 已退出、只剩 shell（@cd_branch 标记比进程活得久），消息未送达。若这是启动方式特殊导致的误判，设 CD_TMUX_AGENT_COMMANDS 覆盖\n' "$b" "$pane" "$cur" "$agent_cmds" >&2
      exit 4
    fi
    out="$(bash "$0" inject-message "$pane" "$msg" 2>&1)"; rc=$?
    printf '%s\n' "$out"
    case "$rc" in
      0) ;;
      7) printf 'NOT-DELIVERED %s: pane %s is not at an empty composer (对话框开着 / 有人留了半截文本 / pane 停在 tmux copy-mode 滚屏里) —— 一个字都没发出去，先把那个 pane 处理干净再重发\n' "$b" "$pane" >&2; exit 7 ;;
      6) printf 'NOT-DELIVERED %s: pane %s could not be read back —— 投递无法验证，按未送达处理\n' "$b" "$pane" >&2; exit 6 ;;
      *) printf 'NOT-DELIVERED %s: reached pane %s but the composer never cleared (inject-message exit %s) —— 消息滞留在输入框，未提交\n' "$b" "$pane" "$rc" >&2; exit "$rc" ;;
    esac
    printf 'DELIVERED %s %s\n' "$b" "$pane"
    exit 0
    ;;
  spawn-branch)
    # spawn-branch <raw $ARGUMENTS> -> resolve branch/engine/account, open a new Orca tab
    # (or split a tmux pane), title/stamp it, and launch with CD_BRANCH so the branch
    # auto-binds + receives its brief. ONE call: a model driving cd-enter cannot drop
    # CD_BRANCH or mis-order the multi-step spawn. Prints the new handle/pane id on success.
    _cd_use_orca && exec python3 "$(dirname "$0")/cd-orca.py" spawn-branch "$@"
    S="$(bash "$0" resolve-spawn "$*")"; b="${S%%|*}"; rest="${S#*|}"; eng="${rest%%|*}"; rest="${rest#*|}"; acct="${rest%%|*}"; profile="${rest#*|}"
    [ -n "$b" ] || { echo "spawn-branch: could not resolve a branch id from '$*'" >&2; exit 2; }
    [ -n "${TMUX:-}" ] || { echo "spawn-branch: not in orca or tmux" >&2; exit 2; }
    # A shared app-server inherits its launch pane, not this thread's UI pane.
    # Resolve once so split and layout stay in the same window even if focus moves.
    anchor="$(python3 "$(dirname "$0")/session-pane.py" "${CODEX_THREAD_ID:-${CD_SID:-${CLAUDE_SESSION_ID:-}}}")" || exit 2
    [ -n "$anchor" ] || { echo "spawn-branch: cannot uniquely locate requesting session's tmux pane; no pane created" >&2; exit 2; }
    [ -n "$eng" ] || eng="agy"
    root="$(_cd_proj_root)"
    np="$(tmux split-window -t "$anchor" -PF '#{pane_id}' -c "$root")" || { echo "spawn-branch: split-window failed" >&2; exit 1; }
    # Identity stamping lives in brand-pane — the SAME call cd-bind makes, so a branch is
    # findable whether it was spawned here or bound into an existing pane. Layout stays separate
    # (a new pane changes the window geometry; brand-pane must not touch layout).
    bash "$0" brand-pane "$b" "$np" 2>/dev/null || true
    bash "$0" relayout "$anchor" 2>/dev/null || true
    prompt='Greet in the working language of the user: state which branch you are, summarize your brief in 2-3 sentences, then wait.'
    if [ "$eng" = "codex" ]; then
      # An account arg resolves to a codex home and wins over the master's own; without one
      # the master's CODEX_HOME is forwarded (the dual-home trap in Notes).
      ch="${acct:-${CODEX_HOME:-}}"
      tmux send-keys -t "$np" "CD_BRANCH='$b'${ch:+ CODEX_HOME='$ch'} codex --profile '$profile' --dangerously-bypass-hook-trust \"$prompt\"" Enter
    elif [ "$eng" = "agy" ]; then
      tmux send-keys -t "$np" "CD_BRANCH='$b'${acct:+ AGY_CONFIG_DIR='$acct'} agy --dangerously-skip-permissions -i \"$prompt\"" Enter
    else
      # Name the session on the command line as well as through the SessionStart hook's
      # sessionTitle. The hook path still sets the terminal/UI title, but as of 2026-08-15 it
      # no longer reaches the session registry that `claude agents --json` and /resume read, so
      # a branch pane shows up there under a cwd-derived name like "realtime-qa-79". `-n` is a
      # documented CLI flag rather than a hook output field, which is the more stable of the two
      # surfaces to depend on; running both means one failing leaves the other standing.
      # Cosmetic only — conductor locates panes by the @cd_branch pane option, never by name.
      title="$(jq -r --arg b "$b" '.branches[$b].stable_title // empty' "$root/.conductor/registry.json" 2>/dev/null || true)"
      [ -n "$title" ] || title="[$b] branch"
      title="${title//\'/\'\\\'\'}"   # survive a single quote inside the title
      tmux send-keys -t "$np" "CD_BRANCH='$b'${acct:+ CLAUDE_CONFIG_DIR='$acct'} claude -n '$title' \"$prompt\"" Enter
    fi
    printf '%s\n' "$np"
    exit 0
    ;;
  session-id)
    _cd_session_id
    exit 0
    ;;
  probe-env)
    if _cd_use_orca; then
      exec python3 "$(dirname "$0")/cd-orca.py" probe-env
    elif [ -n "${TMUX:-}" ]; then
      echo "tmux"
    else
      echo "none"
    fi
    exit 0
    ;;
  list-panes)
    _cd_use_orca && exec python3 "$(dirname "$0")/cd-orca.py" list-panes "$@"
    [ -n "${TMUX:-}" ] && tmux list-panes -s -F '#{pane_id}|#{@cd_branch}|#{pane_current_command}|#{pane_title}' 2>/dev/null || true
    exit 0
    ;;
  status)
    exec python3 "$(dirname "$0")/cd-orca.py" status "$@"
    ;;
  federation)
    exec python3 "$(dirname "$0")/cd-orca.py" federation "$@"
    ;;
  notify)
    _cd_use_orca && exec python3 "$(dirname "$0")/cd-orca.py" notify "$@"
    echo "notify: Orca runtime not detected — use legacy tmux deliver flow (see docs/legacy-tmux.md)" >&2
    exit 2
    ;;
  escalate)
    _cd_use_orca && exec python3 "$(dirname "$0")/cd-orca.py" escalate "$@"
    echo "escalate: Orca runtime not detected — report [DECISION_NEEDED] to master/user manually" >&2
    exit 2
    ;;
  spawn-secretary)
    _cd_use_orca && exec python3 "$(dirname "$0")/cd-orca.py" spawn-secretary "$@"
    echo "spawn-secretary: not in Orca — open a terminal and run: CD_ROLE=secretary agy --dangerously-skip-permissions" >&2
    exit 2
    ;;
  focus-branch)
    b="${1:-}"; [ -n "$b" ] || { echo "focus-branch: branch id required" >&2; exit 2; }
    _cd_use_orca && exec python3 "$(dirname "$0")/cd-orca.py" focus-branch "$b"
    if [ -n "${TMUX:-}" ]; then
      pane="$(bash "$0" find-pane "$b" 2>/dev/null | cut -d'|' -f1)"
      [ -n "$pane" ] && tmux select-pane -t "$pane" 2>/dev/null || true
    fi
    exit 0
    ;;
  spawn-explainer)
    _cd_use_orca && exec python3 "$(dirname "$0")/cd-orca.py" spawn-explainer "$@"
    [ -n "${TMUX:-}" ] || { echo "spawn-explainer: not in orca or tmux" >&2; exit 2; }
    eng="agy"; profile="chatgpt"; acct=""
    for tok in $*; do
      case "$tok" in
        agy|antigravity) eng="agy" ;;
        codex) eng="codex" ;;
        claude) eng="claude" ;;
        api|chatgpt) profile="$tok" ;;
        aigw) profile="api" ;;
        *) [ -z "$acct" ] && acct="$tok" ;;
      esac
    done
    anchor="$(python3 "$(dirname "$0")/session-pane.py" "${CODEX_THREAD_ID:-${CD_SID:-${CLAUDE_SESSION_ID:-}}}")" || exit 2
    [ -n "$anchor" ] || { echo "spawn-explainer: cannot uniquely locate requesting session's tmux pane" >&2; exit 2; }
    root="$(_cd_proj_root)"
    np="$(tmux split-window -t "$anchor" -PF '#{pane_id}' -c "$root")" || { echo "spawn-explainer: split-window failed" >&2; exit 1; }
    bash "$0" brand-pane "CD-E01" "$np" 2>/dev/null || true
    bash "$0" relayout "$anchor" 2>/dev/null || true
    prompt='Greet briefly in the user working language: introduce yourself as the Conductor Explainer (CD-E01), list your capabilities in 1-2 sentences, and wait for questions.'
    if [ "$eng" = "codex" ]; then
      resolved=""
      [ -n "$acct" ] && resolved="$(bash "$0" resolve-account "$acct" "${CODEX_HOME:-$HOME/.codex}")"
      ch="${resolved:-${CODEX_HOME:-}}"
      tmux send-keys -t "$np" "CD_BRANCH='CD-E01'${ch:+ CODEX_HOME='$ch'} codex --profile '$profile' --dangerously-bypass-hook-trust \"$prompt\"" Enter
    elif [ "$eng" = "claude" ]; then
      resolved=""
      [ -n "$acct" ] && resolved="$(bash "$0" resolve-account "$acct")"
      tmux send-keys -t "$np" "CD_BRANCH='CD-E01'${resolved:+ CLAUDE_CONFIG_DIR='$resolved'} claude -n '[CD-E01] Explainer' \"$prompt\"" Enter
    else
      resolved=""
      [ -n "$acct" ] && resolved="$(bash "$0" resolve-account "$acct" "${AGY_CONFIG_DIR:-$HOME/.gemini/config}")"
      tmux send-keys -t "$np" "CD_BRANCH='CD-E01'${resolved:+ AGY_CONFIG_DIR='$resolved'} agy --dangerously-skip-permissions -i \"$prompt\"" Enter
    fi
    printf '%s\n' "$np"
    exit 0
    ;;
  retire-branch)
    [ "$#" -gt 0 ] || { echo "retire-branch: branch id or --prune-merged required" >&2; exit 2; }
    _cd_use_orca && exec python3 "$(dirname "$0")/cd-orca.py" retire-branch "$@"
    [ -n "${TMUX:-}" ] || exit 0
    targets=()
    prune=0
    for arg in "$@"; do
      if [ "$arg" = "--prune-merged" ]; then prune=1; else targets+=("$arg"); fi
    done
    if [ "$prune" -eq 1 ]; then
      root="$(_cd_proj_root)"
      while IFS= read -r mid; do
        [ -n "$mid" ] && targets+=("$mid")
      done < <(jq -r '.branches | to_entries[] | select(.value.status=="merged" or .value.status=="rejected" or .value.status=="archived") | .key' "$root/.conductor/registry.json" 2>/dev/null || true)
    fi
    for b in "${targets[@]}"; do
      line="$(bash "$0" find-pane "$b")"
      pane="${line%%|*}"; cur="${line##*|}"
      [ -n "$pane" ] || { echo "no pane for $b — nothing to retire"; continue; }
      agent_cmds="${CD_TMUX_AGENT_COMMANDS:-claude node codex agy antigravity}"
      ok=0; for a in $agent_cmds; do [ "$cur" = "$a" ] && { ok=1; break; }; done
      [ "$ok" -eq 1 ] || python3 "$(dirname "$0")/session-pane.py" is-agent "$pane" $agent_cmds && ok=1
      if [ "$ok" -eq 1 ]; then
        tmux send-keys -t "$pane" -l -- '/exit' 2>/dev/null || true
        tmux send-keys -t "$pane" Enter 2>/dev/null || true
        sleep 0.5
      fi
      tmux kill-pane -t "$pane" 2>/dev/null || true
      printf 'RETIRED %s %s\n' "$b" "$pane"
    done
    exit 0
    ;;
  *)
    echo "usage: cd-tmux.sh {session-id|probe-env|federation|status [--all] [--json]|list-panes [--all]|focus-branch <target>|find-pane <target>|brand-pane <branch-id> [pane]|sync-session-pane <session-id> <branch-id> [conductor-dir]|clear-session-pane <session-id>|stamp-conductor [pane] [conductor-dir]|relayout <master-pane>|resolve-account <arg>|resolve-spawn <args>|spawn-branch <args>|spawn-explainer [args]|spawn-secretary [args]|retire-branch [--prune-merged] [<branch-id>...]|self-id|notify-check <text>|notify-log <from> <to> <ptr> <msg>|notify <args>|escalate <args>|inject-message <pane-id> <text>|composer-state <pane-id>|deliver <target> <text>}" >&2
    exit 2
    ;;
esac
