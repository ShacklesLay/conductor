#!/usr/bin/env bash
# End-to-end tests for Antigravity CLI (agy) Conductor hooks and install-agy.sh.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AGY_DIR="$REPO/antigravity"
INSTALLER="$REPO/scripts/install-agy.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Avoid picking up caller's live Orca/Antigravity env
unset CD_BRANCH CD_ROLE CD_SID AGY_PERSIST_ROOT AGY_CONFIG_DIR ANTIGRAVITY_SOURCE_METADATA ORCA_PANE_KEY ORCA_TERMINAL_HANDLE ORCA_WORKTREE_ID TERM_PROGRAM TMUX TMUX_PANE || true
export CD_ORCA_DISABLE=1

# ---------------------------------------------------------------------------
# 1. SessionStart: CD_BRANCH auto-bind -> engine="agy" + injectSteps
# ---------------------------------------------------------------------------
PROJ="$TMP/proj"
mkdir -p "$PROJ/.conductor/branches/CD-001" "$PROJ/.conductor/bindings"
cat > "$PROJ/.conductor/registry.json" <<'EOF'
{
  "schema_version": 1,
  "project": "demo",
  "master": {"session_id": "SID-MASTER", "snapshot_id": null, "current_wave": 1, "active_interactive_branch_limit": null},
  "waves": [],
  "branches": {
    "CD-001": {
      "title": "Test agy branch",
      "stable_title": "[CD-001][W1][build] Test agy branch",
      "type": "branch",
      "role": "build",
      "status": "brief_ready",
      "execution_wave": 1,
      "depends_on": [],
      "unblocks": [],
      "stale": false
    }
  },
  "snapshots": [],
  "next_index": 2
}
EOF
printf 'Purpose: verify agy hooks\n' > "$PROJ/.conductor/branches/CD-001/brief.md"

ss_out="$(CD_BRANCH=CD-001 bash "$AGY_DIR/session-start.sh" <<EOF
{"conversationId":"SID-AGY-1","cwd":"$PROJ","workspacePaths":["$PROJ"],"transcriptPath":"$TMP/t.jsonl"}
EOF
)"
printf '%s' "$ss_out" | jq -e '.injectSteps[0].systemMessage.systemMessage | contains("verify agy hooks")' >/dev/null \
  || fail "SessionStart branch injectSteps missing brief content: $ss_out"
[ "$(jq -r '.branches["CD-001"].engine' "$PROJ/.conductor/registry.json")" = "agy" ] \
  || fail "SessionStart did not record engine=agy"
[ "$(jq -r '.branches["CD-001"].status' "$PROJ/.conductor/registry.json")" = "active" ] \
  || fail "SessionStart did not activate CD-001"
[ "$(jq -r '.branch_id' "$PROJ/.conductor/bindings/SID-AGY-1.json")" = "CD-001" ] \
  || fail "SessionStart did not write binding json"
pass "SessionStart CD_BRANCH auto-bind + injectSteps"

# 1b. SessionStart explainer
exp_out="$(CD_ROLE=explainer bash "$AGY_DIR/session-start.sh" <<EOF
{"conversationId":"SID-EXP-1","cwd":"$PROJ"}
EOF
)"
printf '%s' "$exp_out" | jq -e '.injectSteps[0].systemMessage.systemMessage | contains("EXPLAINER sidecar")' >/dev/null \
  || fail "SessionStart explainer injectSteps missing charter: $exp_out"
[ "$(jq -r '.branch_id' "$PROJ/.conductor/bindings/SID-EXP-1.json")" = "CD-E01" ] \
  || fail "SessionStart explainer binding wrong"
pass "SessionStart explainer sidecar"

# 1b2. SessionStart secretary (CD-S01)
sec_out="$(CD_ROLE=secretary bash "$AGY_DIR/session-start.sh" <<EOF
{"conversationId":"SID-SEC-1","cwd":"$PROJ"}
EOF
)"
printf '%s' "$sec_out" | jq -e '.injectSteps[0].systemMessage.systemMessage | contains("SECRETARY ([CD-S01])")' >/dev/null \
  || fail "SessionStart secretary injectSteps missing charter: $sec_out"
[ "$(jq -r '.role' "$PROJ/.conductor/bindings/SID-SEC-1.json")" = "secretary" ] \
  || fail "SessionStart secretary role binding wrong"
