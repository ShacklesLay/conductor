---
name: cd-notify
description: "One-way Orca mailbox message to one, many, or --all-active live branches/roles (including cross-conductor project/CD-NNN targets and [DECISION_NEEDED] escalations). Enforces the size/pointer gate and logs to .conductor/notify-log.jsonl."
---

<!-- AUTO-GENERATED from commands-src/cd-notify.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — check sender identity and live Orca targets.** Run:

```bash
R="${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-notify"
S=$(bash "$R/scripts/cd-tmux.sh" self-id)
echo "self: ${S%%|*} (${S#*|})"
bash "$R/scripts/cd-tmux.sh" list-panes --all 2>/dev/null || true
```

Request: `$ARGUMENTS`

**`cd-notify` is the unified one-way Orca mailbox channel** (covers single-target, multi-target, cross-conductor `<project>/CD-NNN`, `--all-active` broadcast, and `[DECISION_NEEDED]` escalations). Under the hood it queries live Orca (`orca worktree ps --json`) by `(owning .conductor, [CD-NNN])` and delivers via **`orca orchestration send --type status --body-file <file> --json`** — asynchronously queued with zero PTY injection or composer-blocked (`rc=7`) failures.

**Core guardrails (enforced by the script):**
- **Size / pointer gate:** short plain-text heads-ups (`<=800` chars) pass directly; longer messages **must** carry a resolvable commit hash or on-disk path pointer (write/commit first, then point — never dump walls of raw context into a peer session).
- **Fail-closed sender identity (`self-id`):** resolved from env/registry/bindings; unbound sessions carry a `非 master 口径` label automatically.
- **Audit log:** every `rc=0` delivery appends to `.conductor/notify-log.jsonl`.

**Send in ONE command:**

- **Standard / multi-target / federated / broadcast:**
  ```bash
  # Single or comma list (local CD-NNN, master, secretary, or federated well_timed/CD-019):
  bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-notify/scripts/cd-tmux.sh" notify --to "CD-019,well_timed/CD-010" --path "docs/spec.md" "更新了接口口径，请阅"

  # Broadcast to all active branches in current project:
  bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-notify/scripts/cd-tmux.sh" notify --all-active "master snapshot 已更新，继续前请重读 brief"

  # Multiline message (write to a temp file first, never wrestle with shell quoting):
  bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-notify/scripts/cd-tmux.sh" notify --to "CD-019" --body-file /tmp/cd-note.txt
  ```

- **Decision escalation (`[DECISION_NEEDED]` to live secretary, falling back to master):**
  ```bash
  bash "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-notify/scripts/cd-tmux.sh" escalate --options "推荐方案 A（低风险）" --impact "CD-019 / releases" "是否切到新 schema？"
  ```

**Report per target strictly from the script's output & exit code:**
- `DELIVERED <target> <handle>` → `sent ✅` (Orca queued/delivered; command exits `0` only if every target succeeded).
- `NOT-DELIVERED <target> (rc=<3|4|5>): <reason>` (per-target: `rc=3` no live tab, `rc=4` agent exited, `rc=5` Orca send error; overall command exits `1` if any target failed, or `2` if rejected by the size/pointer gate) → quote the exact reason; do not paraphrase or silently retry.
- **A partially-failed batch is not a successful notify** — never summarize a mixed batch as done.

Never send secrets (written verbatim to `.conductor/notify-log.jsonl`).
