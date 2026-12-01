#!/usr/bin/env bash
# Comprehensive mock Orca CLI test suite for Conductor v2:
#   P0 #1: cd-enter default = --here (current workspace), opt-in --worktree & --workspace <name>
#   P0 #2: Orca-native mailbox delivery (`orca orchestration send --type status --body-file`),
#          unified notify + --all-active + size/pointer gate + notify-log, zero rc=7
#   P0 #3: Persistent `.conductor/federation.yaml` + live Orca `worktree ps` addressing
#          (`<project>/CD-NNN`), `[CD-NNN]` bracketed title guarantee
#   P1 #4: First-class `secretary` (`CD-S01`) spawn & reuse
#   P1 #5: Live `cd-status --all [--json]` driven directly by `orca worktree ps --json`
#   P1 #6: `[DECISION_NEEDED]` escalation to live secretary (federation-wide) -> master fallback
#   P1 #7: Multi-branch `retire-branch` & `--prune-merged` tab + binding cleanup
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CD_TMUX="$REPO/claude-code/scripts/cd-tmux.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

unset CD_BRANCH CD_ROLE CD_SID CD_ORCA_DISABLE CD_RUNTIME_BACKEND \
  CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CODEX_THREAD_ID \
  ANTIGRAVITY_SOURCE_METADATA TMUX TMUX_PANE || true

MOCK_STATE="$TMP/orca-state.json"
MOCK_BIN="$TMP/mock-orca"
WORKTREE_PARENT="$TMP/proj"
WORKTREE_SUB="$TMP/proj/well_timed"
WORKTREE_OTHER="$TMP/unrelated-proj"
mkdir -p \
  "$WORKTREE_PARENT/.conductor/branches/CD-001" \
  "$WORKTREE_PARENT/.conductor/branches/CD-002" \
  "$WORKTREE_PARENT/.conductor/branches/CD-003" \
  "$WORKTREE_PARENT/.conductor/bindings" \
  "$WORKTREE_PARENT/.conductor/runtime" \
  "$WORKTREE_PARENT/docs" \
  "$WORKTREE_SUB/.conductor/branches/CD-019" \
  "$WORKTREE_SUB/.conductor/bindings" \
  "$WORKTREE_OTHER"

printf 'spec note\n' > "$WORKTREE_PARENT/docs/spec.md"

cat > "$WORKTREE_PARENT/.conductor/federation.yaml" <<'EOF'
root_alias: main
projects:
  main: .
  well_timed: well_timed
EOF

cat > "$WORKTREE_PARENT/.conductor/registry.json" <<'EOF'
{
  "schema_version": 1,
  "project": "demo",
  "master": {"session_id": "SID-MASTER", "snapshot_id": null, "current_wave": 1, "active_interactive_branch_limit": null},
  "waves": [],
  "branches": {
    "CD-001": {
      "title": "Build Orca adapter",
      "stable_title": "[CD-001][W1][build] Build Orca adapter",
      "type": "branch",
      "role": "build",
      "status": "active",
      "execution_wave": 1,
      "depends_on": [],
      "unblocks": [],
      "stale": false
    },
    "CD-002": {
      "title": "评测看板直观化重构",
      "stable_title": "bare title without bracket",
      "type": "branch",
      "role": "infra",
      "status": "active",
      "execution_wave": 1,
      "depends_on": [],
      "unblocks": [],
      "stale": false
    },
    "CD-003": {
      "title": "Already merged card",
      "stable_title": "[CD-003][W1][docs] Already merged card",
      "type": "branch",
      "role": "docs",
      "status": "merged",
      "execution_wave": 1,
      "depends_on": [],
      "unblocks": [],
      "stale": false
    }
  },
  "snapshots": [],
  "next_index": 4
}
EOF
printf 'Purpose: build adapter\n' > "$WORKTREE_PARENT/.conductor/branches/CD-001/brief.md"
printf '{"session_id":"SID-MERGED","role":"branch","branch_id":"CD-003"}\n' > "$WORKTREE_PARENT/.conductor/bindings/SID-MERGED.json"

cat > "$WORKTREE_SUB/.conductor/registry.json" <<'EOF'
{
  "schema_version": 1,
  "project": "well_timed",
  "master": {"session_id": "SID-WT-MASTER", "snapshot_id": null, "current_wave": 2, "active_interactive_branch_limit": null},
  "waves": [],
  "branches": {
    "CD-019": {
      "title": "FastBench routing",
      "stable_title": "[CD-019][W2][research] FastBench routing",
      "type": "branch",
      "role": "research",
      "status": "active",
      "execution_wave": 2,
      "depends_on": [],
      "unblocks": [],
      "stale": false
    }
  },
  "snapshots": [],
  "next_index": 20
}
EOF

