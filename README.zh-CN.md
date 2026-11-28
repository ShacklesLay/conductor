# Conductor

[English](README.md) | [中文](README.zh-CN.md)

![干净主干](https://img.shields.io/badge/master-clean-2ea44f)
![脏解释分支](https://img.shields.io/badge/dirty_sidecar-welcome-f9c74f)
![可交互分支](https://img.shields.io/badge/branches-interactive-3b82f6)
![Orca tabs + tmux](https://img.shields.io/badge/runtime-Orca_%2B_tmux-06b6d4)
![单一源](https://img.shields.io/badge/commands-single_source-f97316)
![显式合并](https://img.shields.io/badge/merge-explicit_only-ef4444)
![Antigravity + Codex + Claude](https://img.shields.io/badge/engines-Antigravity_%2B_Codex_%2B_Claude-8b5cf6)

> **这是一个 fork。** Conductor 最初是 [Jinghao67/conductor](https://github.com/Jinghao67/conductor)
> —— 一个工具无关的、让长周期 AI 项目保持理智的*协议*。本仓库
> ([ShacklesLay/conductor](https://github.com/ShacklesLay/conductor)) 已在其上大幅分化:如今它是一个
> **多引擎、单一源、Orca 优先（兼容 tmux 回退）**的编排系统,主支持 **Antigravity CLI（`agy`，默认）**、
> **Codex（`codex`）** 及 Claude Code 会话。如果你带着上游 README 的印象（以为有 Trellis 集成和 `conductor.yaml`
> registry），请注意本 fork **把这两者都替换掉了**。见 [本 fork 改了什么](#本-fork-改了什么)。

Conductor 是一个用于长周期 AI 工作的**上下文卫生 + 交互式分支编排**层。它让一个 **master session** 保持
干净 —— 只保留目标、约束、分支 registry、决策和已批准摘要 —— 而把混乱的活(探索、实现、调研、审阅、学习)
拆到一个个你能真正进入、能纠偏的**交互式分支 session**。分支内容只有经过 **completion report** 和
**用户批准的合并**,才回到 master。

把一个长项目想象成一支乐队。你和 master session 站在指挥台前,手里只有总谱。每个分支在自己的 tmux pane
里演奏自己的声部;一个刻意预留的**脏解释 sidecar** 吸收那些本会污染 master 的追问和试错;只有真正值得留下的
片段,才会被写回总谱。

## 为什么叫 Conductor

很多 AI 工作流不是输在模型能力,而是输在上下文混杂 —— 所有东西都塞进一个会话:需求访谈、探索分支、实现细节、
失败尝试、长篇解释、review 记录、最终过程文档。主线程一旦被污染,你就再也看不清项目本身了。

Conductor 给这些各自预留了位置,并用 harness hook **强制**边界(而不是只靠模型自觉遵守文字规则)。

## 本 fork 改了什么

相对上游,本 fork 不是表层补丁 —— 协调基座和引擎故事都不一样了:

| 方面 | 上游 | 本 fork |
| --- | --- | --- |
| **持久层 / registry** | `conductor.yaml` + 可选 Trellis `task.json.meta.conductor` | 单一机器可读 `.conductor/registry.json`,由 [`registry.py`](claude-code/scripts/registry.py) 渲染成人类可读 `branch-map.md`。无 `conductor.yaml`、不绑 Trellis。 |
| **Trellis** | 一等公民集成(父子任务、`implement.jsonl`/`check.jsonl`) | **弃用。** Trellis 被当成外部 task-runner;master 的 `PreToolUse` guard 主动拒绝在 master session 里跑 `trellis`/`task.py`,并把活路由到分支。 |
| **分支** | 概念上的「用户可进入 session」 | 真实的 **Orca 终端标签页**（默认 `--here` 在当前工作区开新 tab，由 [`cd-orca.py`](claude-code/scripts/cd-orca.py) 驱动；`--workspace <name>` 按专题聚合，`--worktree` 按需代码隔离并软链 `.conductor/`）。跨分支通信统一走 `orca orchestration send` 原生信箱，支持持久化 `.conductor/federation.yaml` 与实时 `cd-status --all`。离线 tmux 兜底说明见 [`docs/legacy-tmux.md`](docs/legacy-tmux.md)。 |
| **引擎** | Claude Code adapter *或* Codex skill,各自独立驱动 | **一个 master,混合引擎。** 单个 master 同时编排 **Antigravity CLI（`agy`，默认）** 与 **Codex（`codex`）**（及 Claude Code）；registry 带 `engine` 字段；所有引擎共用一份 branch-context 源。见 [`antigravity/README.md`](antigravity/README.md) 与 [`codex/README.md`](codex/README.md)。 |
| **命令** | 两套手维护、会漂移的命令 | **单一源。** `commands-src/cd-<x>.{body.md,meta.yaml}` → [`sync-commands.sh`](sync-commands.sh) 同时生成 Claude 斜杠命令、Codex skill 与 Antigravity skill（`antigravity/skills/`）。生成物带 `AUTO-GENERATED … DO NOT EDIT` 头。见 [`commands-src/README.md`](commands-src/README.md)。 |
| **强制** | 协议规则是文字 | live hook + 引擎无关生命周期核心:`SessionStart` 注入并校验分支身份;`PostToolUse` 对齐 completion report;`registry.py` 原子 begin/abort/finalize merge;`PreToolUse` 保护 master records 和不可变归档。 |
| **文档治理** | 一份 README + 一份 review checklist | 「毕业制」文档体系(`docs/`):单一 source-of-truth 树 + category + 带日期快照 + `docs_tool.py` linter。见 [`docs/README.md`](docs/README.md)。 |

**协议**(干净 master、交互式分支、脏解释、依赖感知 wave、显式合并门)承自上游,依然成立;底下的**机器**被重建了。

## 心智模型

| 部件 | 保存什么 | 为什么 |
| --- | --- | --- |
| **干净 master**(`[CD-MAIN][master]`) | 目标、约束、分支 registry、已确认决策、风险、已批准摘要。 | 随时能回到全局视图,不被执行噪声淹没。这里的宽泛/外部读取被防火墙拦住 —— 交给分支或 research 子 agent。 |
| **常驻秘书**(`[CD-S01][secretary]`) | 跨分支/联邦只读巡检（`cd-status --all`）、汇总 `[DECISION_NEEDED]` 待拍板队列、传达已批准批示。 | 支撑 10–20 条高并行分支而不污染 master；免读防火墙，PreToolUse hook 硬锁无业务代码与 master 记录写权。 |
| **交互式分支**(`[CD-001][W1][role]`) | 一个有界任务,默认在当前 Orca 工作区新开 tab,带 brief 启动。 | 你能进入、追问、纠偏每个分支 —— 并行度按写权/资源冲突域决定，不再设固定条数上限。 |
| **脏解释**(`[CD-E01][sidecar]`) | 长篇解释、背景补课、「我这里没懂」的问题。 | 放心学习,不污染 master。它可按需跨 session 读取,但不具决策效力、默认不合并。 |
| **调度**(`[CD-DISPATCH][routing]`,可选) | 「要不要开 session?并行还是串行?下一波做什么?」 | 把 session-planning 元讨论挡在 master 之外。 |
| **Wave plan** | 哪些分支现在能跑 vs 必须等前置。 | 任务按正确顺序推进,不假装所有分支都能并行。 |
| **合并门** | 分支只经独立验证的 completion report 和不可变短归档回归。 | active snapshot 保持精简,闭环历史耐久保存但不注入每个 session。 |

## 仓库结构

```text
.
├── README.md / README.zh-CN.md      # 本文件(英文权威)+ 中文镜像
├── commands-src/                    # ⭐ 每个 cd-* 命令的单一源
│   ├── cd-<x>.body.md               #   引擎中立的指令
│   ├── cd-<x>.meta.yaml             #   frontmatter + 每引擎前导 + 路径替换
│   └── README.md                    #   单源 SOP(改任何命令前先读)
├── sync-commands.sh                 # 生成器:commands-src/ → claude 命令 + codex skill
├── claude-code/                     # Claude Code adapter(directory-source plugin,live-load)
│   ├── .claude-plugin/plugin.json
│   ├── commands/cd-*.md             #   由 commands-src/ 自动生成 —— 禁手改
│   ├── hooks/hooks.json
│   ├── scripts/                     #   唯一的脚本之家(registry.py、cd-tmux.sh、
│   │                                #   session-start.sh、branch-context.sh、*-nudge.sh、guards)
│   └── skills/conductor-cc/         #   conductor-cc 协议 skill + 参考模板
├── antigravity/                     # Antigravity CLI (agy) 引擎 adapter（默认引擎 + Orca tabs）
│   ├── README.md                    #   安装 + hooks 说明
│   ├── lib-agy.sh                   #   非阻塞 camelCase JSON stdin 解析 + 角色判定
│   ├── session-start.sh             #   agy SessionStart hook (injectSteps)
│   ├── pretooluse-guard.sh          #   agy PreToolUse 防火墙（放行 ask / 拦截 deny）
│   ├── posttooluse-sync.sh          #   agy PostToolUse 状态同步 + report_ready
│   ├── stop-wip-nudge.sh            #   agy Stop hook → wip checkpoint 提醒
│   └── skills/                      #   Antigravity skills: conductor + cd-*（自动生成）
├── codex/                           # Codex 引擎 adapter（次要引擎）
│   ├── README.md                    #   安装 + 实测坑 + merge 生命周期
│   ├── session-start.sh             #   codex SessionStart hook → 注入分支 context
│   ├── stop-wip-nudge.sh            #   codex Stop hook → wip checkpoint 提醒
│   ├── pretooluse-mergegate.sh      #   codex 不可变 merge 归档 guard
│   └── posttooluse-sync.sh          #   completion report → report_ready
├── skills/                          # Codex skills:conductor(协议)+ cd-*(自动生成)
│   └── cd-*/ , conductor/
├── scripts/
│   ├── install.sh                   # 把 codex skill 装进 $CODEX_HOME/skills
│   ├── install-codex-hooks.sh       # 幂等追加 Conductor hooks 到 $CODEX_HOME/hooks.json
│   └── install-agy.sh               # 安装 agy skills 并无损合并 conductor 到 ~/.gemini/config/hooks.json
└── docs/                            # 毕业制文档体系(设计、安装、清单、工具)
    ├── DESIGN.zh.md                 #   架构 + 真实 .conductor/ 模型
    ├── AI_INSTALL.zh.md             #   把安装交给 AI 的指南
    ├── REVIEW_CHECKLIST.zh.md
    └── README.md / INDEX.md / docs_tool.py
```

**运行态状态**(registry、brief、wip/ledger、completion report)不在本仓库,而在每个消费项目自己的
`.conductor/` 目录里,由 `/conductor-cc:cd-init` 创建。

## 安装

完整、可复现的步骤(含那个会静默让 hook 失效的 plugin-cache 坑)在
**[`docs/AI_INSTALL.zh.md`](docs/AI_INSTALL.zh.md)**。速览:

### Claude Code(主路径)

`conductor-cc` 是 **directory-source plugin**:Claude Code 从 `claude-code/commands/` live-load 斜杠命令,
所以命令层没有逐条安装步骤。

```bash
claude plugin validate ./claude-code
claude --plugin-dir ./claude-code
```

然后在项目里运行 `/conductor-cc:cd-init`,把当前 Claude Code session 设为 Conductor master。

> ⚠ **hook 从 install cache 加载,不从源加载。** 改 `claude-code/scripts/` 或 `claude-code/hooks/` 下的
> hook,**不会**生效,除非同步进 plugin cache(`<config>/plugins/cache/…/conductor-cc/<ver>/`)。命令从源
> live-render;hook 不会。[`docs/AI_INSTALL.zh.md`](docs/AI_INSTALL.zh.md) 给出正确接线(以及把 cache
> symlink 到源的根治法)。

### Codex skills

Codex 从机器级根目录发现 skill,所以 Codex 侧需要一步安装:

```bash
bash scripts/install.sh    # 把 `conductor` + 全部 cd-* skill 装进 $CODEX_HOME/skills
```

然后开一个**新的** Codex session(skill 在 session 启动时编目),用 `$conductor` 协议 skill 驱动,或用单个
`$cd-*` 命令。

### Codex 分支适配器(多引擎分支)

上面两步是让 agent *驱动* Conductor。这一节不一样:它让**一个 codex 驱动的 pane 作为分支**跑在 master 之下,
于是一个 master 能同时编排 Claude Code 和 Codex 两种分支。这是一次性的机器级 hook 安装(codex 从 codex home
读 hook,不从 repo 读)。步骤 + 实测坑见 **[`codex/README.md`](codex/README.md)**。装好后:

```text
/conductor-cc:cd-enter <branch-id> codex
```

`cd-enter` 起 codex pane 前会检查 `SessionStart` 和 `PostToolUse` 两个必需 hook,任一缺失都会警告。

## 核心协议

Conductor 遵守几条硬规则(引擎中立 —— 在 harness 允许处由 hook 强制):

1. master session 只保存全局上下文。
2. Conductor 先创建可见 branch card,再打开真实 session。
3. 每个 session 必须有稳定标题、Purpose Card、预期产物和 return condition。
4. branch session 是交互式线程(真实 tmux pane),不是一次性后台 agent。
5. 分支只接收 brief、已批准摘要、显式文件引用,以及该分支线程里的用户消息。
6. 分支不能默认全部并行;Conductor 先做依赖分析和 wave plan。
7. dispatch session 专门处理 session-planning 争论,只把最终调度决策回传 master。
8. completion report 只有在用户确认分支完成后才生成。
9. 每条 Proposed Global Decision 都显式标 `accepted/rejected/deferred/needs_user`;默认由用户确认,
   只有项目 conventions 明文授权时 master 才可代收低风险决定。
10. explainer 分支默认不合并,即使它可以按需读取所有 session 的相关上下文。
11. `master-snapshot.md` 只保留活态约束与未决项;闭环 merge record 按 branch id 不可变归档到
    `.conductor/snapshots/merges/`。

## Session 命名

Conductor 用稳定标题让 thread 列表保持可导航:

```text
[CD-MAIN][master] Project control room
[CD-DISPATCH][routing] Branch planning
[CD-E01][sidecar][explainer] Dirty questions
[CD-001][W1][task] First confirmed branch
```

不要把会变的状态(`active`、`done`、`blocked`)写进标题 —— 状态放在 branch map 和 Today View。把 `task` /
`First confirmed branch` 替换成 branch card 里的真实角色和目的。后续分支如
`[CD-002][W1][review] Risk check` 先作为 planned card,而非一开始就开 session;card 经用户确认后才变 session。

## 文档

- [`docs/DESIGN.zh.md`](docs/DESIGN.zh.md) —— 架构、真实 `.conductor/` 模型、状态机、wave、多引擎。
- [`docs/AI_INSTALL.zh.md`](docs/AI_INSTALL.zh.md) —— 安装(交给 AI 或自己装),含 plugin-cache 坑。
- [`commands-src/README.md`](commands-src/README.md) —— 怎么改命令(单源 SOP)。
- [`codex/README.md`](codex/README.md) —— Codex 引擎 adapter 及其实测坑。
- [`docs/README.md`](docs/README.md) —— 毕业制文档治理体系。

## Fork 状态与 license

这是 OpenMOSS 内部用来编排长周期研究项目的工作 fork,基于
[Jinghao67/conductor](https://github.com/Jinghao67/conductor)。采用 **MIT** 许可(见 [`LICENSE`](LICENSE)),
与上游一致:保留原作者的版权声明,本 fork 的改动部分在同一 MIT 条款下追加。
