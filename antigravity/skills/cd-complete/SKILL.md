---
name: cd-complete
description: "Generate this branch's completion report (run in the branch, after the user confirms it's done)."
---

<!-- AUTO-GENERATED from commands-src/cd-complete.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — resolve your branch id and brief.** Resolve from `CD_BRANCH` or this session's
binding in `.conductor/bindings/`. Run this and read the output before writing (substitute
the printed `branch=<id>` for `<branch-id>` everywhere below):

```bash
R="${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-complete"
B="${CD_BRANCH:-}"
if [ -z "$B" ]; then
  SID="$(bash "$R/scripts/cd-tmux.sh" session-id 2>/dev/null || true)"
  [ -n "$SID" ] && B="$(jq -r '.branch_id // empty' ".conductor/bindings/$SID.json" 2>/dev/null || true)"
fi
if [ -z "$B" ]; then echo "Branch binding not found — run /cd-bind <id> or use the branch id from your session context."; else echo "branch=$B"; echo "--- brief ---"; cat ".conductor/branches/$B/brief.md" 2>/dev/null; fi
```

Only proceed if the **user has confirmed** this branch is complete (a branch may suggest completion, but only the user confirms it).

🔴 **First, check whether this project declares EXTRA mandatory sections.** `merge_preflight.py` enforces the skeleton below **plus** whatever `.conductor/preflight.json` lists in `extra_report_sections`. Missing one is a hard preflight FAIL — the verifier never even starts, and the round trip costs the branch a full merge attempt:

```bash
python3 -c "import json,os;p='.conductor/preflight.json';print('\n'.join(json.load(open(p)).get('extra_report_sections',[])) if os.path.exists(p) else '(none)')"
```

Write every name it prints as its own `##` section, placed **before** `## Suggested Merge Note`. (A project that declares none is the normal case.)

Write `.conductor/branches/<branch-id>/completion-report.md` (your own branch dir — allowed) using this structure. Keep the Suggested Merge Note ≤150 words; it becomes the merge archive's short summary, not an automatic addition to the active master snapshot:

```markdown
# Completion Report: <branch-id> — <title>

## Result
3–6 sentences on the outcome.

## Artifacts / Files
<!-- Every path listed here must have been verified to exist on disk, not inferred
     from a tool's success output. -->
- paths produced or changed

## Decisions Made Locally
- ...

## Proposed Global Decisions
<!-- One item per decision. "None" is valid. Do not silently treat a branch-local
     decision as globally binding. -->
- Decision:
  - Scope affected:
  - Why it matters:
  - Branches likely affected:
  - Recommended disposition: accepted / rejected / deferred / needs_user
  - Recommended durable destination: merge archive / INVARIANTS / existing doc or runbook / existing skill / follow-up branch

## Validation / Checks
- what you ran/verified

## STATE reconcile
<!-- 收口强制项（不能静默跳过）：本次改动是否触及某 STATE / LIVING 面？
     STATE 集见项目 CLAUDE.md「看现状入口」段 / docs/INDEX.md 顶部 pinned 节。
     逐条作答，未触及也要显式写「未触及」——留占位符 = 报告不完整。 -->
- 触及的 STATE 面 / 文档：<填「未触及」或列具体 docs/ 文档>
- 是否已同步：<已同步 / N/A>

## Risks
- ...

## 候选不变量
<!-- 跨分支稳定经验候选。每条必须回答六项证据；缺一项就只能归档或路由到
     非常驻层，不能进入 INVARIANTS。无候选时删除下列字段，只写「- 无」。 -->
- Rule (one executable line: scope + trigger + action + cost):
- Named future consumers (at least two branches/task classes):
- Stability evidence:
- Why it must be injected at global session start:
- High-cost recurrence evidence / counterfactual:
- Novelty check (AGENTS/CLAUDE, current INVARIANTS, skill descriptions, docs/runbooks):
- Recommended route:
- If INVARIANTS is at capacity, replace/dedupe/graduate/retire:

## Suggested Merge Note
<=150 words. The compressed summary for the immutable merge archive.
```

**Verify every artifact on disk before you claim it.** `ls` each path in `## Artifacts / Files`; never rely on a command's optimistic echo. A `cp` into a root-owned or read-only directory can report success and leave nothing behind, and files can also be swept afterwards — so "the command printed no error" is not evidence the artifact exists. A report listing artifacts that are not on disk is a fabricated deliverable, and `cd-merge-verify` rejects the branch for it.

After writing, run the STATE-reconcile nag to confirm the `## STATE reconcile` section is actually answered (nag-only, never blocks; skips silently if the project has no `docs_tool.py`):

```bash
python3 docs/docs_tool.py reconcile ".conductor/branches/<branch-id>/completion-report.md" 2>/dev/null || true
```

A missing or still-placeholder `## STATE reconcile` section means the report is incomplete — **sync the touched STATE / LIVING doc now**, then fill the section, before telling the user to merge.

**Last step — hand the state over explicitly:**

```bash
python3 "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-complete/scripts/registry.py" mark-report-ready ".conductor" "<branch-id>"
```

⚠ **Do not rely on this happening by itself.** The PostToolUse hook only flips the state when the report lands via `Edit` / `Write` / `MultiEdit`; writing it with a Bash heredoc (`cat > …/completion-report.md`) bypasses the hook entirely — **the state does not flip and nothing reports an error**, and the master's `begin-merge` then refuses with `cannot begin merge from state 'active'`. `mark-report-ready` is idempotent (it returns 0 when the branch is already `report_ready`), so running it is safe whether or not the hook already fired.

Then tell the user to run `/conductor-cc:cd-merge <branch-id>` from the **master** session to fold the result in.