NOW_MS="$(python3 -c 'import time; print(int(time.time()*1000))')"
cat > "$MOCK_STATE" <<EOF
{
  "next_num": 10,
  "worktrees": [
    {
      "worktreeId": "wt1::${WORKTREE_PARENT}::workspace:master-uuid",
      "displayName": "master",
      "path": "${WORKTREE_PARENT}",
      "agents": [
        {
          "paneKey": "tab1:leaf1",
          "address": "term_master",
          "agentType": "antigravity",
          "state": "done",
          "conversationName": "[CD-MAIN][master] demo",
          "toolName": null,
          "stateStartedAt": $((NOW_MS - 180000)),
          "updatedAt": $((NOW_MS - 60000)),
          "hasLivePty": true
        },
        {
          "paneKey": "tab3:leaf3",
          "address": "term_merged_linger",
          "agentType": "antigravity",
          "state": "done",
          "conversationName": "[CD-003][W1][docs] Already merged card",
          "toolName": null,
          "stateStartedAt": $((NOW_MS - 600000)),
          "updatedAt": $((NOW_MS - 600000)),
          "hasLivePty": true
        }
      ]
    },
    {
      "worktreeId": "wt_sub::${WORKTREE_SUB}::workspace:sub-uuid",
      "displayName": "well_timed",
      "path": "${WORKTREE_SUB}",
      "agents": [
        {
          "paneKey": "tab9:leaf9",
          "address": "term_wt_cd019",
          "agentType": "antigravity",
          "state": "working",
          "conversationName": "[CD-019][W2][research] FastBench routing",
          "toolName": "run_command",
          "preview": "Running eval shard 4/8",
          "stateStartedAt": $((NOW_MS - 120000)),
          "updatedAt": $((NOW_MS - 5000)),
          "hasLivePty": true
        }
      ]
    }
  ],
  "terminals": [
    {
      "handle": "term_master",
      "worktreeId": "wt1::${WORKTREE_PARENT}::workspace:master-uuid",
      "worktreePath": "${WORKTREE_PARENT}",
      "tabId": "tab1",
      "leafId": "leaf1",
      "title": "[CD-MAIN][master] demo",
      "connected": true,
      "writable": true
    },
    {
      "handle": "term_merged_linger",
      "worktreeId": "wt1::${WORKTREE_PARENT}::workspace:master-uuid",
      "worktreePath": "${WORKTREE_PARENT}",
      "tabId": "tab3",
      "leafId": "leaf3",
      "title": "[CD-003][W1][docs] Already merged card",
      "connected": true,
      "writable": true
    },
    {
      "handle": "term_wt_cd019",
      "worktreeId": "wt_sub::${WORKTREE_SUB}::workspace:sub-uuid",
      "worktreePath": "${WORKTREE_SUB}",
      "tabId": "tab9",
      "leafId": "leaf9",
      "title": "[CD-019][W2][research] FastBench routing",
      "connected": true,
      "writable": true
    }
  ],
  "mailbox": [],
  "terminal_sent": [],
  "closed": [],
  "orch_fail": false
}
EOF

cat > "$MOCK_BIN" <<'PYEOF'
#!/usr/bin/env python3
import json, os, sys, time

state_file = os.environ["MOCK_ORCA_STATE"]
with open(state_file) as f:
    st = json.load(f)

args = sys.argv[1:]
def save():
    with open(state_file, "w") as f:
        json.dump(st, f, indent=2)

def flag(name, default=None):
    if name in args:
        i = args.index(name)
        if i + 1 < len(args):
            return args[i + 1]
    return default

def resolve_wt_id(raw_wt):
    if not raw_wt or raw_wt == "active":
        return st["worktrees"][0]["worktreeId"] if st["worktrees"] else ""
    if raw_wt.startswith("id:"):
        return raw_wt[3:]
    if raw_wt.startswith("path:"):
        p = os.path.realpath(raw_wt[5:])
        for w in st["worktrees"]:
            if os.path.realpath(w["path"]) == p:
                return w["worktreeId"]
    return raw_wt

cmd = args[:2]
if cmd == ["terminal", "list"]:
    wt = flag("--worktree")
    terms = st["terminals"]
    if wt:
        target_id = resolve_wt_id(wt)
        if target_id:
            terms = [t for t in terms if t.get("worktreeId") == target_id]
    print(json.dumps({"ok": True, "result": {"terminals": terms}}))
    sys.exit(0)

if cmd == ["worktree", "ps"]:
    print(json.dumps({"ok": True, "result": {"worktrees": st["worktrees"]}}))
    sys.exit(0)

if cmd == ["terminal", "rename"]:
    h = flag("--terminal")
    title = flag("--title")
    for t in st["terminals"]:
        if t["handle"] == h:
            t["title"] = title
    for w in st["worktrees"]:
        for a in w.get("agents", []):
            if a.get("address") == h:
                a["conversationName"] = title
    save()
    print(json.dumps({"ok": True}))
    sys.exit(0)