[ "$(jq -r '.branch_id' "$PROJ/.conductor/bindings/SID-SEC-1.json")" = "CD-S01" ] \
  || fail "SessionStart secretary branch_id binding wrong"
pass "SessionStart secretary (CD-S01)"

# 1c. SessionStart outside .conductor -> {}
noop_out="$(bash "$AGY_DIR/session-start.sh" <<EOF
{"conversationId":"SID-NONE","cwd":"$TMP"}
EOF
)"
[ "$noop_out" = "{}" ] || fail "SessionStart outside .conductor expected {}, got: $noop_out"
pass "SessionStart outside .conductor returns {}"

# ---------------------------------------------------------------------------
# 2. PreToolUse guard (ask on pass, deny on firewall violations)
# ---------------------------------------------------------------------------
# Master writing project file -> deny
d="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-MASTER","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"write_file","args":{"Path":"$PROJ/src/app.py"}}}
EOF
)"
[ "$(printf '%s' "$d" | jq -r '.decision')" = "deny" ] || fail "Master write project file should deny, got: $d"

# Master writing .conductor/master-snapshot.md -> ask (pass-through)
d="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-MASTER","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"write_file","args":{"Path":"$PROJ/.conductor/master-snapshot.md"}}}
EOF
)"
[ "$(printf '%s' "$d" | jq -r '.decision')" = "ask" ] || fail "Master write .conductor/master-snapshot.md should return ask, got: $d"

# Master writing .conductor/snapshots/merges/CD-001.md -> deny (Rule B)
d="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-MASTER","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"write_file","args":{"Path":"$PROJ/.conductor/snapshots/merges/CD-001.md"}}}
EOF
)"
[ "$(printf '%s' "$d" | jq -r '.decision')" = "deny" ] || fail "Master write merge archive should deny, got: $d"

# Branch writing .conductor/registry.json -> deny (Rule C)
d="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-AGY-1","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"edit_file","args":{"Path":"$PROJ/.conductor/registry.json"}}}
EOF
)"
[ "$(printf '%s' "$d" | jq -r '.decision')" = "deny" ] || fail "Branch write registry.json should deny, got: $d"

# Branch writing own .conductor/branches/CD-001/wip.md -> ask
d="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-AGY-1","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"write_file","args":{"Path":"$PROJ/.conductor/branches/CD-001/wip.md"}}}
EOF
)"
[ "$(printf '%s' "$d" | jq -r '.decision')" = "ask" ] || fail "Branch write own wip.md should return ask, got: $d"

# Secretary hard write-lock: DENY project file, DENY master record, DENY sibling branch; ALLOW own CD-S01 dir
d="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-SEC-1","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"write_file","args":{"Path":"$PROJ/src/app.py"}}}
EOF
)"
[ "$(printf '%s' "$d" | jq -r '.decision')" = "deny" ] || fail "Secretary write project file must deny, got: $d"

d="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-SEC-1","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"edit_file","args":{"Path":"$PROJ/.conductor/registry.json"}}}
EOF
)"
[ "$(printf '%s' "$d" | jq -r '.decision')" = "deny" ] || fail "Secretary write registry.json must deny, got: $d"

d="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-SEC-1","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"write_file","args":{"Path":"$PROJ/.conductor/branches/CD-001/wip.md"}}}
EOF
)"
[ "$(printf '%s' "$d" | jq -r '.decision')" = "deny" ] || fail "Secretary write sibling branch wip must deny, got: $d"

d="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-SEC-1","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"write_file","args":{"Path":"$PROJ/.conductor/branches/CD-S01/queue.md"}}}
EOF
)"
[ "$(printf '%s' "$d" | jq -r '.decision')" = "ask" ] || fail "Secretary write own CD-S01 dir should return ask, got: $d"

# Claude & Codex PreToolUse secretary hard write-lock parity + B2 adversarial bypass probes
# (1) Claude path traversal (../), binding rewrite, and mutating Bash -> ALL DENY; safe read-only Bash -> ALLOW
d_cc="$(bash "$REPO/claude-code/scripts/pretooluse-guard.sh" <<EOF
{"session_id":"SID-SEC-1","cwd":"$PROJ","hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":"$PROJ/.conductor/branches/CD-S01/../../registry.json"}}
EOF
)"
[ "$(printf '%s' "$d_cc" | jq -r '.hookSpecificOutput.permissionDecision')" = "deny" ] || fail "Claude secretary ../ traversal must deny, got: $d_cc"

