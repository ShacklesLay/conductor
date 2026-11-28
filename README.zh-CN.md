# Conductor

[English](README.md) | [中文](README.zh-CN.md)

![Orca 原生](https://img.shields.io/badge/runtime-Orca--native-06b6d4)
![Antigravity + Codex + Claude](https://img.shields.io/badge/engines-Antigravity_%2B_Codex_%2B_Claude-8b5cf6)
![高并行分支](https://img.shields.io/badge/branches-10--20%2B_parallel-3b82f6)
![常驻秘书模式](https://img.shields.io/badge/secretary-CD--S01_patrol-10b981)
![单一源命令](https://img.shields.io/badge/commands-single_source-f97316)
![哈希绑定合并门](https://img.shields.io/badge/merge-hash--bound_gate-ef4444)

> **关于本 fork。** Conductor 起源于 [Jinghao67/conductor](https://github.com/Jinghao67/conductor)（一套工具无关的上下文隔离协议）。本仓库（[ShacklesLay/conductor](https://github.com/ShacklesLay/conductor)）现已演进为 **Conductor v2**：面向 **10–20+ 条交互式分支高并行** 与 **常驻只读秘书（`CD-S01`）统一巡检** 打造的 **Orca 原生、多引擎、跨仓联邦** 编排系统，原生支持 **Antigravity CLI（`agy`，默认）**、**Codex（`codex`）** 与 **Claude Code（`claude`）**。
>
> 上游的 `conductor.yaml` 与 Trellis 集成已被替换为纯文件 `.conductor/registry.json` + `.conductor/federation.yaml` 持久层与三端真实生命周期 Hooks。

---

## 为什么需要 Conductor v2

长周期 AI 研发与科研项目通常会遇到两类结构性瓶颈：

1. **上下文污染**：需求讨论、深挖排障、失败实验与概念补课全部堆进同一会话，主线程很快失焦。
2. **高并行协调税**：当同时推进 10–20 条分支并横跨多个子项目时，靠人眼逐个翻标签页看谁卡在 `ask_question`、谁已产盘待合并、谁撞了写权，会迅速成为瓶颈。

Conductor v2 用 **Hook 硬边界** + **Orca 原生运行时能力** 同时解决这两件事：

```mermaid
flowchart LR
  U["用户"] --> M["[CD-MAIN][master]<br/>干净控制室"]
  U --> S["[CD-S01][secretary]<br/>只读巡检 & 待拍板队列"]
  U -.-> E["[CD-E01][explainer]<br/>脏问题解释侧车"]

  M -- "/cd-branch + /cd-enter (--here)" --> B1["[CD-001] 分支 Tab"]
  M -- "--workspace / --worktree" --> B2["[CD-002] 分支 Tab"]
  M -. "federation.yaml" .-> SUB["子 Conductor<br/>well_timed/CD-019"]

  B1 -- "[DECISION_NEEDED]<br/>orca orchestration send" --> S
  B2 -- "[DECISION_NEEDED]" --> S
  SUB -- "实时 worktree ps" --> S

  B1 -- "/cd-complete → /cd-merge --batch<br/>独立验收 + approve-merge" --> M
```

---

## 核心架构

### 角色体系与硬约束（由 PreToolUse Hook 强制）

| 角色 | 稳定标题前缀 | 定位 | 写权边界（PreToolUse 强守卫） | 合并策略 |
| --- | --- | --- | --- | --- |
| **Master** | `[CD-MAIN][master] <project>` | 控制室：目标、约束、Wave 计划、分支账本、合并裁决 | 仅可写 `.conductor/`（禁止直接改业务源码与不可变归档） | 全局唯一口径 |
| **Secretary（常驻秘书）** | `[CD-S01][secretary] <project>` | 跨分支与跨仓联邦只读巡检（`cd-status --all`）、汇总 `[DECISION_NEEDED]` 待拍板队列、传达用户已批准批示 | **硬写锁**：禁止改业务代码、`bindings/` 与 master 记录（仅可写 `.conductor/branches/CD-S01/`）；Shell 命令受单源只读白名单 [`secretary_cmd_guard.py`](claude-code/scripts/secretary_cmd_guard.py) 约束；免读防火墙 | 仅协调，不合并、不代拍板 |
| **交互式分支** | `[CD-001][W1][role] <purpose>` | 有界交互工作线程，启动自动注入 `brief.md` + `ledger.md` + `wip.md` | 业务代码自由读写 + 自有 `.conductor/branches/<id>/`（禁写 master 记录、`report.approved`、`merge-record.md`） | 用户确认 → `/cd-complete` → 独立验收 → `/cd-merge` |
| **Explainer（解释侧车）** | `[CD-E01][sidecar][explainer] Dirty questions` | 长篇概念讲解、背景补课与低风险机械可验证清理 | 允许机械可验证改动；禁写 `.conductor/` master 记录 | 解释默认不合并；改动以 `/cd-notify` 回传指针 |
| **Dispatch** *(可选)* | `[CD-DISPATCH][routing] Branch planning` | 复杂多轮依赖与 Wave 调度讨论 | 仅规划 | 只向 master 返回调度决策 |

> **废除固定分支数上限**：并行度按**写权冲突域（重叠文件编辑）与算力/GPU 互斥资源**决定，不再受限于早期「最多 2 条活跃分支」。

### v2 核心特性

- **零侧边栏拥挤（`cd-enter` 默认 `--here`）**：`/cd-enter CD-NNN` 默认在**当前 Orca 工作区新开 tab**；传 `--workspace <name>` 按专题/子项目聚工作区；仅在文件重叠需要隔离时显式传 `--worktree`（自动软链 `.conductor/`）。支持 `agy`（默认）/ `codex` / `claude` 三端直接拉起。
- **100% Orca 原生信箱通信（零 PTY 灌入）**：`/cd-notify`（已合并 `/cd-broadcast`，支持单目标、逗号多目标、联邦 `<project>/CD-NNN` 与 `--all-active`）底层统一走 `orca orchestration send --type status --body-file <file> --json` —— 异步排队、零转义风险、彻底告别 `rc=7` 输入框阻塞；保留严格 **size/pointer gate**（`<=800` 字符短提醒，或仓内真实文件/commit 指针）与 `.conductor/notify-log.jsonl` 审计日志。
- **持久化联邦拓扑 + Orca 实时寻址**：在顶层仓库持久目录维护 `.conductor/federation.yaml`（向上自动发现，绝不落易失 `~/`）；发消息与巡检直接实时查询 `orca worktree ps --json`，按 `(worktreePath 归属 .conductor, 行首 [CD-NNN] 前缀)` 寻址（title 优先于 `conversationName`），原生支持 `well_timed/CD-019`、`releases/CD-001`、`../models/CD-007`，根治 `rc=3`。
- **Orca 实时驱动的全局状态（`cd-status --all`）**：直接合并 `orca worktree ps --json` + `.conductor/registry.json` + `.conductor/federation.yaml`，一秒输出各分支的 `working`/`done`/`offline`/`orphaned`、持续时长、当前工具调用与单 agent 隔离 `preview`（无需逼分支手写易过期的 `wip.md` YAML 状态头）。
- **`[DECISION_NEEDED]` 主动上报**：分支在后台 tab 遇到需用户拍板的阻滞时，通过 `cd-tmux.sh escalate` 以原生 `--type escalation` 按 `本地 CD-S01 → 联邦 CD-S01 → CD-MAIN` 活体回退链上报精简摘要（问题 + 推荐选项 + 影响面），由秘书聚合成统一决策队列。
- **批量合并与防篡改合并门（`/cd-merge --batch`）**：
  - 支持 `--batch CD-AAA CD-BBB` / `--all-ready` 批量合并，及 `--light`（常规卡 Standard 级）/ `--deep`（框架/基建/公共数据/门禁卡 Deep 级）分层核验。
  - 无锁机械预检（`merge_preflight.py`）先于 `.merge-lock` 运行；独立验收通过后在持锁状态下执行 `registry.py approve-merge <dir> <id> <sha256>` 写入哈希绑定 `report.approved`，`finalize-merge` 再次校验摘要后再落盘不可变归档（`.conductor/snapshots/merges/`），彻底杜绝分支自批与 verify→lock TOCTOU。
  - `retire-branch [--prune-merged]` 无 PTY 注入、仅关闭对应 pane leaf（不误杀同 tab 其他 split），并清理失效 `orca-panes.json` 与 `bindings/`。

---

## 快速安装

### 1. Antigravity CLI（`agy`，默认主力引擎）

```bash
bash scripts/install-agy.sh
```

将全部 14 个 skills（`conductor` + 13 个 `cd-*`，含 `cd-secretary`）安装到 `${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/`，自动建立 `scripts -> claude-code/scripts` 软链，并无损合并 `.conductor` hooks 到 `hooks.json`（完整保留 `orca-status` 等已有配置）。详见 [`antigravity/README.md`](antigravity/README.md)。

### 2. Codex CLI（`codex`）

```bash
bash scripts/install.sh              # 安装并用 quick_validate.py 校验全部 14 个 skills 到 $CODEX_HOME/skills
bash scripts/install-codex-hooks.sh  # 幂等合并 hooks 到 $CODEX_HOME/hooks.json
```

Codex 后端切换（`chatgpt` | `api`）与注意事项见 [`codex/README.md`](codex/README.md)。

### 3. Claude Code（`claude`）

`claude-code/` 为目录源插件：

```bash
claude plugin validate ./claude-code
claude --plugin-dir ./claude-code
```

> **提示**：Claude Code 的 hooks 从 `<config>/plugins/cache/...` 加载，修改 hook 后需同步/软链缓存目录，详见 [`docs/AI_INSTALL.zh.md`](docs/AI_INSTALL.zh.md)。

---

## 命令速查

所有 `cd-*` 命令均以 `commands-src/` 为唯一源，由 `./sync-commands.sh` 自动同步生成 Antigravity / Codex / Claude 三端产物。

| 命令 | 角色 | 用途 |
| --- | --- | --- |
| `/cd-init [project]` | Master | 初始化 `.conductor/` 并将当前会话绑定为 `[CD-MAIN][master]` |
| `/cd-branch "<title>" [--role r] [--wave n]` | Master | 加锁分配 `CD-NNN`、冲突检查、建卡写 `brief.md`（或 `--adopt <inbox-file>` 收编提案） |
| `/cd-enter <id> [agy\|codex\|claude] [--here\|--workspace NAME\|--worktree]` | Master | 聚焦已有 tab 或新建 Orca tab（默认 `--here` 当前工作区） |
| `/cd-secretary [agy\|codex\|claude]` | Master | 打开或聚焦固定常驻秘书 `[CD-S01][secretary]` |
| `/cd-explainer [agy\|codex\|claude]` | Master | 打开或聚焦固定脏问题解释侧车 `[CD-E01][sidecar][explainer]` |
| `/cd-status [--all] [--json] [--unlock\|--lock]` | 任意 / 秘书 | Orca 实时信号驱动的 Today View（`--all` 跨 `federation.yaml` 全局巡检） |
| `/cd-notify <target[,t2]\|--all-active> "<msg>" [--path p] [--ref h] [--decision]` | 任意 | 统一 Orca 信箱通知/广播（含 size/pointer gate 与 `notify-log.jsonl` 审计） |
| `/cd-broadcast` | Master | `/cd-notify --all-active` 兼容别名 |
| `/cd-bind <id\|secretary>` | Branch | 手动绑定会话、强制 `[CD-NNN]` 标题前缀并恢复 `brief + ledger + wip` |
| `/cd-propose [title]` | Unbound | Flow B（先讨论后建卡）：写 `.conductor/inbox/` 提案并通知 master |
| `/cd-refresh <id>` | Master | 落盘 `ledger.md` + 精炼 `wip.md` → 关闭旧 tab → 干净上下文重开 |
| `/cd-complete` | Branch | 用户确认完成后写 `completion-report.md` 并执行 `mark-report-ready` |
| `/cd-merge <id\|--batch ...> [--light\|--deep]` | Master | 预检 → 独立验收 → `approve-merge` → 裁决决策/不变量 → 不可变归档 → 自动关 tab |

### 跨子 Conductor 联邦配置（`.conductor/federation.yaml`）

在顶层仓库持久目录创建 `.conductor/federation.yaml`（随仓库或共享盘持久化，勿放 `~/`）：

```yaml
root_alias: main
projects:
  main: .
  well_timed: well_timed
  releases: releases
  models: ../models
```

各子 Conductor 会自动向上发现该拓扑文件，开箱支持 `cd-status --all`、`cd-notify well_timed/CD-019 "..."` 以及任意子项目分支向全局唯一 `CD-S01` 秘书上报 `[DECISION_NEEDED]`。

---

## 仓库结构

```text
.
├── commands-src/                 # ⭐ 全部 13 个 cd-* 命令的唯一源模板
├── sync-commands.sh              # 生成器（含 --check 门禁）→ claude / codex / antigravity
├── claude-code/
│   ├── scripts/                  # 引擎中立核心脚本：
│   │   ├── cd-orca.py            #   Orca 运行时、federation.yaml、实时 status、信箱、退场清理
│   │   ├── registry.py           #   原子 alloc-index、begin/approve/abort/finalize-merge
│   │   ├── merge_preflight.py    #   无锁机械预检器
│   │   ├── secretary_cmd_guard.py#   CD-S01 单源只读 Shell 命令守卫
│   │   ├── branch-context.sh     #   分支上下文唯一源（含 [DECISION_NEEDED] 纪律）
│   │   ├── secretary-context.sh  #   常驻秘书（CD-S01）宪章唯一源
│   │   ├── explainer-context.sh  #   解释侧车（CD-E01）宪章唯一源
│   │   └── cd-tmux.sh            #   统一命令路由（Orca 优先 + tmux 离线兜底）
│   ├── agents/cd-merge-verify.md # 独立对抗验收子代理规范
│   ├── commands/                 # 自动生成的 Claude 斜杠命令
│   └── hooks/                    # Claude Code 生命周期 hooks
├── antigravity/                  # Antigravity CLI (agy) hooks + 自动生成 skills
├── codex/                        # Codex CLI hooks（session-start / mergegate / sync / stop）
├── skills/                       # Codex skills：conductor 协议 + 自动生成 cd-*
├── scripts/                      # 安装脚本：install-agy.sh / install.sh / install-codex-hooks.sh
├── tests/                        # 16 套回归与端到端测试（hooks / Orca / merge / notify）
└── docs/                         # 毕业制文档体系（DESIGN / AI_INSTALL / legacy-tmux / docs_tool.py）
```

---

## 开发与自检

修改 `commands-src/` 或脚本/hook 后执行：

```bash
bash ./sync-commands.sh
bash ./sync-commands.sh --check
python3 docs/docs_tool.py lint
for t in tests/test-*.sh; do bash "$t"; done
for t in tests/test-*.py; do python3 "$t"; done
```

## 文档索引

- [`docs/DESIGN.zh.md`](docs/DESIGN.zh.md) —— 架构设计、`.conductor/` 状态机、Wave 与多引擎模型。
- [`docs/AI_INSTALL.zh.md`](docs/AI_INSTALL.zh.md) —— 完整安装指南（含 Claude plugin cache 说明）。
- [`docs/legacy-tmux.md`](docs/legacy-tmux.md) —— 无 Orca 环境下的 tmux 兜底说明（归档参考）。
- [`commands-src/README.md`](commands-src/README.md) —— 单源命令维护 SOP。
- [`antigravity/README.md`](antigravity/README.md) · [`codex/README.md`](codex/README.md) —— 各引擎 hook 适配说明。
- [`docs/README.md`](docs/README.md) —— 毕业制文档治理（`docs_tool.py`）。

## License

基于 [Jinghao67/conductor](https://github.com/Jinghao67/conductor) 的 OpenMOSS 内部工作 fork，遵循 **MIT** 许可（见 [`LICENSE`](LICENSE)）。