if cmd == ["terminal", "create"]:
    wt = resolve_wt_id(flag("--worktree"))
    wt_path = next((w["path"] for w in st["worktrees"] if w["worktreeId"] == wt), st["worktrees"][0]["path"])
    n = st["next_num"]
    st["next_num"] += 1
    h = f"term_{n}"
    pk = f"tab{n}:leaf{n}"
    title = flag("--title") or "sh"
    command = flag("--command") or ""
    st["terminals"].append({
        "handle": h,
        "worktreeId": wt,
        "worktreePath": wt_path,
        "tabId": f"tab{n}",
        "leafId": f"leaf{n}",
        "title": title,
        "connected": True,
        "writable": True,
    })
    agent_type = None
    if "codex " in command:
        agent_type = "codex"
    elif "agy " in command:
        agent_type = "antigravity"
    if agent_type:
        now_ms = int(time.time() * 1000)
        for w in st["worktrees"]:
            if w["worktreeId"] == wt:
                w.setdefault("agents", []).append({
                    "paneKey": pk,
                    "address": h,
                    "agentType": agent_type,
                    "state": "working",
                    "conversationName": title,
                    "stateStartedAt": now_ms,
                    "updatedAt": now_ms,
                    "hasLivePty": True,
                })
    st.setdefault("created_commands", []).append(command)
    save()
    print(json.dumps({"ok": True, "result": {"terminal": {"handle": h, "tabId": f"tab{n}", "leafId": f"leaf{n}", "worktreeId": wt, "worktreePath": wt_path}}}))
    sys.exit(0)

if cmd == ["worktree", "create"]:
    name = flag("--name") or "wt-child"
    parent_path = st["worktrees"][0]["path"]
    wt_path = os.path.join(os.path.dirname(parent_path), name)
    os.makedirs(wt_path, exist_ok=True)
    wt_id = f"wt_{name}::{wt_path}::workspace:{name}"
    st["worktrees"].append({"worktreeId": wt_id, "displayName": name, "path": wt_path, "agents": []})
    save()
    print(json.dumps({"ok": True, "result": {"worktree": {"worktreeId": wt_id, "path": wt_path}}}))
    sys.exit(0)

if cmd == ["worktree", "set"]:
    wt = resolve_wt_id(flag("--worktree"))
    dn = flag("--display-name")
    for w in st["worktrees"]:
        if w["worktreeId"] == wt and dn is not None:
            w["displayName"] = dn
    save()
    print(json.dumps({"ok": True}))
    sys.exit(0)

if cmd == ["worktree", "activate"]:
    st["activated"] = resolve_wt_id(flag("--worktree"))
    save()
    print(json.dumps({"ok": True}))
    sys.exit(0)

if cmd in (["terminal", "focus"], ["terminal", "switch"]):
    st["focused"] = flag("--terminal")
    save()
    print(json.dumps({"ok": True}))
    sys.exit(0)

if cmd == ["orchestration", "send"]:
    if st.get("orch_fail"):
        print(json.dumps({"ok": False, "error": "simulated orchestration send error"}))
        sys.exit(1)
    bf = flag("--body-file")
    body = open(bf, "r", encoding="utf-8").read() if bf else (flag("--body") or "")
    msg_id = f"msg_{len(st['mailbox']) + 1}"
    st["mailbox"].append({
        "id": msg_id,
        "to": flag("--to"),
        "from": flag("--from"),
        "type": flag("--type"),
        "subject": flag("--subject"),
        "body": body,
        "used_body_file": bool(bf),
    })
    save()
    print(json.dumps({"ok": True, "result": {"id": msg_id}}))
    sys.exit(0)

if cmd == ["terminal", "send"]:
    st["terminal_sent"].append({"terminal": flag("--terminal"), "text": flag("--text")})
    save()
    print(json.dumps({"ok": True}))
    sys.exit(0)

if cmd == ["terminal", "wait"]:
    print(json.dumps({"ok": True}))
    sys.exit(0)

if cmd == ["terminal", "close"]:
    h = flag("--terminal")
    st["closed"].append({"handle": h, "tab": "--tab" in args})
    st["terminals"] = [t for t in st["terminals"] if t["handle"] != h]
    for w in st["worktrees"]:
        w["agents"] = [a for a in w.get("agents", []) if a.get("address") != h]
    save()
    print(json.dumps({"ok": True}))
    sys.exit(0)

print(json.dumps({"ok": False, "error": f"unsupported mock args: {args}"}))
sys.exit(1)
PYEOF
chmod +x "$MOCK_BIN"

export MOCK_ORCA_STATE="$MOCK_STATE"
export ORCA_CLI_COMMAND="$MOCK_BIN"
export ORCA_TERMINAL_HANDLE="term_master"
export ORCA_PANE_KEY="tab1:leaf1"
export ORCA_WORKTREE_ID="wt1::${WORKTREE_PARENT}::workspace:master-uuid"
export TERM_PROGRAM="Orca"

# 1. probe-env ownership & isolation
got="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" probe-env)"
[ "$got" = "orca" ] || fail "Expected probe-env=orca, got '$got'"
got_other="$(cd "$WORKTREE_OTHER" && bash "$CD_TMUX" probe-env)"
[ "$got_other" = "none" ] || fail "Expected probe-env=none in unrelated dir, got '$got_other'"
got_dis="$(cd "$WORKTREE_PARENT" && CD_ORCA_DISABLE=1 bash "$CD_TMUX" probe-env)"
[ "$got_dis" = "none" ] || fail "Expected probe-env=none with CD_ORCA_DISABLE=1, got '$got_dis'"
pass "probe-env ownership & isolation guard"