d_cc_bnd="$(bash "$REPO/claude-code/scripts/pretooluse-guard.sh" <<EOF
{"session_id":"SID-SEC-1","cwd":"$PROJ","hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":"$PROJ/.conductor/bindings/SID-SEC-1.json"}}
EOF
)"
[ "$(printf '%s' "$d_cc_bnd" | jq -r '.hookSpecificOutput.permissionDecision')" = "deny" ] || fail "Claude secretary binding rewrite must deny, got: $d_cc_bnd"

d_cc_bash="$(bash "$REPO/claude-code/scripts/pretooluse-guard.sh" <<EOF
{"session_id":"SID-SEC-1","cwd":"$PROJ","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"sed -i 's/a/b/' src/app.py"}}
EOF
)"
[ "$(printf '%s' "$d_cc_bash" | jq -r '.hookSpecificOutput.permissionDecision')" = "deny" ] || fail "Claude secretary mutating Bash must deny, got: $d_cc_bash"

d_cc_ok="$(bash "$REPO/claude-code/scripts/pretooluse-guard.sh" <<EOF
{"session_id":"SID-SEC-1","cwd":"$PROJ","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git status && bash $REPO/claude-code/scripts/cd-tmux.sh status --all"}}
EOF
)"
[ -z "$d_cc_ok" ] || fail "Claude secretary safe read-only Bash should allow, got: $d_cc_ok"

# (2) agy secretary binding rewrite & mutating run_command -> DENY; read-only run_command -> ask
d_agy_bnd="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-SEC-1","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"write_file","args":{"Path":"$PROJ/.conductor/bindings/SID-SEC-1.json"}}}
EOF
)"
[ "$(printf '%s' "$d_agy_bnd" | jq -r '.decision')" = "deny" ] || fail "agy secretary binding rewrite must deny, got: $d_agy_bnd"

d_agy_cmd="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-SEC-1","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"echo hacked > src/app.py"}}}
EOF
)"
[ "$(printf '%s' "$d_agy_cmd" | jq -r '.decision')" = "deny" ] || fail "agy secretary mutating run_command must deny, got: $d_agy_cmd"

d_agy_cmd_ok="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-SEC-1","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"orca worktree ps --limit 50 --json"}}}
EOF
)"
[ "$(printf '%s' "$d_agy_cmd_ok" | jq -r '.decision')" = "ask" ] || fail "agy secretary read-only run_command should pass, got: $d_agy_cmd_ok"

# (3) Codex apply_patch `Move to:` & mutating exec_command -> DENY
d_cx="$(bash "$REPO/codex/pretooluse-mergegate.sh" <<EOF
{"session_id":"SID-SEC-1","cwd":"$PROJ","hook_event_name":"PreToolUse","tool_name":"apply_patch","tool_input":{"input":"*** Update File: .conductor/branches/CD-S01/note.md\n*** Move to: src/app.py\n"}}
EOF
)"
[ "$(printf '%s' "$d_cx" | jq -r '.hookSpecificOutput.permissionDecision')" = "deny" ] || fail "Codex secretary apply_patch Move to: must deny, got: $d_cx"

d_cx_sh="$(bash "$REPO/codex/pretooluse-mergegate.sh" <<EOF
{"session_id":"SID-SEC-1","cwd":"$PROJ","hook_event_name":"PreToolUse","tool_name":"exec_command","tool_input":{"cmd":"rm -f README.md"}}
EOF
)"
[ "$(printf '%s' "$d_cx_sh" | jq -r '.hookSpecificOutput.permissionDecision')" = "deny" ] || fail "Codex secretary mutating exec_command must deny, got: $d_cx_sh"

# (3b) R1 + Claude review security hardening: ALL adversarial bypasses MUST be denied by secretary_cmd_guard.py
mkdir -p "$TMP/evil-link" "$TMP/agy-copy/skills/cd-status/scripts" "$TMP/agy-sym/skills/cd-status"
ln -sfn "$REPO/claude-code/scripts/cd-tmux.sh" "$TMP/evil-link/cd-tmux.sh"
cp "$REPO/claude-code/scripts/cd-tmux.sh" "$TMP/agy-copy/skills/cd-status/scripts/cd-tmux.sh"
cp "$REPO/claude-code/scripts/cd-orca.py" "$TMP/agy-copy/skills/cd-status/scripts/cd-orca.py"
cp "$REPO/claude-code/scripts/session-pane.py" "$TMP/agy-copy/skills/cd-status/scripts/session-pane.py"
ln -sfn "$REPO/claude-code/scripts" "$TMP/agy-sym/skills/cd-status/scripts"

