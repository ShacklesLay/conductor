# CLAUDE.md — conductor

Project-level instructions for Claude Code working in this repo.

## 文档管理（毕业制）

`docs/` 是本项目唯一 SoT。规则见 [`docs/README.md`](docs/README.md)，清单见 `docs/INDEX.md`（`docs_tool.py index` 自动生成）。

- **新建审阅/决策/audit 类文档前先看 `docs/README.md`**（六 category：REFERENCE / PLAN / DECISION / AUDIT / BUGFIX / RESEARCH + banner + 命名约定）。
- **Mid-task review 产物写当前工作区 `reviews/`**（`.trellis/tasks/<t>/reviews/` 或 `.conductor/branches/<b>/reviews/`），**不直写 `docs/`**；用 `review-doc-html` skill，聊天只回路径 + 1–2 句决策点。没有 trellis/conductor 的项目直接写 `docs/`。
- **收口（trellis finish / conductor 拆封）时毕业**：逐个裁决 `reviews/` 产物——持久结论蒸馏进 `docs/` 对应 category（默认 MD，banner 带 `origin:`），一次性检查留在归档工作区目录。**毕业 = 蒸馏，不是 mv。**
- 管理工具：`python3 docs/docs_tool.py index|lint|reap`。
