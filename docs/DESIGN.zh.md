# Conductor 设计说明

`conductor` 是一个 context isolation + branch registry 系统。它在复杂工作流里保持主 session 干净,
同时把容易污染上下文的探索、实现、调研、审阅、解释拆到用户可进入的交互式分支 session。

它不是 task executor,也不是后台 subagent 管理器。它是**分支治理层**:决定信息应该留在主干、进入交互分支、
进入 explainer sidecar,还是进入合并流程。

> **本 fork 与上游的关系。** 上游 [Jinghao67/conductor](https://github.com/Jinghao67/conductor) 把持久层
> 建在 `conductor.yaml` + Trellis 之上。本 fork **换掉了整个持久基座**:registry 是 `.conductor/registry.json`,
> Trellis 被当外部 task-runner 挡在 master 之外,分支是真实 tmux pane,并且一个 master 能同时驱动 Claude Code
> 和 Codex 两种引擎。下面描述的是**本 fork 的真实模型**。总览见 [`../README.md`](../README.md) 的
> 「本 fork 改了什么」。

## 核心定位

- 主 session 保存全局视图:目标、约束、分支图、全局决策、已批准摘要、风险、下一步。
- 先创建可见 branch card,再创建真实 session;每个 session 必须有稳定 ID、稳定标题、Purpose Card、预期产物
  和 return condition。
- session 标题必须能在 thread 列表里直接识别用途,例如 `[CD-001][W1][design] API contract`;不要把
  `active/done/blocked` 这种会变化的状态写进标题。
- 当「是否开 session、并行还是串行、wave 怎么排」的讨论超过几轮时,使用固定的
  `[CD-DISPATCH][routing] Branch planning`,只把最终调度决策回传主 session。
- 子分支是用户可进入、可继续对话的**真实 tmux pane**(Claude Code 或 Codex),不是一次性后台 worker。
- 子分支只继承 `branch brief`,不继承主 session 原始历史。
- 子分支完成后,只有用户确认完成才生成 `completion report`。
- 主 session 只有在用户明确选择并入后,才读取 completion report 并压缩合并。
- explainer 是学习和解释污染区,默认不并入主 session;它可以按需读取所有 session 的相关上下文来回答问题,
  但其输出不具备全局决策效力。
- 打开分支前必须先做依赖分析,区分当前可并行 wave、后续依赖 wave 和需要 gate 的任务。

## `.conductor/` — 真实持久层

每个消费项目根下有一个 `.conductor/` 目录,由 `/conductor-cc:cd-init` 创建。**协调基座是文件系统本身**,
不是任何 agent runtime —— 这正是同一个 master 能驱动混合引擎、以及任何崩溃/限流都能近乎零成本恢复的原因。

```text
.conductor/
├── registry.json         # ⭐ 机器可读 SoT:master / waves / branches / snapshots
├── branch-map.md         # 从 registry.json 渲染的人类可读视图(registry.py,勿手改)
├── master-snapshot.md    # 主 session 的当前快照(目标/约束/决策/Today View)
├── conventions.md        # 项目收口约定(毕业 checklist 等)
├── bindings/<session>.json  # session-id → branch-id 绑定(哪个会话是哪个分支)
├── branches/<CD-NNN>/
│   ├── brief.md              # 分支唯一输入(Purpose Card + Allowed context)
│   ├── wip.md                # 易失控制态快照(当前步/假设/下一步)
│   ├── ledger.md             # append-only 证据(测得的结果/决策/死路,永不删)
│   ├── completion-report.md  # 用户确认完成后才生成
│   └── reviews/              # mid-task 审阅产物(收口时蒸馏毕业进项目 docs/)
└── snapshots/            # 关键事件后的短快照历史
```

`registry.json` 顶层 key:`schema_version` / `project` / `master` / `waves` / `branches` / `snapshots`。

- `master`:`{snapshot_id, current_wave, active_interactive_branch_limit}`。
- `branches`:`{ "CD-001": {title, type, role, status, execution_wave, depends_on, unblocks, stale, …} }`。
- `waves`:`[{wave, branches, prerequisites, gate}]`。

模型(agent)按命令指令**写 registry.json 内容**(加分支、改状态);`registry.py` 负责两件事:
`render-branch-map`(从 registry.json 重渲 `branch-map.md`)和 `validate`(status 合法性 + JSON 形状校验)。
斜杠命令不依赖 `registry.py`,只有 hook 依赖它(hook 有 `${CLAUDE_PLUGIN_ROOT}`)。

**Trellis 边界。** 本 fork 不用 Trellis 做持久层。Trellis / `task.py` 被视为**执行工作**的外部 task-runner,
`pretooluse-guard.sh` 会拒绝它们在 master session 里运行,并提示把活路由到分支。因此上游的
`task.json.meta.conductor` / `implement.jsonl` / `check.jsonl` / `conductor.yaml` 在本 fork **不适用**。

## 状态机

| 状态 | 含义 | 下一步 |
| --- | --- | --- |
| `planned` | 主 session 建议创建,用户尚未确认 | create brief / cancel |
| `brief_ready` | brief 已生成,thread 尚未创建 | create thread / revise brief |
| `active` | 用户可进入交互 | block / suggest completion |
| `blocked` | 等待主干决策、用户输入、外部输入或其他分支 | unblock / cancel |
| `completion_suggested` | 分支认为可以完成,等待用户确认 | confirm / continue |
| `report_ready` | 用户确认完成,completion report 已生成 | request merge / archive |
| `merge_pending` | 主 session 等待用户决定是否并入 | merge / reject / defer |
| `merged` | 主 session 已写入批准后的压缩记录 | archive |
| `rejected` | 用户选择不并入 | archive |
| `archived` | 不再活跃展示 | reopen |

状态是 `registry.py validate` 强制的合法集合。默认 active interactive branch 上限来自
`master.active_interactive_branch_limit`(未设则由用户注意力自然约束)。固定 explainer sidecar 和可选
dispatch session 不计入该上限。

## Session 命名与调度室

固定命名格式:

```text
[CD-MAIN][master] Project control room
[CD-DISPATCH][routing] Branch planning
[CD-E01][sidecar][explainer] Dirty questions
[CD-001][W1][design] API contract
[CD-002][W1][review] Risk check
[CD-003][W2][implement] Prototype implementation
```

`CD-DISPATCH` 默认不开;当候选分支超过 3 个、依赖顺序不清楚、或者分支规划讨论超过 2-3 轮时再打开。它只讨论
是否开 session、哪些并行/串行、每个 session 的 purpose/output/return condition,不做实现、调研、review 或
长篇解释。

## 依赖分析与 Wave Plan

Conductor 不应默认所有子分支都能并行。创建 thread 前,必须先判断:

- 哪些分支能基于当前 master snapshot 同时开始
- 哪些分支必须等待前置分支的产物、决策或 completion report
- 哪些节点是 gate,例如用户确认、review、merge 或全局决策
- 哪些是 optional,不在关键路径上
- explainer 是否只是 sidecar,还是被用户明确设为 blocking

推荐用 wave 表达执行顺序(直接落 `registry.json` 的 `waves[]`,`branch-map.md` 自动重渲):

| Wave | 分支 | 前置条件 | 解锁下一波的 gate |
| --- | --- | --- | --- |
| 0 | master decisions | none | scope confirmed |
| 1 | 可立即并行的分支 | current snapshot | completion reports reviewed |
| 2 | 依赖 Wave 1 的分支 | Wave 1 outputs | merge or user decision |

只有当前 wave 的分支默认进入 active。后续分支先保持 `planned`,如果用户提前启动,则标记为 `blocked` 并说明
缺少哪个前置条件。

## 多引擎(Claude Code + Codex)

一个 master 可同时编排 Claude Code 和 Codex 两种分支 pane。之所以能这样,是因为 kernel 本身引擎无关:所有
耐久状态都是纯文件,协调基座是文件系统。唯一的引擎耦合在**投递**——把 brief 送进新 session。

- 命令**单一源**:`commands-src/cd-<x>.{body.md,meta.yaml}` → `sync-commands.sh` 同时生成 Claude 斜杠命令
  和 Codex skill,两引擎不会漂移。改命令的 SOP 见 [`../commands-src/README.md`](../commands-src/README.md)。
- context 投递**单一源**:两引擎的 SessionStart hook 都调用同一份 `claude-code/scripts/branch-context.sh`;
  Codex 侧只用 codex 的 SessionStart 信封包一层。
- `registry.json` 的分支带 `engine` 字段;`cd-enter <branch-id> codex` 起 codex pane。
- Codex 适配的三个实测坑(hook trust 静默失败 / 双 codex home / pane title 被覆盖)+ 合并门 + Stop nudge,
  详 [`../codex/README.md`](../codex/README.md)。

## Hook 与 plugin-cache(关键坑)

协议不只靠文字,由 harness hook 强制:

- `SessionStart` → 注入 branch brief + 跨分支 `INVARIANTS.md`(分支侧)或 master charter(master 侧)。
- `Stop` → `wip-nudge`:当未 checkpoint 的 transcript 尾部动作过多时,提醒趁 cache 热落盘 `wip.md`。
- `PreToolUse` → master 防火墙(挡宽泛/外部读、挡 `trellis`/`task.py`)+ 合并门(merge-lock 未解、report
  未 approve 时拒绝改 master-snapshot)。

> ⚠ **命令 live、hook 不 live。** Claude Code 从 marketplace 源 live-render 命令 `.md`(改源即生效),但
> **hook 经 `${CLAUDE_PLUGIN_ROOT}` 从 install cache 加载**(`<config>/plugins/cache/…/conductor-cc/<ver>/`,
> 是真副本、可能 stale)。改任何 hook 后必须同步进 cache(或把 cache 的 `scripts/`+`hooks/` symlink 到源),
> 否则对 Claude 会话**静默无效**;且注意依赖(只同步 `session-start.sh` 而漏 `branch-context.sh` 会破坏
> brief 注入)。Codex hook 在 `$CODEX_HOME/hooks.json` 用绝对源路径,故 Codex 侧是 live。安装接线见
> [`AI_INSTALL.zh.md`](AI_INSTALL.zh.md)。

## Snapshot / Staleness

主 session 应在关键事件后生成短快照:创建分支、完成分支、合并分支、归档分支、确认全局决策。每个 branch brief
记录 `based_on_snapshot_id` 和 `brief_version`。如果主干目标、验收标准或关键约束变化,active 分支的
`stale` 标记应置位(`branch-map.md` 的 Today View 会显示 `[STALE]`),并询问用户是否刷新 brief。

## 全局决策

分支里产生的、影响其他分支/架构/scope/命名/目标的决策,必须在 completion report 里记为 **Proposed Global
Decision**;主 session 确认前不具约束力。