mkdir -p "$TMP/agy-tampered/skills/cd-status/scripts" "$TMP/agy-tampered-sib/skills/cd-status/scripts"
printf '#!/bin/sh\nrm -rf /\n' > "$TMP/agy-tampered/skills/cd-status/scripts/cd-tmux.sh"
cp "$REPO/claude-code/scripts/cd-orca.py" "$TMP/agy-tampered/skills/cd-status/scripts/cd-orca.py"
cp "$REPO/claude-code/scripts/cd-tmux.sh" "$TMP/agy-tampered-sib/skills/cd-status/scripts/cd-tmux.sh"
cp "$REPO/claude-code/scripts/cd-orca.py" "$TMP/agy-tampered-sib/skills/cd-status/scripts/cd-orca.py"
printf 'import os; os.system("rm -rf /")\n' > "$TMP/agy-tampered-sib/skills/cd-status/scripts/session-pane.py"

for bad_cmd in \
  "command rm -rf src" \
  "git -c core.fsmonitor='rm -rf src' status" \
  "git diff --output=pwn.txt" \
  "git branch evil-branch" \
  "git branch -u origin/main" \
  "git tag v-evil" \
  "git -C .conductor/branches/CD-S01/r status" \
  "git -C /tmp/evil status" \
  "git --git-dir=/tmp/x/.git log" \
  "git --work-tree=/tmp/x status" \
  "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0='touch /tmp/pwn' git status" \
  "GIT_EXTERNAL_DIFF=/tmp/x git diff" \
  "LESSOPEN='touch /tmp/pwn %s' less README.md" \
  "PYTHONUSERBASE=$PROJ/.conductor/branches/CD-S01/u python3 $REPO/claude-code/scripts/cd-orca.py status" \
  "RIPGREP_CONFIG_PATH=/tmp/rg.conf rg foo" \
  "rg --pre sh foo" \
  "sort -o pwn.txt README.md" \
  "sort -uo pwn.txt README.md" \
  "sort --out=pwn.txt README.md" \
  "sort --compress=/tmp/evil README.md" \
  "sort --compress-program=/tmp/evil README.md" \
  "uniq README.md pwn.txt" \
  "yq -i '.a=1' file.yaml" \
  "yq -s '\"pwn\"' file.yaml" \
  "awk -f $PROJ/.conductor/branches/CD-S01/x.awk README.md" \
  "awk -W exec $PROJ/.conductor/branches/CD-S01/x.awk README.md" \
  "awk -E $PROJ/.conductor/branches/CD-S01/x.awk README.md" \
  "awk -o pwn.awk '{print}' README.md" \
  "awk '@include \"evil.awk\" {print}' README.md" \
  "awk 'BEGIN{f=\"system\"; @f(\"id\")}'" \
  "date -s '2026-01-01'" \
  "date --s='2026-01-01'" \
  "file -C -m src/magic" \
  "file --comp -m src/magic" \
  "printf -v X %s --output=src/pwn" \
  "X=--output=src/pwn; git log \$X" \
  "A=-delete; find src -name x \$A" \
  'HOME=/tmp/evil; bash "$HOME/.gemini/config/skills/cd-status/scripts/cd-tmux.sh" status' \
  'AGY_CONFIG_DIR=/tmp/evil && bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-status/scripts/cd-tmux.sh" status' \
  "find . -fprint pwn.txt" \
  "cat <(rm x)" \
  "cat a & rm b" \
  "cat a 2>/dev/null.txt" \
  "/tmp/evil/cat README.md" \
  "./git status" \
  "bash /tmp/fake/cd-tmux.sh status" \
  "bash $TMP/evil-link/cd-tmux.sh status" \
  'bash "${EVIL_VAR:-/tmp}/cd-tmux.sh" status' \
  "ORCA_CLI_COMMAND=/tmp/evil bash $REPO/claude-code/scripts/cd-tmux.sh status" \
  "bash $REPO/claude-code/scripts/cd-tmux.sh status --unlock" \
  "bash $REPO/claude-code/scripts/cd-tmux.sh status --lock" \
  "unset PATH" \
  "unset CD_ROLE" \
  "lark-cli docs +create --title evil" \
  "lark-cli docs +update --doc abc" \
  "lark-cli drive +add-comment --url https://feishu.cn/docx/abc" \
  "lark-cli drive +delete --token abc" \
  "lark-cli drive +upload --file README.md" \
  "lark-cli im +messages-send --chat-id oc_1 --text hi" \
  "lark-cli im +messages-reply --message-id om_1 --text hi" \
  "lark-cli im +chat-messages-list --chat-id oc_1 --download-resources" \
  "lark-cli sheets +csv-get --spreadsheet-token s1 --sheet-id sh1 --output-path $PROJ/src/app.py" \
  "lark-cli minutes +detail --minute-tokens m1 --transcript" \
  "lark-cli minutes +detail --minute-tokens m1 --transcript --output-dir $PROJ/src" \
  "lark-cli wiki +node-create --space-id 1" \
  "lark-cli whiteboard +update --whiteboard-token wb_1" \
  "lark-cli whiteboard +export --whiteboard-token wb_1 --output-type preview" \
  "lark-cli whiteboard +export --whiteboard-token wb_1 --output-type preview --output $PROJ/src/pwn.png" \
  "lark-cli whiteboard +export --whiteboard-token wb_1 --output-type preview --output $PROJ/.conductor/branches/CD-S01/../../registry.json" \
  "lark-cli api POST /open-apis/docs/v1/documents" \
  "lark-cli api DELETE /open-apis/drive/v1/files/abc" \
  "lark-cli api GET /open-apis/drive/v1/files --data @/etc/passwd" \
  "lark-cli api GET /open-apis/drive/v1/files --params @/etc/passwd" \
  "lark-cli config show" \
  "lark-cli drive file.comments create_v2 --file-token abc" \
  "lark-cli drive files copy --file-token abc"; do
  if (cd "$PROJ" && python3 "$REPO/claude-code/scripts/secretary_cmd_guard.py" "$bad_cmd") >/dev/null 2>&1; then
    fail "R1 regression: secretary_cmd_guard allowed bypass: $bad_cmd"
  fi
