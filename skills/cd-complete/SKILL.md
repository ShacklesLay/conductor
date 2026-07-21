---
name: cd-complete
description: "Generate this branch's completion report (run in the branch, after the user confirms it's done)."
---

<!-- AUTO-GENERATED from commands-src/cd-complete.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — resolve your branch id and brief.** A codex branch pane opened via
`cd-enter` has `CD_BRANCH` set; use it. Run this and read the output before writing
(substitute the printed `branch=<id>` for `<branch-id>` everywhere below):

```bash
B="${CD_BRANCH:-}"
if [ -z "$B" ]; then echo "CD_BRANCH unset — use the branch id from your session context (the brief header 'You are Conductor branch CD-NNN')."; else echo "branch=$B"; echo "--- brief ---"; cat ".conductor/branches/$B/brief.md" 2>/dev/null; fi
```

Only proceed if the **user has confirmed** this branch is complete (a branch may suggest completion, but only the user confirms it).

Write `.conductor/branches/<branch-id>/completion-report.md` (your own branch dir — allowed) using this structure. Keep the Suggested Merge Note ≤150 words — it is the only text intended for the master context:

```markdown
# Completion Report: <branch-id> — <title>

## Result
3–6 sentences on the outcome.

## Artifacts / Files
- paths produced or changed

## Decisions Made Locally
- ...

## Proposed Global Decisions
- Decision / Scope affected / Why it matters / Branches affected / Recommended master action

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
<!-- 跨分支稳定经验候选，供 master 在 cd-merge 时按「候选不变量晋升 SOP」逐条 gate + 四选一。
     优先填：本分支「被用户纠正过」且「非本任务专属」的点（这类最可能跨分支复用）。
     一行一条，附 [scope] + 代价 + 你认为的 origin（结论达成日/本分支）。无则写「无」。 -->
- 无

## Suggested Merge Note
<=150 words. The compressed, master-ready summary.
```

After writing, run the STATE-reconcile nag to confirm the `## STATE reconcile` section is actually answered (nag-only, never blocks; skips silently if the project has no `docs_tool.py`):

```bash
python3 docs/docs_tool.py reconcile ".conductor/branches/<branch-id>/completion-report.md" 2>/dev/null || true
```

A missing or still-placeholder `## STATE reconcile` section means the report is incomplete — **sync the touched STATE / LIVING doc now**, then fill the section, before telling the user to merge.

Writing this report flips the branch to `report_ready` automatically. Tell the user to run `/conductor-cc:cd-merge <branch-id>` from the **master** session to fold the result in.
