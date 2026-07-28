> **REFERENCE** · status: **active SoT** · origin: Conductor repository

# 审核清单

发布到 GitHub 前，建议重点审核这些点。

## 产品定位

- [ ] `conductor` 是否清楚表达为分支治理层，而不是 Trellis executor？
- [ ] 是否清楚区分 master session、interactive branch、explainer sidecar？
- [ ] 是否清楚区分 dispatch session 和 master session？
- [ ] 是否避免把子分支描述成一次性后台 agent？

## Context Hygiene

- [ ] 主 session 是否默认不读取子 thread 原始历史？
- [ ] completion report 是否只在用户确认分支完成后生成？
- [ ] 合并是否只在用户明确确认后发生？
- [ ] explainer 是否默认不合并？
- [ ] explainer 是否可以按需读取所有 session 的相关上下文，同时明确其回答不具备全局决策效力？
- [ ] 是否明确禁止默认把所有分支并行启动？
- [ ] 是否强制先创建 branch card，再创建真实 session？
- [ ] 是否强制稳定 session 命名，且不把 active/done/blocked 写进标题？

## 依赖与顺序

- [ ] 是否在创建分支前先做 dependency pass？
- [ ] 是否能区分当前可并行 wave 和后续依赖 wave？
- [ ] dispatch session 是否只处理开 session、并行/串行、wave plan，不做实现/调研/解释？
- [ ] blocked/planned 分支是否清楚记录前置条件？
- [ ] branch brief 是否包含 `depends_on`、`execution_wave`、`gate_condition`？
- [ ] `registry.json` 的 `branches[]` / `waves[]` 是否能表达依赖和解锁关系？

## 持久层与引擎(本 fork)

- [ ] 文档是否一致地描述 `.conductor/registry.json` 为持久层,而不是上游的 `conductor.yaml` / Trellis？
- [ ] 是否没有残留指向已删 `examples/`(conductor.yaml / trellis-task-meta.json)的死链接？
- [ ] `registry.py validate` 的状态集合是否与文档里的状态机一致？
- [ ] 多引擎(Claude Code + Codex)是否讲清:命令单一源、context 投递单一源、`engine` 字段、`cd-enter … codex`？
- [ ] 安装文档是否覆盖 plugin-cache→源 的 hook 接线坑(改源 hook 不生效)？

## 模板

- [ ] `branch-brief-template.md` 是否足够短？
- [ ] `completion-report-template.md` 是否能防止报告本身变成污染源？
- [ ] `branch-map-template.md` 是否适合你想要的可视化分叉视图？

## 发布前决策

- [x] LICENSE:MIT(见根 `LICENSE`),与上游一致 —— 保留原作者 Jinghao67 版权声明 + OpenMOSS fork 改动同条款追加。
- [ ] 是否保留对上游作者(Jinghao67/conductor)的署名?
- [ ] 是否需要 GitHub Actions 校验 skill 格式 / `sync-commands.sh --check` 无漂移?