# 2. P0 #1: spawn-branch default is --here (same master workspace), --worktree & --workspace opt-in
spawned_here="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-branch "CD-001")"
[ -n "$spawned_here" ] || fail "spawn-branch CD-001 failed"
spawned_wt="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-branch "CD-002 --worktree")"
[ -n "$spawned_wt" ] || fail "spawn-branch CD-002 --worktree failed"
[ -L "$TMP/cd-002/.conductor" ] || fail "--worktree .conductor symlink missing"
python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
t1 = next(t for t in st["terminals"] if t["handle"] == "$spawned_here")
assert t1["worktreeId"] == "wt1::${WORKTREE_PARENT}::workspace:master-uuid", f"default should stay in master workspace, got {t1}"
t2 = next(t for t in st["terminals"] if t["handle"] == "$spawned_wt")
assert t2["worktreeId"] != "wt1::${WORKTREE_PARENT}::workspace:master-uuid", f"--worktree should open dedicated workspace, got {t2}"
assert t2["title"].startswith("[CD-002]"), f"title must enforce [CD-002] bracket prefix, got {t2['title']!r}"
PYEOF
pass "P0 #1: cd-enter defaults to --here; --worktree opt-in + [CD-NNN] title guaranteed"

# 3. P0 #3: live Orca addressing across federated sub-conductors (NO orca-panes.json entry for well_timed/CD-019!)
fp_sub="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" find-pane "well_timed/CD-019")"
[ "$fp_sub" = "term_wt_cd019|antigravity" ] || fail "federated find-pane well_timed/CD-019 failed, got '$fp_sub'"
# Ensure local CD-019 does NOT accidentally match well_timed/CD-019
fp_local_miss="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" find-pane "CD-019")"
[ -z "$fp_local_miss" ] || fail "local find-pane CD-019 must not cross-talk into well_timed, got '$fp_local_miss'"
# Sub-conductor can discover ancestor federation.yaml and reach main/CD-001!
fp_up="$(cd "$WORKTREE_SUB" && bash "$CD_TMUX" find-pane "main/CD-001")"
[ "$fp_up" = "${spawned_here}|antigravity" ] || fail "sub-conductor ancestor federation lookup main/CD-001 failed, got '$fp_up'"
pass "P0 #3: persistent federation.yaml + live Orca worktree ps cross-conductor addressing"

# 4. P0 #2: Orca mailbox delivery (`orca orchestration send --type status --body-file`), unified notify + pointer gate + --all-active
export ANTIGRAVITY_SOURCE_METADATA='{"tool":{"conversationId":"SID-MASTER"}}'
# 4a. Long pointer-less payload -> REJECTED (rc=2), mailbox untouched
long_txt="$(python3 -c 'print("x" * 900)')"
set +e
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" notify --to "CD-001" "$long_txt") 2>/dev/null
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "long pointer-less notify must exit 2, got $rc"

# 4b. Multi-target (local + federated) with valid path pointer -> passes & uses orchestration send --body-file
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" notify --to "CD-001,well_timed/CD-019" --path "docs/spec.md" "口径更新，请阅") >/dev/null \
  || fail "unified federated notify failed"

# 4c. Broadcast --all-active reaches both active local branches (CD-001, CD-002)
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" notify --all-active "快照已更新") >/dev/null \
  || fail "notify --all-active failed"

python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
assert len(st["terminal_sent"]) == 0, f"deliver/notify must NEVER use terminal send: {st['terminal_sent']}"
mb = st["mailbox"]
assert len(mb) == 4, f"expected 4 mailbox messages (2 multi + 2 broadcast), got {len(mb)}: {mb}"
for m in mb:
    assert m["type"] == "status", m
    assert m["used_body_file"] is True, m
tos = [m["to"] for m in mb]
assert "term_wt_cd019" in tos and "$spawned_here" in tos and "$spawned_wt" in tos, tos
logs = [json.loads(l) for l in open("$WORKTREE_PARENT/.conductor/notify-log.jsonl")]
assert len(logs) == 4 and logs[0]["from"] == "master" and logs[0]["pointer"] == "path:docs/spec.md", logs
PYEOF
unset ANTIGRAVITY_SOURCE_METADATA
pass "P0 #2: Orca orchestration mailbox delivery + size/pointer gate + --all-active + notify-log"

