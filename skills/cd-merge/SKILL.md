---
name: cd-merge
description: "Merge an approved branch completion-report into the master snapshot (master only)."
---

<!-- AUTO-GENERATED from commands-src/cd-merge.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — set the merge lock and load the completion report (your ONLY input).** Run and
read the output:

```bash
B="$ARGUMENTS"; D=".conductor"; if [ ! -f "$D/branches/$B/completion-report.md" ]; then echo "MISSING REPORT for $B — the branch must run /conductor-cc:cd-complete first."; else printf '%s' "$B" > "$D/.merge-lock"; echo "merge-lock set for $B"; echo "=== completion-report.md ($B) ==="; cat "$D/branches/$B/completion-report.md"; fi; true
```

Steps (do not read the branch's working history or files — only the report above):
1. **Verify first.** Spawn an isolated Codex verifier with `spawn_agent` and wait for its result with `wait_agent`; inline verification in the master session is forbidden. Give the verifier the branch id `$ARGUMENTS`, the brief path `.conductor/branches/$ARGUMENTS/brief.md`, and the report path `.conductor/branches/$ARGUMENTS/completion-report.md`. Instruct it to adversarially confirm every mandatory section is present and truthful, deliverables are real (spot-check paths/commits), and claims are evidenced; it must not read branch working history or edit any file. Apply the same bar as the `cd-merge-verify` agent (see `claude-code/agents/cd-merge-verify.md`). If no isolated sub-agent is available, stop and report the blocked verification rather than falling back inline. Only after the verifier returns APPROVE may the master run `touch .conductor/branches/$ARGUMENTS/report.approved`; on REJECT, follow Step 2. NOTE: the claude PreToolUse merge-gate hook that blocks the snapshot edit until `report.approved` exists is claude-only — a codex master must self-enforce this ordering (sub-agent verify → sentinel → edit).
2. **If REJECTED:** do not merge. Summarize what's missing for the user, remove the lock (`rm -f .conductor/.merge-lock`), and stop.
3. **If APPROVED:** append the report's **Suggested Merge Note** to `.conductor/master-snapshot.md` (compress further and normalize terminology). The merge-gate hook allows this edit only because `report.approved` now exists. Surface any **Proposed Global Decisions** to the user for explicit confirmation before treating them as binding.
4. **候选不变量晋升（仅当本项目有 `.conductor/INVARIANTS.md`，且报告含 `## 候选不变量` 节且非「无」）。** 逐条按下方 SOP gate + 四选一；**只 ② 派生新卡，①③④ 在本次 merge 内联完成**，保持 merge 步骤不膨胀。（若报告无该节或为「无」→ 跳过。）

   <!-- 候选不变量晋升 SOP — 与 .conductor/conventions.md「毕业 checklist」同一份，原文一致；改一处须同步另一处（garden 抓漂移）。 -->

   对 completion-report `## 候选不变量` 节逐条处置：先过 gate，再按形态四选一。

   【Gate，不过即处置④】① 跨分支(≥2 个未来分支会撞)? ② 稳定(不绑定马上要改的代码/路径)? 任一为否 → ④。

   | 处置 | 选它的判据 | 怎么做 |
   |---|---|---|
   | ① 账本 | 觉察型 —— 一句话规矩，你"记着"而非"调用"它；撑不起独立 skill/doc | 追加一行进 `.conductor/INVARIANTS.md`（master record，master 可直接 append）：`[scope] 规矩 —— 代价 (origin: 结论达成日/分支)`；跑 docs_tool.py invariants。本次 merge 内联完成。 |
   | ② 做成 skill | 流程型 —— 多步、跨分支按名复用、值得 invoke 成一个单元；且现有 skill 未覆盖 | 不在本次 merge 内联；记一笔另开卡，按下方步骤做。 |
   | ③ 进 runbook/文档 | 流程型但：窄(绑某子系统)/ 是"读"不是"invoke"/ 太小撑不起 skill / 已有枢纽文档是天然归宿 | 按下方步骤蒸馏进归宿文档 + 确保触发器命中。本次 merge 内联完成。 |
   | ④ 否决 | 任务专属(不跨分支)或不稳定 | 留在 completion-report 自然归档，不进任何全局层；若是被推翻的旧账本条目，在账本标 ~~retired~~ + 原因，不静默删。 |

   判不准 ② 还是 ③ 时默认 ③(进文档更轻、可逆；skill 占常驻触发预算，宁缺毋滥)。

   **「② 做成 skill」具体步骤(独立卡，用 skill-creator)**
   1. 【先去重，author 前必做】列现有 skill(.claude/skills/ + 插件 + 全局)，逐一比对候选：有现成 skill 已覆盖(看语义重叠不只看名字)→ 改那个，不新建；description 触发词高度重叠 → 合并或两者都收窄防互撞；确属全新流程 → 才进 2。
   2. 调 skill-creator 起草：body 要薄 —— 只串步骤 + 路由到 docs/ SoT，不复制正文(学 research-discipline 指向 RESEARCH_PROTOCOL.md)。
   3. description = 触发条件 + 该 skill 做什么；跑 skill-creator 的 eval 验触发、确认不误伤现有 skill。
   4. skill description 本就自动注入每 session → 不再往账本加触发行(否则双重)；原 origin 记进 skill 头部。

   **「③ 进 runbook/文档」具体步骤**
   1. 认领天然归宿枢纽文档：训练/评测 → docs/train_eval_sop.md；数据集怪癖 → docs/data_transformation/datasets/<src>.md 或 bugs_and_lessons.md；数据原则 → principles.md。
   2. 按毕业制蒸馏(重写成结论形态，不是 mv)：结论 + 关键证据 + origin: 链接，默认 MD。
   3. 【必做】确保有触发器能让目标分支发现这份 doc —— 三者命中其一：(a) 已被某条账本指针覆盖 → 不加新行；(b) 它是某个已被指向枢纽的叶子 → 不加新行靠链式发现；(c) 是新主题且对某类任务开工必读 → 往账本加一行指针。⚠️ (a)(b)(c) 全不命中 = 它到不了任何分支 → 不该进 runbook：要么降级① 账本，要么④ 否决。
   4. 跑 docs_tool.py lint --file <doc> + index。

   > 只有 ② 派生后续卡；①③④ 都在本次 merge 内联完成，保持 merge 步骤不膨胀。

5. Editing the snapshot auto-flips the branch to `merged` and clears the lock. Confirm the Today View with `/conductor-cc:cd-status`.
6. **Retire the merged branch (graceful; tmux pane cleanup is a no-op off-tmux).** The branch is
   now folded in, so close its orphan session/pane and clear its leftover session state. Run as ONE Bash call:

   ```bash
   B="$ARGUMENTS"
   # Keep the branch's working files (wip.md, refresh.ok, reviews/, scripts/) as the run
   # record. A merged branch is terminal — it cannot be re-entered or refreshed — so there is
   # no stale brief/wip reinjection to guard against; deleting the trail buys nothing and
   # discards the only durable account of how the work was actually done. completion-report.md
   # is the deliverable; the working trail stays on disk.
   # Gracefully retire the pane (tmux only). Same pane-by-title + claude/node guard as
   # /conductor-cc:cd-broadcast — never target a pane by index, never touch a bare shell.
   if [ -n "$TMUX" ]; then
     # Match the branch pane by title via the shared script (exact "CD-NNN" or decorated
     # "[CD-NNN]…"). NOT inline awk — slash-command $1/$2 substitution clobbers awk fields.
     line=$(bash "${CODEX_HOME:-$HOME/.codex}/skills/cd-merge/scripts/cd-tmux.sh" find-pane "$B")
     pid=${line%%|*}; cmd=${line##*|}
     if [ -z "$pid" ]; then
       echo "no pane titled $B — nothing to retire"
     elif [ "$cmd" != "claude" ] && [ "$cmd" != "node" ] && [ "$cmd" != "codex" ]; then
       echo "pane $pid ($B) runs '$cmd', not a claude session — leaving it (no kill)"
     else
       # Graceful: let the session close itself first; do NOT hard-kill mid-turn and lose state.
       tmux send-keys -t "$pid" "/exit"; sleep 0.3; tmux send-keys -t "$pid" Enter
       for i in 1 2 3 4 5 6; do          # wait up to ~6s for claude to drop back to a shell
         sleep 1
         c=$(tmux display-message -p -t "$pid" '#{pane_current_command}' 2>/dev/null) || { pid=""; break; }
         [ "$c" = "claude" ] || [ "$c" = "node" ] || break
       done
       [ -n "$pid" ] && tmux kill-pane -t "$pid" 2>/dev/null && echo "retired pane for $B"
     fi
   fi
   ```

   Skip silently when off-tmux, the pane is gone, or it shows a bare shell (the branch already
   exited — sending keys there would run as shell commands). If claude is genuinely mid-turn it
   won't drop to a shell within the window and the pane is force-closed after ~6s — acceptable
   since the report is already merged (the transcript is persisted continuously regardless).

Explainer-sidecar reports never merge by default.
