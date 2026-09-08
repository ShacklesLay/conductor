> **REFERENCE** · status: **active SoT** · origin: Conductor repository

# 安装指南

从零把这个 conductor fork 装起来跑通。面向没见过本仓库的人:每一步可照抄、可复现。

> **装的是本 fork,不是上游。** 仓库地址:https://github.com/ShacklesLay/conductor
> (fork 自 https://github.com/Jinghao67/conductor,但持久层、引擎、命令生成方式都已重建 ——
> 见 [`../README.md`](../README.md) 的「本 fork 改了什么」)。

## 0. 组成与前置

一次安装可能涉及两个引擎、两处位置:

| 装什么 | 给谁 | 装到哪 | 需要 |
|---|---|---|---|
| `conductor-cc` plugin | Claude Code | 项目级或用户级 marketplace/plugin-dir | Claude Code |
| codex skills(`conductor` + `cd-*`) | Codex | `$CODEX_HOME/skills/` | Codex CLI |
| codex 分支 adapter hook | 让 codex pane 当分支 | `$CODEX_HOME/hooks.json` | Codex + tmux + jq |

前置工具:`git`、`tmux`(交互式分支跑在 tmux pane 里)、`jq`(codex hook 接线用)、`python3`(registry 渲染/校验)。
先把仓库 clone 到本地(下称 `$REPO`):

```bash
git clone https://github.com/ShacklesLay/conductor.git
cd conductor            # 这就是 $REPO(repo root,不是 claude-code/ 子目录)
```

## 1. Claude Code plugin(主路径)

`conductor-cc` 是 **directory-source plugin**:命令 `.md` 由 Claude Code 从源 **live-render**,所以命令层没有
逐条安装。有两种装法。

### 1a. 开发/试用:`--plugin-dir`

```bash
claude plugin validate ./claude-code     # 校验 manifest
claude --plugin-dir ./claude-code        # 本次会话加载 conductor-cc
```

### 1b. 常驻:marketplace 安装

仓库根的 `.claude-plugin/marketplace.json` 定义了本地 marketplace `conductor-local`(内含插件
`conductor-cc`,source `./claude-code`)。在 Claude Code 里:

```text
/plugin marketplace add /absolute/path/to/conductor        # 指向 $REPO
/plugin install conductor-cc@conductor-local
```

装好后,插件被**拷进 cache**:`<CLAUDE_CONFIG_DIR>/plugins/cache/conductor-local/conductor-cc/<ver>/`。
这一步引出下面**必须知道的坑**。

### 1c. ⚠ 关键坑:hook 从 cache 加载,不从源加载

- **命令 live**:Claude Code 从 marketplace 源 render `claude-code/commands/cd-*.md` —— 改源即生效。
- **hook 不 live**:5 个 hook(`SessionStart` / `PreToolUse` / `PostToolUse` / `Stop` / `PreCompact`)都经
  `${CLAUDE_PLUGIN_ROOT}` 解析,而 `${CLAUDE_PLUGIN_ROOT}` = 上面那个 **cache** 目录(真副本,可能 stale)。
  **改了 `claude-code/scripts/` 或 `claude-code/hooks/` 下任何文件,对 Claude 会话静默无效**,除非同步进 cache。

**正确接线(根治法):把 cache 的 `scripts/` + `hooks/` symlink 到源**,这样改源即对 hook 生效:

```bash
VER_DIR="$(ls -d "$CLAUDE_CONFIG_DIR"/plugins/cache/conductor-local/conductor-cc/*/ | tail -1)"
for d in scripts hooks; do
  rm -rf "$VER_DIR/$d"
  ln -sfn "$REPO/claude-code/$d" "$VER_DIR/$d"
done
```

> 注意依赖:hook 之间互相引用(如 `session-start.sh` 调 `branch-context.sh`),所以要 symlink **整个**
> `scripts/` 目录,不能只挑一个文件同步 —— 只同步 `session-start.sh` 而漏 `branch-context.sh` 会破坏分支上下文注入。
> 双账号共用同一 cache 时,动 cache 前先确认 symlink 不破坏运行中的插件。

### 1d. 账号 / `CLAUDE_CONFIG_DIR` 选择

Claude Code 用 `CLAUDE_CONFIG_DIR` 环境变量选账号/配置目录(plugin cache、transcript 都在其下)。跑 master 时
用哪个账号,就 export 对应目录;`cd-enter` 起分支 pane 时可把另一账号的 `CLAUDE_CONFIG_DIR` 前置进 spawn 行,
让某个分支跑在第二账号上。conductor 的绑定/registry 都在项目 `.conductor/`(不在 config dir),所以换账号安全。

## 2. 每个项目:`cd-init`