# 5. P1 #4 & #6: spawn-secretary (CD-S01) dedicated sidebar workspace by default + reuse +
#    --here / --workspace / spawn-branch passthrough + [DECISION_NEEDED] escalation
sec_out="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-secretary)"
case "$sec_out" in SPAWNED\|term_*\|agy) ;; *) fail "spawn-secretary unexpected output: $sec_out" ;; esac
sec_handle="$(printf '%s' "$sec_out" | cut -d'|' -f2)"
python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
sec_term = next(t for t in st["terminals"] if t["handle"] == "$sec_handle")
assert sec_term["worktreeId"] != "wt1::${WORKTREE_PARENT}::workspace:master-uuid", f"CD-S01 must default to dedicated workspace, got {sec_term}"
sec_wt = next(w for w in st["worktrees"] if w["worktreeId"] == sec_term["worktreeId"])
assert sec_wt["displayName"] == "CD-S01 秘书 · demo", f"unexpected CD-S01 workspace displayName: {sec_wt}"
PYEOF
# Calling spawn-secretary again focuses existing CD-S01 instead of duplicating (counts unchanged)
wt_cnt_live="$(python3 -c 'import json; st=json.load(open("'"$MOCK_STATE"'")); print(len(st["worktrees"]), len(st["terminals"]))')"
sec_again="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-secretary)"
case "$sec_again" in ALREADY_LIVE\|"$sec_handle"\|*) ;; *) fail "second spawn-secretary should reuse live tab, got: $sec_again" ;; esac
wt_cnt_after="$(python3 -c 'import json; st=json.load(open("'"$MOCK_STATE"'")); print(len(st["worktrees"]), len(st["terminals"]))')"
[ "$wt_cnt_live" = "$wt_cnt_after" ] || fail "idempotent spawn-secretary changed counts: $wt_cnt_live -> $wt_cnt_after"

# Escalate from well_timed/CD-019 -> automatically discovers federated live secretary CD-S01 in parent!
(cd "$WORKTREE_SUB" && CD_BRANCH=CD-019 ORCA_TERMINAL_HANDLE=term_wt_cd019 ORCA_WORKTREE_ID="wt_sub::${WORKTREE_SUB}::workspace:sub-uuid" \
  bash "$CD_TMUX" escalate --options "A: 保守阈值" --impact "well_timed/CD-019" "是否切新阈值？") >/dev/null \
  || fail "federated escalate to secretary failed"

python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
last = st["mailbox"][-1]
assert last["to"] == "$sec_handle", f"escalate should target live secretary $sec_handle, got {last}"
assert "[DECISION_NEEDED]" in last["body"] and "well_timed/CD-019" in last["body"], last
assert "推荐选项: A: 保守阈值" in last["body"], last
PYEOF
pass "P1 #4 & #6: secretary CD-S01 dedicated workspace spawn/reuse + federation-wide [DECISION_NEEDED] escalation"

# 6. P1 #5: live cd-status --all --json driven directly by Orca worktree ps
status_json="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" status --all --json)"
python3 - <<PYEOF
import json
d = json.loads('''$status_json''')
aliases = {p["alias"]: p for p in d["projects"]}
assert "main" in aliases and "well_timed" in aliases, aliases.keys()
wt_items = {it["id"]: it for it in aliases["well_timed"]["items"]}
assert wt_items["CD-019"]["state"] == "working" and wt_items["CD-019"]["tool"] == "run_command", wt_items["CD-019"]
assert "eval shard 4/8" in wt_items["CD-019"]["preview"], wt_items["CD-019"]
main_items = {it["id"]: it for it in aliases["main"]["items"]}
assert main_items["CD-003"]["lingering_after_close"] is True, main_items["CD-003"]
assert main_items["CD-S01"]["role"] == "secretary", main_items["CD-S01"]
PYEOF
pass "P1 #5: cd-status --all driven live by orca worktree ps (working/tool/preview/lingering/secretary)"

# 7. P1 #7: retire-branch --prune-merged auto-closes lingering merged tab (pane-only, no PTY /exit),
#    prunes stale binding, and NEVER closes another live tab whose title merely MENTIONS [CD-003] (B1, I4)
python3 - <<PYEOF
import json, time
st = json.load(open("$MOCK_STATE"))
now_ms = int(time.time() * 1000)
# Inject a live branch CD-020 whose title mentions merged [CD-003], plus a worktree-level preview
st["worktrees"][0]["preview"] = "SHARED WORKTREE PREVIEW MUST NOT LEAK"
st["worktrees"][0]["agents"].append({
    "paneKey": "tab20:leaf20",
    "address": "term_cd020",
    "agentType": "antigravity",
    "state": "working",
    "conversationName": "user-renamed-conv",
    "lastAssistantMessage": None,
    "stateStartedAt": now_ms,
    "updatedAt": now_ms,
    "hasLivePty": True,
})
st["terminals"].append({
    "handle": "term_cd020",
    "worktreeId": "wt1::${WORKTREE_PARENT}::workspace:master-uuid",
    "worktreePath": "${WORKTREE_PARENT}",
    "tabId": "tab20",
    "leafId": "leaf20",
    "title": "[CD-020] follow-up to [CD-003]",
    "connected": True,
    "writable": True,
})
json.dump(st, open("$MOCK_STATE", "w"), indent=2)
PYEOF

# Verify B1: find-pane CD-003 resolves ONLY term_merged_linger, NEVER term_cd020
fp_003="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" find-pane "CD-003")"
[ "$fp_003" = "term_merged_linger|antigravity" ] || fail "B1: expected term_merged_linger, got '$fp_003'"

(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" retire-branch --prune-merged) >/dev/null
[ ! -f "$WORKTREE_PARENT/.conductor/bindings/SID-MERGED.json" ] || fail "stale merged binding was not pruned"

# Verify B1 again AFTER CD-003 closed: find-pane CD-003 must now be EMPTY (must NOT match [CD-020] follow-up to [CD-003]!)
fp_003_after="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" find-pane "CD-003")"
[ -z "$fp_003_after" ] || fail "B1 regression: find-pane CD-003 matched unrelated tab '$fp_003_after'"