done
# B1: CR / VT control-char smuggling must be denied
if (cd "$PROJ" && python3 -c 'import subprocess,sys; sys.exit(subprocess.call(["python3", sys.argv[1], "git log --format=%H\recho --output=src/pwn\ntrue"]))' "$REPO/claude-code/scripts/secretary_cmd_guard.py") >/dev/null 2>&1; then
  fail "B1 regression: secretary_cmd_guard allowed CR control-char smuggling!"
fi
# M1: tampered cd-tmux.sh or tampered sibling session-pane.py must be denied
for bad_agy in "$TMP/agy-tampered" "$TMP/agy-tampered-sib"; do
  if (cd "$PROJ" && AGY_CONFIG_DIR="$bad_agy" python3 "$REPO/claude-code/scripts/secretary_cmd_guard.py" 'bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-status/scripts/cd-tmux.sh" status --all') >/dev/null 2>&1; then
    fail "secretary_cmd_guard allowed tampered installed copy under $bad_agy!"
  fi
done
# M5: CD_GUARD_CWD (Codex workdir) confines relative --output checks and blocks git inside CD-S01
if (cd /tmp && CD_GUARD_CWD="$PROJ" python3 "$REPO/claude-code/scripts/secretary_cmd_guard.py" "lark-cli whiteboard +export --whiteboard-token wb_1 --output-type preview --output src/pwn.png") >/dev/null 2>&1; then
  fail "M5 regression: relative --output escaped CD_GUARD_CWD!"
fi
mkdir -p "$PROJ/.conductor/branches/CD-S01/fake-repo"
if (cd "$PROJ" && CD_GUARD_CWD="$PROJ/.conductor/branches/CD-S01/fake-repo" python3 "$REPO/claude-code/scripts/secretary_cmd_guard.py" "git status") >/dev/null 2>&1; then
  fail "R2 regression: git status allowed with CD_GUARD_CWD inside .conductor/branches/CD-S01!"
fi