进入你要编排的项目目录,把当前 Claude Code session 设为 master:

```text
/conductor-cc:cd-init
```

它在项目根创建 `.conductor/`(`registry.json` / `branch-map.md` / `branches/` / `bindings/` /
`master-snapshot.md` / `conventions.md` …)。之后:`/conductor-cc:cd-branch` 建分支卡 →
`/conductor-cc:cd-enter <id>` 在 tmux pane 里打开分支 → 分支收口 `/conductor-cc:cd-complete` →
master `/conductor-cc:cd-merge`。

## 3. Codex skills(可选,用 Codex 当 master 或用 `$cd-*`)

Codex 从机器级根发现 skill,所以需要一步安装:

```bash
bash scripts/install.sh
```

它把 `conductor`(手写协议 skill)+ 全部 `cd-*`(由 `sync-commands.sh` 生成)装进 `$CODEX_HOME/skills/`,
并给 shell-out 的 skill 建 `scripts` symlink 指回 `$REPO/claude-code/scripts`(零脚本重复)。已存在的安装会备份到
`$CODEX_HOME/skills-archive/`。装完**开一个新的 Codex session**(skill 在 session 启动时编目)。

### 3.1 ⚠ 改用户级认证 / skill 发现根之前:先建可验证回滚点

`$CODEX_HOME` 下的 `auth.json`、登录态、skill 发现根都是**机器级用户态**——改错一处,所有 codex session
(包括正在跑的分支 pane)一起失效。所以:

1. **先建可验证的回滚点。**要能 `diff` 回去,不是"我记得原来是什么样"。注意 `scripts/install.sh` 只备份
   skills 到 `$CODEX_HOME/skills-archive/`,**不备份 auth** —— auth 得自己另存。
2. **改完用一个真实的新 codex session 实证三件事**:skill 发现得到、认证过得去、落到的是**目标 backend**。
3. **静态 parse 不算验证过。**`jq` 能把 `hooks.json` / `auth.json` 读通,只证明它是合法 JSON,不证明 codex
   真按它跑起来了 —— §5 自检里的 `jq -e` 就属于这一档,过了仍须开新 session 实跑一次。

## 4. Codex 分支 adapter(可选,多引擎分支)

让一个 **codex 驱动的 pane 作为分支**跑在 master 之下,于是一个 master 能混编 Claude Code + Codex 分支。这是
一次性机器级 hook 安装(codex 从 codex home 读 hook,不从 repo 读)。**确切步骤 + 实测坑(hook trust
静默失败 / 双 codex home / pane title 被覆盖 / 长文本注入首个 Enter 被 paste 模式吞掉 /
resume session-id 漂移)+ merge 生命周期 + Stop nudge 见 [`../codex/README.md`](../codex/README.md)。**
装好后默认用 ChatGPT 订阅启动:`/conductor-cc:cd-enter <branch-id> codex`；若要使用自定义 API
后端:`/conductor-cc:cd-enter <branch-id> codex api`。`chatgpt` 和 `api` 是 conductor 的通用
名称；旧的 `aigw` 参数仍作为兼容别名归一化到 `api`，不会把具体网关名称写死进 conductor。

## 5. 自检

```bash
claude plugin validate ./claude-code                     # manifest OK
./sync-commands.sh --check                               # 命令生成物与源零漂移(改过命令后必跑)
python3 claude-code/scripts/registry.py validate .conductor   # 某项目的 registry.json 形状/状态合法
jq -e '.hooks.SessionStart and .hooks.PostToolUse' "${CODEX_HOME:-$HOME/.codex}/hooks.json" >/dev/null
```

在一个真实项目里跑一遍 `/conductor-cc:cd-init` → `cd-branch` → `cd-enter`,确认:分支 pane 起在 master 旁、
SessionStart 把 brief + branch-local ledger/wip 注入了分支、`cd-enter` 报告 Codex 的 `SessionStart + PostToolUse` 均就位、
`branch-map.md` 随 registry 变化重渲。若分支起来却**没有 brief**,几乎一定是第 1c 节的 cache/hook 没接对。

## 交给 AI 一键安装

不想手动的话,可以把安装交给 Codex 或 Claude Code:

- [`../prompts/install-with-claude-code.md`](../prompts/install-with-claude-code.md)
- [`../prompts/install-with-codex.md`](../prompts/install-with-codex.md)

整段复制给目标 AI coding agent 即可;prompt 已指向本 fork。

## 设计原则

prompt 负责告诉 AI 要做什么,脚本(`scripts/install.sh` / `sync-commands.sh`)负责稳定、可重复地执行,避免 AI
每次重新发明流程,并自动备份已有版本。