python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
closed_handles = [c["handle"] for c in st["closed"]]
assert "term_merged_linger" in closed_handles, f"lingering merged tab was not closed: {st['closed']}"
assert "term_cd020" not in closed_handles, f"B1 regression: unrelated live tab term_cd020 was closed!"
assert all(not c["tab"] for c in st["closed"]), f"I4 regression: close used --tab: {st['closed']}"
assert len(st["terminal_sent"]) == 0, f"I4 regression: retire-branch injected PTY text: {st['terminal_sent']}"
PYEOF
pass "P1 #7 + B1 + I4: prefix-only addressing, safe --prune-merged, pane-only close, zero PTY send"

# 8. Review regressions: B3 preview leak, B4 dead-secretary escalate fallback, B5 claude launch,
#    I1 title-first id, I2 /tmp pointer bypass, I3 multi --path, I5 off-conductor, I6 rsplit, I12 self-skip, M8 --unlock/--lock
# 8a. B3: multi-agent shared worktree must NOT leak worktree.preview to an agent with null lastAssistantMessage
status_b3="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" status --json)"
python3 - <<PYEOF
import json
d = json.loads('''$status_b3''')
for p in d["projects"]:
    for it in p["items"]:
        assert "SHARED WORKTREE PREVIEW" not in (it.get("preview") or ""), f"B3 preview leaked into {it}"
PYEOF

# 8b. I1: title-first id extraction finds CD-020 even though conversationName is 'user-renamed-conv'
lp_i1="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" list-panes)"
grep -Fq 'branch=CD-020' <<<"$lp_i1" || fail "I1 regression: list-panes missed title-first CD-020: $lp_i1"

# 8c. B4 + I13: mark secretary tab exited (hasLivePty=false), escalate must fall back to CD-MAIN with type=escalation
python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
for w in st["worktrees"]:
    for a in w.get("agents", []):
        if a.get("address") == "$sec_handle":
            a["hasLivePty"] = False
json.dump(st, open("$MOCK_STATE", "w"), indent=2)
PYEOF
(cd "$WORKTREE_PARENT" && CD_BRANCH=CD-001 bash "$CD_TMUX" escalate --options "opt A" "dead secretary fallback?") >/dev/null \
  || fail "B4 regression: escalate failed to fall back when secretary was exited"
python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
last = st["mailbox"][-1]
assert last["to"] == "term_master", f"B4: expected fallback to term_master, got {last}"
assert last["type"] == "escalation", f"I13: expected type=escalation, got {last}"
PYEOF

# 8d. B5: spawn-branch CD-001 claude actually launches `claude -n` (not agy)
spawned_cc="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-branch "CD-001 claude")"
[ -n "$spawned_cc" ] || fail "B5: spawn-branch claude failed"
python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
assert any(" claude -n " in c and "CD_BRANCH=CD-001 " in c for c in st["created_commands"]), st["created_commands"]
PYEOF

# 8e. I2 + I3 + I12 + N1: /tmp and external --path /etc/hostname do NOT bypass pointer gate;
#     multiple --path pointers appear in wire_body; --all-active skips self
printf 'second spec\n' > "$WORKTREE_PARENT/docs/spec2.md"
set +e
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" notify --to "CD-001" "$(python3 -c 'print("see /tmp and .conductor " + "z"*850)')") 2>/dev/null
rc_i2=$?
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" notify --to "CD-001" --path "/etc/hostname" "$(python3 -c 'print("z"*850)')") 2>/dev/null
rc_n1=$?
set -e
[ "$rc_i2" -eq 2 ] || fail "I2 regression: /tmp/.conductor bypassed pointer gate (rc=$rc_i2)"
[ "$rc_n1" -eq 2 ] || fail "N1 regression: external --path /etc/hostname bypassed pointer gate (rc=$rc_n1)"

(cd "$WORKTREE_PARENT" && CD_BRANCH=CD-001 bash "$CD_TMUX" notify --all-active --path "docs/spec.md" --path "docs/spec2.md" "multi ptr test") >/dev/null
python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
last = st["mailbox"][-1]
assert "path:docs/spec.md" in last["body"] and "path:docs/spec2.md" in last["body"], f"I3: missing both paths: {last['body']}"
assert last["to"] != "$spawned_here", f"I12: --all-active self-notified CD-001: {last}"
PYEOF

# 8f. I5 + I6: bare target outside .conductor fails closed; relative ../[CD-001] & ../proj/[CD-001] work
fp_off="$(cd "$WORKTREE_OTHER" && CD_RUNTIME_BACKEND=orca bash "$CD_TMUX" find-pane "CD-019")"
[ -z "$fp_off" ] || fail "I5 regression: bare target outside .conductor matched '$fp_off'"
fp_rel="$(cd "$WORKTREE_SUB" && bash "$CD_TMUX" find-pane "../[CD-001]")"
[ -n "$fp_rel" ] || fail "I6 regression: ../[CD-001] from sub-conductor failed to resolve"
fp_rel2="$(cd "$WORKTREE_OTHER" && CD_RUNTIME_BACKEND=orca bash "$CD_TMUX" find-pane "../proj/[CD-001]")"
[ -n "$fp_rel2" ] || fail "I6 regression: ../proj/[CD-001] failed to resolve"