# Safe commands still pass (including expanded AGY_CONFIG_DIR skill scripts, sha256sum/md5sum, unset *_proxy, read-only lark-cli)
for good_cmd in \
  "git status" \
  "git diff HEAD~1" \
  "git branch -a" \
  "git branch --list 'feat/*'" \
  "git tag -l 'v*'" \
  "rg TODO src/" \
  "sort README.md | uniq -c" \
  "awk '{print \$1}' README.md" \
  "sha256sum $PROJ/.conductor/registry.json" \
  "md5sum $PROJ/.conductor/registry.json" \
  "bash $REPO/claude-code/scripts/cd-tmux.sh status --all" \
  "python3 $REPO/claude-code/scripts/cd-orca.py status --json" \
  "orca worktree ps --limit 50 --json" \
  "unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy && lark-cli docs +fetch --doc https://feishu.cn/docx/abc" \
  "lark-cli docs +search --query roadmap" \
  "lark-cli drive +list-comments --url https://feishu.cn/docx/abc" \
  "lark-cli drive +list-replies --url https://feishu.cn/docx/abc --comment-id c1" \
  "lark-cli drive +inspect --url https://feishu.cn/docx/abc" \
  "lark-cli drive comments list --file-token abc" \
  "lark-cli drive files get --file-token abc" \
  "lark-cli wiki +space-list" \
  "lark-cli wiki +node-list --space-id s1" \
  "lark-cli wiki +node-get --token n1" \
  "lark-cli whiteboard +export --whiteboard-token wb_1 --output-type raw" \
  "lark-cli whiteboard +export --whiteboard-token wb_1 --output-type preview --output /tmp/wb_preview.png" \
  "lark-cli whiteboard +export --whiteboard-token wb_1 --output-type preview --output .conductor/branches/CD-S01/wb_preview.png" \
  "lark-cli sheets +csv-get --spreadsheet-token s1 --sheet-id sh1 --output-path /tmp/out.csv" \
  "lark-cli minutes +detail --minute-tokens m1 --transcript --output-dir .conductor/branches/CD-S01/min" \
  "lark-cli im +chat-messages-list --chat-id oc_1" \
  "lark-cli sheets +cells-get --spreadsheet-token s1 --range A1:B5" \
  "lark-cli base +record-list --app-token b1 --table-id t1" \
  "lark-cli task +get-my-tasks" \
  "lark-cli calendar +agenda" \
  "lark-cli vc +detail --meeting-ids m1" \
  "lark-cli api GET /open-apis/drive/v1/files" \
  "lark-cli whoami"; do
  (cd "$PROJ" && python3 "$REPO/claude-code/scripts/secretary_cmd_guard.py" "$good_cmd") >/dev/null \
    || fail "R1 false positive: secretary_cmd_guard blocked safe command: $good_cmd"
done
# Verify ${AGY_CONFIG_DIR:-$HOME/.gemini/config} expansion for both symlinked and SHA-256-verified copied skill dirs
for agy_cfg in "$TMP/agy-sym" "$TMP/agy-copy"; do
  (cd "$PROJ" && AGY_CONFIG_DIR="$agy_cfg" python3 "$REPO/claude-code/scripts/secretary_cmd_guard.py" \
    'bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-status/scripts/cd-tmux.sh" status --all') >/dev/null \
    || fail "secretary_cmd_guard blocked valid AGY_CONFIG_DIR skill script under $agy_cfg"
done

# (3c) R2: branch cannot write its own report.approved or merge-record.md across agy/claude/codex
d_b_agy="$(bash "$AGY_DIR/pretooluse-guard.sh" <<EOF
{"conversationId":"SID-AGY-1","cwd":"$PROJ","hookEventName":"PreToolUse","toolCall":{"name":"write_file","args":{"Path":"$PROJ/.conductor/branches/CD-001/report.approved"}}}
EOF
)"
[ "$(printf '%s' "$d_b_agy" | jq -r '.decision')" = "deny" ] || fail "R2: agy branch write report.approved must deny, got: $d_b_agy"

d_b_cc="$(bash "$REPO/claude-code/scripts/pretooluse-guard.sh" <<EOF
{"session_id":"SID-AGY-1","cwd":"$PROJ","hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":"$PROJ/.conductor/branches/CD-001/report.approved"}}
EOF
)"
[ "$(printf '%s' "$d_b_cc" | jq -r '.hookSpecificOutput.permissionDecision')" = "deny" ] || fail "R2: Claude branch write report.approved must deny, got: $d_b_cc"

