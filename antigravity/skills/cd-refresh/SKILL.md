---
name: cd-refresh
description: "Reset ONE branch's context — persist its ledger + pruned wip, retire its Orca tab, and respawn fresh from brief + ledger + wip. Master-only; other branches keep running."
---

<!-- AUTO-GENERATED from commands-src/cd-refresh.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — check refresh target:**
```bash
B="$ARGUMENTS"; D=".conductor/branches/$B"; R="${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-refresh"
if [ ! -f "$D/brief.md" ]; then echo "NO brief for $B — nothing to refresh."
else echo "brief: ok"
  [ -f "$D/wip.md" ] && echo "wip.md: $(wc -l < "$D/wip.md") lines" || echo "wip.md: MISSING"
  P="$(bash "$R/scripts/cd-tmux.sh" find-pane "$B" 2>/dev/null)"
  [ -n "$P" ] && echo "tab: ${P%%|*} (${P##*|})" || echo "tab: none"
fi
```

Refresh is **persist → retire → respawn fresh** (keeps `brief.md`, append-only `ledger.md`, and pruned `wip.md`; drops the long transcript). **Never retire before `refresh.ok` appears** if the tab is live.

### Step 1 — Persist gate (skip if no live agent tab)
Send the persist order via Orca mailbox (`deliver`) and wait for `.conductor/branches/$ARGUMENTS/refresh.ok`:

```bash
B="$ARGUMENTS"; D=".conductor/branches/$B"; R="${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-refresh"
rm -f "$D/refresh.ok"
P="$(bash "$R/scripts/cd-tmux.sh" find-pane "$B")"
pid="${P%%|*}"; cmd="${P##*|}"
case "$cmd" in
  claude|node|codex|agy|antigravity|agent) is_live=1 ;;
  *) is_live=0 ;;
esac
if [ -z "$pid" ] || [ "$is_live" -eq 0 ]; then
  echo "no live agent tab for $B — skipping persist; respawning from on-disk files"
else
  TMP_MSG="$(mktemp)"
  printf '%s\n' "Conductor refresh: (A) 把本次新产生的实验分数/决策/排除方案【追加】进 .conductor/branches/$B/ledger.md（只增不删）；(B) 将 .conductor/branches/$B/wip.md 精炼为当前控制态快照（进行中/下一步/假设/路径命令 + 指向 ledger.md，删过时行，绝不碰 ledger.md）。完成后执行 touch .conductor/branches/$B/refresh.ok 并停住。" > "$TMP_MSG"
  if ! bash "$R/scripts/cd-tmux.sh" deliver --subject "Conductor refresh $B" --body-file "$TMP_MSG" "$B"; then
    rm -f "$TMP_MSG"
    echo "ABORT: persist order delivery failed — do NOT retire."
    exit 1
  fi
  rm -f "$TMP_MSG"
  i=0; until [ -f "$D/refresh.ok" ] || [ "$i" -ge 200 ]; do sleep 3; i=$((i+1)); done
  if [ ! -f "$D/refresh.ok" ]; then
    echo "ABORT: refresh.ok did not appear — do NOT retire."
    exit 0
  fi
  echo "refresh.ok received — safe to retire."
fi
```
If `ABORT` printed, stop and report to the user.

### Step 2 — Retire old tab & clear stale binding (KEEP `brief.md`, `ledger.md`, `wip.md`)
```bash
B="$ARGUMENTS"; D=".conductor/branches/$B"; R="${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-refresh"
old_sid="$(jq -r --arg b "$B" '.branches[$b].bound_session_id // empty' .conductor/registry.json 2>/dev/null || true)"
[ -n "$old_sid" ] && rm -f ".conductor/bindings/$old_sid.json"
rm -f "$D/.wip-checkpoint" "$D/.wip-nudge-ts" "$D/refresh.ok"
bash "$R/scripts/cd-tmux.sh" retire-branch "$B" || true
```

### Step 3 — Respawn fresh in the current Orca workspace
```bash
B="$ARGUMENTS"; R="${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-refresh"
ENG="$(jq -r --arg b "$B" '.branches[$b].engine // "agy"' .conductor/registry.json 2>/dev/null || echo agy)"
[ "$ENG" = "claude" ] && ENG="agy"
bash "$R/scripts/cd-tmux.sh" spawn-branch "$B $ENG"
```
Confirm the new tab greets as `$ARGUMENTS` and restates its continuation point from `brief.md + ledger.md + wip.md`.