# 8g. M8: cd-status --unlock / --lock manages .firewall-off
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" status --unlock >/dev/null)
[ -f "$WORKTREE_PARENT/.conductor/.firewall-off" ] || fail "M8: status --unlock did not create .firewall-off"
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" status --lock >/dev/null)
[ ! -f "$WORKTREE_PARENT/.conductor/.firewall-off" ] || fail "M8: status --lock did not remove .firewall-off"

# 8h. B6 + R2: begin-merge ALWAYS wipes pre-existing report.approved (blocks branch self-approval);
#     unpinned empty report.approved is rejected by finalize-merge; approve-merge pins live digest
#     and rejects post-verify tamper!
mkdir -p "$WORKTREE_PARENT/.conductor/branches/CD-001"
printf '# Report\noriginal\n' > "$WORKTREE_PARENT/.conductor/branches/CD-001/completion-report.md"
python3 - <<PYEOF
import json
p = "$WORKTREE_PARENT/.conductor/registry.json"
r = json.load(open(p))
r["branches"]["CD-001"]["status"] = "report_ready"
json.dump(r, open(p, "w"), indent=2)
PYEOF
sha_orig="$(sha256sum "$WORKTREE_PARENT/.conductor/branches/CD-001/completion-report.md" | awk '{print $1}')"
# Branch attempts self-approval before begin-merge -> begin-merge MUST wipe it
printf 'sha256:%s\n' "$sha_orig" > "$WORKTREE_PARENT/.conductor/branches/CD-001/report.approved"
python3 "$REPO/claude-code/scripts/registry.py" begin-merge "$WORKTREE_PARENT/.conductor" CD-001 >/dev/null
[ ! -e "$WORKTREE_PARENT/.conductor/branches/CD-001/report.approved" ] || fail "R2 regression: begin-merge kept pre-existing report.approved!"

# Unpinned empty touch report.approved MUST be rejected by finalize-merge
touch "$WORKTREE_PARENT/.conductor/branches/CD-001/report.approved"
cat > "$WORKTREE_PARENT/.conductor/branches/CD-001/merge-record.md" <<EOF
# Merge Record: CD-001
- completion_report: .conductor/branches/CD-001/completion-report.md
- completion_report_sha256: $sha_orig
- verifier: APPROVE
## Summary
ok
## Proposed Global Decisions
- none
## Candidate invariant dispositions
- none
## Snapshot delta
- none
EOF
set +e
python3 "$REPO/claude-code/scripts/registry.py" finalize-merge "$WORKTREE_PARENT/.conductor" CD-001 "$WORKTREE_PARENT/.conductor/branches/CD-001/merge-record.md" 2>/dev/null
rc_unpinned=$?
set -e
[ "$rc_unpinned" -ne 0 ] || fail "R2 regression: finalize-merge accepted unpinned empty report.approved!"

# Proper approve-merge pins live sha256; tampering report afterwards -> finalize-merge REJECTS!
python3 "$REPO/claude-code/scripts/registry.py" approve-merge "$WORKTREE_PARENT/.conductor" CD-001 "$sha_orig" >/dev/null
printf '# Report\ntampered\n' > "$WORKTREE_PARENT/.conductor/branches/CD-001/completion-report.md"
sed -i "s/$sha_orig/$(sha256sum "$WORKTREE_PARENT/.conductor/branches/CD-001/completion-report.md" | awk '{print $1}')/" "$WORKTREE_PARENT/.conductor/branches/CD-001/merge-record.md"
set +e
python3 "$REPO/claude-code/scripts/registry.py" finalize-merge "$WORKTREE_PARENT/.conductor" CD-001 "$WORKTREE_PARENT/.conductor/branches/CD-001/merge-record.md" 2>/dev/null
rc_b6=$?
set -e
[ "$rc_b6" -ne 0 ] || fail "B6 regression: finalize-merge accepted a report tampered after approve-merge!"
pass "Review regressions B3/B4/B5/B6/R2 + I1/I2/I3/I5/I6/I12/I13 + M8/N1"

# 9. Dedicated CD-S01 workspace reuse after close + --here + --workspace + spawn-branch passthrough + CD-E01 default --here
wt_count_before="$(python3 -c 'import json; print(len(json.load(open("'"$MOCK_STATE"'"))["worktrees"]))')"
# Close dead/exited CD-S01 terminal, re-spawn -> MUST reuse existing "CD-S01 秘书 · demo" workspace without duplicating
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" retire-branch CD-S01) >/dev/null
sec_re="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-secretary)"
case "$sec_re" in SPAWNED\|term_*\|agy) ;; *) fail "re-spawn secretary unexpected output: $sec_re" ;; esac
sec_re_handle="$(printf '%s' "$sec_re" | cut -d'|' -f2)"
python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
assert len(st["worktrees"]) == int("$wt_count_before"), f"re-spawning CD-S01 should reuse workspace, count changed {len(st['worktrees'])} vs $wt_count_before"
t = next(t for t in st["terminals"] if t["handle"] == "$sec_re_handle")
w = next(w for w in st["worktrees"] if w["worktreeId"] == t["worktreeId"])
assert w["displayName"] == "CD-S01 秘书 · demo", w
PYEOF