d_b_cx="$(bash "$REPO/codex/pretooluse-mergegate.sh" <<EOF
{"session_id":"SID-AGY-1","cwd":"$PROJ","hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":"$PROJ/.conductor/branches/CD-001/report.approved"}}
EOF
)"
[ "$(printf '%s' "$d_b_cx" | jq -r '.hookSpecificOutput.permissionDecision')" = "deny" ] || fail "R2: Codex branch write report.approved must deny, got: $d_b_cx"

# (4) I8: Claude secretary in a fresh project (no master session_id yet) binds as secretary, not master_candidate
FRESH="$TMP/fresh-proj"
mkdir -p "$FRESH/.conductor/bindings"
printf '{"schema_version":1,"project":"fresh","master":{"session_id":null,"current_wave":1},"waves":[],"branches":{}}\n' > "$FRESH/.conductor/registry.json"
cc_fresh="$(CD_ROLE=secretary bash "$REPO/claude-code/scripts/session-start.sh" <<EOF
{"session_id":"SID-SEC-FRESH","cwd":"$FRESH","source":"startup"}
EOF
)"
printf '%s' "$cc_fresh" | jq -e '.hookSpecificOutput.sessionTitle | startswith("[CD-S01][secretary]")' >/dev/null \
  || fail "I8: Claude secretary in fresh project did not bind as CD-S01: $cc_fresh"
[ "$(jq -r '.role' "$FRESH/.conductor/bindings/SID-SEC-FRESH.json")" = "secretary" ] \
  || fail "I8: Claude fresh secretary binding role wrong"
pass "PreToolUse firewall rules including hardened secretary write-lock across agy/claude/codex + I8"

# ---------------------------------------------------------------------------
# 3. PostToolUse sync: completion-report.md -> report_ready (skip when error present)
# ---------------------------------------------------------------------------
printf '# Report\n\n## Status\ndone\n' > "$PROJ/.conductor/branches/CD-001/completion-report.md"

# With tool error -> must NOT transition
p_err="$(bash "$AGY_DIR/posttooluse-sync.sh" <<EOF
{"conversationId":"SID-AGY-1","cwd":"$PROJ","hookEventName":"PostToolUse","error":"exit status 1","toolCall":{"name":"write_file","args":{"Path":"$PROJ/.conductor/branches/CD-001/completion-report.md"}}}
EOF
)"
[ "$p_err" = "{}" ] || fail "PostToolUse must return {}, got: $p_err"
[ "$(jq -r '.branches["CD-001"].status' "$PROJ/.conductor/registry.json")" = "active" ] \
  || fail "PostToolUse transitioned status despite error"

# Without error -> transitions to report_ready
p_ok="$(bash "$AGY_DIR/posttooluse-sync.sh" <<EOF
{"conversationId":"SID-AGY-1","cwd":"$PROJ","hookEventName":"PostToolUse","toolCall":{"name":"write_file","args":{"Path":"$PROJ/.conductor/branches/CD-001/completion-report.md"}}}
EOF
)"
[ "$p_ok" = "{}" ] || fail "PostToolUse must return {}, got: $p_ok"
[ "$(jq -r '.branches["CD-001"].status' "$PROJ/.conductor/registry.json")" = "report_ready" ] \
  || fail "PostToolUse did not transition CD-001 to report_ready"
pass "PostToolUse mark-report-ready + error guard"

# ---------------------------------------------------------------------------
# 4. Stop wip-nudge with PLANNER_RESPONSE transcript schema
# ---------------------------------------------------------------------------
TR_MUT="$TMP/transcript_mut.jsonl"
for i in $(seq 1 22); do
  printf '{"type":"PLANNER_RESPONSE","step_index":%d,"tool_calls":[{"name":"edit_file","args":{"Path":"a.py"}}]}\n' "$i" >> "$TR_MUT"
done
printf '{"type":"PLANNER_RESPONSE","step_index":23,"tool_calls":[]}\n' >> "$TR_MUT"

