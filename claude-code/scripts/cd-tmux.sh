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

sub="${1:-}"; [ "$#" -gt 0 ] && shift

case "$sub" in
  find-pane)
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
    # title is read last so a '|' inside it cannot shift the earlier fields.
    while IFS='|' read -r pid cur mark title; do
      [ "$mark" = "$b" ] && { printf '%s|%s\n' "$pid" "$cur"; exit 0; }
      case "$title" in
        "$b"|*"[$b]"*) printf '%s|%s\n' "$pid" "$cur"; exit 0 ;;
      esac
    done < <(tmux list-panes -s -F '#{pane_id}|#{pane_current_command}|#{@cd_branch}|#{pane_title}' 2>/dev/null)
    exit 0
    ;;
  brand-pane)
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
    pane="${2:-${TMUX_PANE:-}}"
    { [ -n "${TMUX:-}" ] && [ -n "$pane" ]; } || exit 0   # off-tmux: silent no-op, as elsewhere here
    root="$(_cd_proj_root)"
    st="$(jq -r --arg x "$b" '.branches[$x].stable_title // $x' \
          "$root/.conductor/registry.json" 2>/dev/null || echo "$b")"
    [ -n "$st" ] || st="$b"
    tmux set -p -t "$pane" @cd_branch "$b" 2>/dev/null || true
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
  relayout)
    # relayout <master-pane> -> adaptive layout. >4 panes in the window => two-row
    # (master + CD-E01 explainer top, branch panes evened across bottom); <=4 =>
    # even-horizontal columns. No-op off-tmux / on resolution failure.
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
    exp=""
    while IFS='|' read -r pid mark title; do
      [ "$mark" = "CD-E01" ] && { exp="$pid"; break; }
      case "$title" in *CD-E01*) exp="$pid"; break ;; esac
    done < <(tmux list-panes -t "$win" -F '#{pane_id}|#{@cd_branch}|#{pane_title}' 2>/dev/null)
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
    # resolve-account <arg> -> print the resolved CLAUDE_CONFIG_DIR for a friendly
    # account arg, so `/cd-enter CD-001 A` works without typing a full path.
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
    cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; parent="$(dirname "$cfg")"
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
    # Engine is matched by exact token, so an account literally named "codex" is the only
    # ambiguity — name accounts anything else. Account resolution reuses resolve-account, and
    # is only meaningful for the claude engine (CLAUDE_CONFIG_DIR is Claude-specific); a codex
    # pane simply ignores whatever lands in that field.
    raw="$*"
    b=""; eng=""; acct_raw=""; profile=""
    for tok in $raw; do
      if [ -z "$b" ]; then b="$tok"; continue; fi
      case "$tok" in
        claude|codex) eng="$tok" ;;
        api|chatgpt) profile="$tok" ;;
        aigw) profile="api" ;;
        *) [ -z "$acct_raw" ] && acct_raw="$tok" ;;
      esac
    done
    [ -n "$eng" ] || eng="claude"
    if [ "$eng" = "codex" ]; then
      [ -n "$profile" ] || profile="chatgpt"
    else
      profile=""
    fi
    acct=""
    [ -n "$acct_raw" ] && acct="$(bash "${BASH_SOURCE[0]}" resolve-account "$acct_raw")"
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
    sid="${CLAUDE_CODE_SESSION_ID:-}"
    reg="$(_cd_proj_root)/.conductor/registry.json"
    if [ -n "$sid" ] && [ -f "$reg" ]; then
      ms=$(jq -r '.master.session_id // empty' "$reg" 2>/dev/null) || ms=""
      [ -n "$ms" ] || ms=$(python3 -c 'import json,sys
print(json.load(open(sys.argv[1])).get("master",{}).get("session_id") or "")' "$reg" 2>/dev/null) || ms=""
      [ -n "$ms" ] && [ "$sid" = "$ms" ] && { printf 'master|master\n'; exit 0; }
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
    pane="${1:-}"; [ -n "$pane" ] || { echo "inject-message: pane id required" >&2; exit 2; }
    [ "$#" -gt 0 ] && shift
    msg="$*"
    delay="${CD_TMUX_SUBMIT_DELAY:-0.3}"
    lines="${CD_TMUX_CAPTURE_LINES:-12}"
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
    exit 0
    ;;
  spawn-branch)
    # spawn-branch <raw $ARGUMENTS> -> resolve branch/engine/account, split a new pane off
    # $TMUX_PANE, title/stamp it, relayout, and launch the engine with CD_BRANCH set so
    # the branch auto-binds + receives its brief. ONE call: a model driving cd-enter cannot drop
    # CD_BRANCH or mis-order the multi-step spawn (a codex master did exactly that when the steps
    # were inline in the command body — the pane came up as an unbound master). Prints the new
    # pane id on success. Off-tmux / unresolved id -> exit 2 (caller gives manual steps).
    S="$(bash "$0" resolve-spawn "$*")"; b="${S%%|*}"; rest="${S#*|}"; eng="${rest%%|*}"; rest="${rest#*|}"; acct="${rest%%|*}"; profile="${rest#*|}"
    [ -n "$b" ] || { echo "spawn-branch: could not resolve a branch id from '$*'" >&2; exit 2; }
    { [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ]; } || { echo "spawn-branch: not in a tmux pane (TMUX_PANE unset)" >&2; exit 2; }
    [ -n "$eng" ] || eng="claude"
    root="$(_cd_proj_root)"
    np="$(tmux split-window -t "$TMUX_PANE" -PF '#{pane_id}' -c "$root")" || { echo "spawn-branch: split-window failed" >&2; exit 1; }
    # Identity stamping lives in brand-pane — the SAME call cd-bind makes, so a branch is
    # findable whether it was spawned here or bound into an existing pane. Layout stays separate
    # (a new pane changes the window geometry; brand-pane must not touch layout).
    bash "$0" brand-pane "$b" "$np" 2>/dev/null || true
    bash "$0" relayout "$TMUX_PANE" 2>/dev/null || true
    prompt='Greet in the working language of the user: state which branch you are, summarize your brief in 2-3 sentences, then wait.'
    if [ "$eng" = "codex" ]; then
      tmux send-keys -t "$np" "CD_BRANCH='$b'${CODEX_HOME:+ CODEX_HOME='$CODEX_HOME'} codex --profile '$profile' --dangerously-bypass-hook-trust \"$prompt\"" Enter
    else
      tmux send-keys -t "$np" "CD_BRANCH='$b'${acct:+ CLAUDE_CONFIG_DIR='$acct'} claude \"$prompt\"" Enter
    fi
    printf '%s\n' "$np"
    exit 0
    ;;
  *)
    echo "usage: cd-tmux.sh {find-pane <branch-id>|brand-pane <branch-id> [pane]|relayout <master-pane>|resolve-account <arg>|resolve-spawn <args>|spawn-branch <args>|self-id|notify-check <text>|notify-log <from> <to> <ptr> <msg>|inject-message <pane-id> <text>}" >&2
    exit 2
    ;;
esac