# Close CD-S01 and test --here via spawn-branch passthrough (`CD-S01 --here codex`)
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" retire-branch CD-S01) >/dev/null
sec_here="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-branch "CD-S01 --here codex")"
case "$sec_here" in SPAWNED\|term_*\|codex) ;; *) fail "spawn-branch CD-S01 --here codex unexpected output: $sec_here" ;; esac
sec_here_handle="$(printf '%s' "$sec_here" | cut -d'|' -f2)"
python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
t = next(t for t in st["terminals"] if t["handle"] == "$sec_here_handle")
assert t["worktreeId"] == "wt1::${WORKTREE_PARENT}::workspace:master-uuid", f"CD-S01 --here must stay in master workspace, got {t}"
PYEOF

# Close CD-S01 and test custom --workspace name
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" retire-branch CD-S01) >/dev/null
sec_ws="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-secretary --workspace "Custom Sec")"
case "$sec_ws" in SPAWNED\|term_*\|agy) ;; *) fail "spawn-secretary --workspace unexpected output: $sec_ws" ;; esac
sec_ws_handle="$(printf '%s' "$sec_ws" | cut -d'|' -f2)"
python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
t = next(t for t in st["terminals"] if t["handle"] == "$sec_ws_handle")
w = next(w for w in st["worktrees"] if w["worktreeId"] == t["worktreeId"])
assert w["displayName"] == "Custom Sec", w
PYEOF

# Verify CD-E01 still defaults to --here (master workspace)
exp_out="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-explainer)"
case "$exp_out" in SPAWNED\|term_*\|agy) ;; *) fail "spawn-explainer unexpected output: $exp_out" ;; esac
exp_handle="$(printf '%s' "$exp_out" | cut -d'|' -f2)"
python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
t = next(t for t in st["terminals"] if t["handle"] == "$exp_handle")
assert t["worktreeId"] == "wt1::${WORKTREE_PARENT}::workspace:master-uuid", f"CD-E01 must default to --here, got {t}"
PYEOF

# Missing --workspace value and unrecognized --flag return exit 2
set +e
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-secretary --workspace) 2>/dev/null
rc_bad_ws=$?
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-secretary --worspace Foo) 2>/dev/null
rc_bad_flag=$?
set -e
[ "$rc_bad_ws" -eq 2 ] || fail "spawn-secretary --workspace without name must exit 2, got $rc_bad_ws"
[ "$rc_bad_flag" -eq 2 ] || fail "spawn-secretary --worspace typo must exit 2, got $rc_bad_flag"

# I3: renamed dedicated workspace is still recovered via slug fallback (no duplicate workspace)
python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
for w in st["worktrees"]:
    if w.get("displayName") == "CD-S01 秘书 · demo":
        w["displayName"] = "User Renamed Sec"
json.dump(st, open("$MOCK_STATE", "w"), indent=2)
PYEOF
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" retire-branch CD-S01) >/dev/null
wt_before_rename="$(python3 -c 'import json; print(len(json.load(open("'"$MOCK_STATE"'"))["worktrees"]))')"
sec_rec="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-secretary)"
case "$sec_rec" in SPAWNED\|term_*\|agy) ;; *) fail "renamed workspace recovery failed: $sec_rec" ;; esac
wt_after_rename="$(python3 -c 'import json; print(len(json.load(open("'"$MOCK_STATE"'"))["worktrees"]))')"
[ "$wt_before_rename" = "$wt_after_rename" ] || fail "I3: renamed workspace was duplicated ($wt_before_rename -> $wt_after_rename)"

# M7: ALREADY_LIVE with explicit --here prints relocation hint on stderr
hint_err="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-secretary --here 2>&1 >/dev/null)"
grep -Fq "close it first to relocate" <<<"$hint_err" || fail "M7: expected relocate hint on stderr, got '$hint_err'"

# --ws= and CD-E01 --workspace= variants
(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" retire-branch CD-E01) >/dev/null
exp_ws="$(cd "$WORKTREE_PARENT" && bash "$CD_TMUX" spawn-explainer --ws="Exp Desk")"
case "$exp_ws" in SPAWNED\|term_*\|agy) ;; *) fail "spawn-explainer --ws= failed: $exp_ws" ;; esac
exp_ws_h="$(printf '%s' "$exp_ws" | cut -d'|' -f2)"
python3 - <<PYEOF
import json
st = json.load(open("$MOCK_STATE"))
t = next(t for t in st["terminals"] if t["handle"] == "$exp_ws_h")
w = next(w for w in st["worktrees"] if w["worktreeId"] == t["worktreeId"])
assert w["displayName"] == "Exp Desk", w
PYEOF

pass "CD-S01 workspace reuse/recovery, --here/--ws= passthrough, unknown flag rejection, and CD-E01 --here default"

echo "ALL Conductor v2 Orca runtime tests PASSED"