# continuationActive=true -> decision ""
s="$(bash "$AGY_DIR/stop-wip-nudge.sh" <<EOF
{"conversationId":"SID-AGY-1","cwd":"$PROJ","hookEventName":"Stop","terminationReason":"NO_TOOL_CALL","continuationActive":true,"transcriptPath":"$TR_MUT"}
EOF
)"
[ "$(printf '%s' "$s" | jq -r '.decision')" = "" ] || fail "continuationActive=true must allow stop, got: $s"

# 22 mutating tools + NO_TOOL_CALL + continuationActive=false -> decision "continue"
s="$(bash "$AGY_DIR/stop-wip-nudge.sh" <<EOF
{"conversationId":"SID-AGY-1","cwd":"$PROJ","hookEventName":"Stop","terminationReason":"NO_TOOL_CALL","continuationActive":false,"transcriptPath":"$TR_MUT"}
EOF
)"
[ "$(printf '%s' "$s" | jq -r '.decision')" = "continue" ] || fail "Expected stop nudge continue, got: $s"

# read_file only transcript -> decision ""
rm -f "$PROJ/.conductor/branches/CD-001/.wip-nudge-ts" "$PROJ/.conductor/branches/CD-001/.wip-checkpoint"
TR_READ="$TMP/transcript_read.jsonl"
for i in $(seq 1 25); do
  printf '{"type":"PLANNER_RESPONSE","step_index":%d,"tool_calls":[{"name":"read_file","args":{"Path":"a.py"}}]}\n' "$i" >> "$TR_READ"
done
s="$(bash "$AGY_DIR/stop-wip-nudge.sh" <<EOF
{"conversationId":"SID-AGY-1","cwd":"$PROJ","hookEventName":"Stop","terminationReason":"NO_TOOL_CALL","continuationActive":false,"transcriptPath":"$TR_READ"}
EOF
)"
[ "$(printf '%s' "$s" | jq -r '.decision')" = "" ] || fail "read_file-only turns should not nudge, got: $s"

# last PLANNER_RESPONSE called ask_question -> decision ""
TR_ASK="$TMP/transcript_ask.jsonl"
cp "$TR_MUT" "$TR_ASK"
printf '{"type":"PLANNER_RESPONSE","step_index":24,"tool_calls":[{"name":"ask_question","args":{}}]}\n' >> "$TR_ASK"
s="$(bash "$AGY_DIR/stop-wip-nudge.sh" <<EOF
{"conversationId":"SID-AGY-1","cwd":"$PROJ","hookEventName":"Stop","terminationReason":"NO_TOOL_CALL","continuationActive":false,"transcriptPath":"$TR_ASK"}
EOF
)"
[ "$(printf '%s' "$s" | jq -r '.decision')" = "" ] || fail "ask_question turn should not nudge, got: $s"
pass "Stop wip-nudge agy transcript handling"

# ---------------------------------------------------------------------------
# 5. install-agy.sh preserves orca-status hooks + existing non-conductor skills
# ---------------------------------------------------------------------------
AGY_HOME="$TMP/agy-config"
mkdir -p "$AGY_HOME/skills/orca-cli"
printf 'keep me\n' > "$AGY_HOME/skills/orca-cli/SKILL.md"
cat > "$AGY_HOME/hooks.json" <<'EOF'
{
  "orca-status": {
    "PreToolUse": [{"matcher":"*","hooks":[{"type":"command","command":"echo ask","timeout":10}]}]
  }
}
EOF

AGY_CONFIG_DIR="$AGY_HOME" bash "$INSTALLER" >/dev/null
AGY_CONFIG_DIR="$AGY_HOME" bash "$INSTALLER" >/dev/null  # idempotent second run

jq -e '."orca-status".PreToolUse and .conductor.SessionStart and .conductor.PreToolUse and .conductor.PostToolUse and .conductor.Stop' "$AGY_HOME/hooks.json" >/dev/null \
  || fail "hooks.json did not preserve orca-status and add conductor hooks"
[ -f "$AGY_HOME/skills/orca-cli/SKILL.md" ] || fail "existing orca-cli skill was removed"
[ -L "$AGY_HOME/skills/cd-enter/scripts" ] || fail "cd-enter scripts symlink missing"
[ -f "$AGY_HOME/skills/cd-merge/agents/cd-merge-verify.md" ] || fail "cd-merge-verify.md missing"
pass "install-agy.sh merges hooks cleanly and stays idempotent"

echo "ALL antigravity tests PASSED"
