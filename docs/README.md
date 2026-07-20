# docs/ README — 文档规则（毕业制）

本文件**只放规则**。导航 / 文件清单职责在 `INDEX.md`（由 `docs_tool.py index` 自动生成）——本文件不维护清单。

> 本文件由 `docs-graduation` skill 的 bootstrap 落地。规则通用、不绑定任何具体项目；
> 项目专属配置（声明的 sub-area、index globs、工作区 globs）写在 `docs/docs_tool.config.json`。

---

## 0. 毕业制总则（多体系边界）

- **`docs/` 是唯一 SoT**（single source of truth）；任务/分支工作区是**工作区**，不是 SoT。
  - 若用 [trellis](https://github.com/)：工作区是 `.trellis/tasks/<t>/`。
  - 若用 conductor：工作区是 `.conductor/branches/<b>/`。
  - 若两者都没有：没有"工作区"概念，review 产物直接落 `docs/`（见 §1 末）。
- **Mid-task review 产物（含给用户审阅的 HTML）一律写当前工作区的 `reviews/` 子目录**
  （`.trellis/tasks/<t>/reviews/` 或 `.conductor/branches/<b>/reviews/`），**不直写 `docs/`**。
  工作区 `reviews/` 建议 gitignore：一次性 review HTML 不进 git，毕业件才进 `docs/`。
- **收口（trellis finish / conductor 拆封）时逐个裁决** `reviews/` 下每个产物：
  - **持久结论** → **蒸馏**毕业进 `docs/` 对应 category（§2/§3），banner 带 `origin:` 溯源链接指回工作区路径；
  - **一次性检查** → 留在归档工作区目录自然死亡（不搬、不删）。
- 不经工作区的例外：REFERENCE / PLAN 常青文档的日常维护（fold lesson 进 live doc、更新 changelog）
  直接改 `docs/` 顶层文件——它们本身就是 SoT，不是 review 产物。

---

## 1. HTML / MD 分工

- **审阅用 HTML**：写工作区 `reviews/`（用 `review-doc-html` skill）——给人眼看结构做判断的形态。
- **毕业默认蒸馏成 MD**：可 diff / grep / 进索引 / 报告直接引用。
- 仅当**视觉内容本身是结论载体**（帧对比、timeline、截图证据）时，HTML 随同毕业进对应 subdir。
- **毕业 = 蒸馏，不是 mv**：重写成结论形态（结论 + 关键证据 + `origin:` 链接），不是把 review HTML 原样搬家。
- **没有 trellis/conductor 的项目**：无工作区概念，`review-doc-html` 直接把审阅 HTML 写 `docs/`
  对应 category（它自带这个降级路径）；毕业制退化成"§2 目录结构 + §3 category + §4 banner + docs_tool.py 管理"，§0 的工作区那一层不适用。

---

## 2. 目录结构

```
docs/
  README.md      ← 本文件（只放规则）
  INDEX.md       ← 自动生成（docs_tool.py index）：docs/ 全量 + 各工作区 reviews/ 兜底扫描
  docs_tool.py   ← 毕业制管理 CLI（index / lint / reap）
  docs_tool.config.json  ← 可选：项目专属配置（sub_area_exempt / index_globs / workspace_globs）
  *.md / *.html  ← REFERENCE / PLAN 常青（不带日期）
  decisions/     ← dated DECISION 快照
  audits/        ← dated AUDIT / BUGFIX（毕业后默认 MD）
  research/      ← 外部 RESEARCH 快照
  briefings/     ← BRIEFING（默认不存，§3）

工作区（建议 gitignore，一次性 review HTML 不进 git）：
  .trellis/tasks/<t>/reviews/
  .conductor/branches/<b>/reviews/
```

**位置看 category、状态看 banner**——dated DECISION 一律进 `decisions/`，顶层只留 undated 常青。
项目若有「自有内部结构」的 sub-area（如某个数据/子模块文档目录），在 `docs_tool.config.json` 的
`sub_area_exempt` 里声明，lint/reap 整体豁免；未声明的子目录会被 lint 报 `unknown-dir`。

---

## 3. 六个 Category

| Category | Lifespan | 触发场景 | 毕业目的地 | 命名 |
|---|---|---|---|---|
| **REFERENCE** | perennial，多次回查 | 概念定义 / 术语 / schema / 项目全景 | `docs/` 顶层 | `<topic>.md`（**不带日期**） |
| **PLAN** | active，持续更新 | 行动计划 / 进度跟踪 / changelog | `docs/` 顶层 | `<topic>.md` 或 `<topic>_v<N>.md` |
| **DECISION** | snapshot in time | 一次决策时的审议方案 | `docs/decisions/` | `<topic>_<YYYY_MM_DD>.md` |
| **AUDIT** | once-off 核对 | 数据 / 接口 / prompt 对齐 verify | `docs/audits/` | `<topic>_audit_<date>.md` |
| **BUGFIX / POSTMORTEM** | once-off bug | bug 排查 / 修复记录 | `docs/audits/`（与 AUDIT 共用） | `<topic>_bugfix_<date>.md` |
| **RESEARCH** | snapshot（外部） | 外部 paper / PR / 产品 / 库调研笔记 | `docs/research/` | `<topic>_<date>.md` / `.html` / `.pdf` |

- 命名后缀以 MD 为默认（§1）；HTML 随同毕业时同名 `.html`。存量 KEEP 的 HTML 不强转 MD。
- **BRIEFING（讲解类）：默认不存**，inline 回复给用户。只有用户明确说「这个讲解存一下」才写 `docs/briefings/<topic>_<date>.html`。
- 命名核心原则：**不带日期 = perennial reference**；**带日期 = snapshot in time**；subdir 收 dated / once-off，顶层留 perennial + active。

---

## 4. 顶部 banner 约定

每个文档顶部加 banner，一眼看出类型 + 状态 + 来源。文件类型不同表现形式不同：

- **HTML**：color-coded `<div class="doc-banner ...">`（CSS 见下）
- **Markdown (.md)**：第一行 plain-text metadata block，example（毕业件必带 `origin:`）：
  ```markdown
  > **AUDIT** · 2026-06-10 · status: **resolved** · origin: `.trellis/tasks/06-10-xxx/reviews/yyy.html`
  ```
- **PDF / 外部 paper snapshot**：免 banner（不是我们的内容，命名带日期已表明 snapshot）

### HTML banner 示例

```html
<div class="doc-banner doc-banner-decision">
  <b>DECISION</b> · 2026-06-10 · audience: 用户 review ·
  status: <b>active SoT</b> · origin: .trellis/tasks/06-10-xxx/reviews/yyy.html
</div>
```

### Banner CSS template（复制到每个新 HTML 的 `<style>`）

border-left 风格，与常见 callout box 视觉一致；不依赖 body padding，作为 body 第一个 child 直接 work。

```css
.doc-banner { padding: 0.7em 1em; margin: 0 0 1.5em 0; border-radius: 4px; font-size: 0.9em; line-height: 1.55; border-left: 4px solid; }
.doc-banner b { letter-spacing: 0.04em; }
.doc-banner-reference { background: #ddf4ff; border-left-color: #0969da; color: #0a3d6e; }
.doc-banner-plan      { background: #f5e1ff; border-left-color: #8250df; color: #4a1d80; }
.doc-banner-decision  { background: #dafbe1; border-left-color: #1a7f37; color: #0e4923; }
.doc-banner-audit     { background: #fff8c5; border-left-color: #9a6700; color: #6b4500; }
.doc-banner-bugfix    { background: #ffebe9; border-left-color: #cf222e; color: #7a1620; }
.doc-banner-research  { background: #eaeef2; border-left-color: #57606a; color: #393f47; }
.doc-banner-briefing  { background: #ddf4ff; border-left-color: #1f6feb; color: #0a3d6e; }
```

### Status 字段约定（5 个合法值）

- `active SoT` — 决策 / reference 当下是权威，新协作者要读
- `fold-archived` — 结论已 fold 到主 plan / 代码 / 长期文档，留作 trace
- `superseded by <X>` — 被新版本替换
- `resolved` — 一次性 audit 通过 / bug 修完 / verify 完毕
- `keep` 📌 — **免死标记**：once-off 文档但结果值得永久保留（即使没人引用）。清理时不会被列为删除候选。若一个 AUDIT 的结果变成长期有用，要么标 `keep`，要么直接升级成 REFERENCE

### origin 字段

毕业件必带 `origin:`，指回产出它的工作区目录 / review 产物路径——工作区归档后仍可溯源
「这个结论是哪个任务、哪份 review 蒸馏出来的」。

---

## 5. 工具：`docs_tool.py`

python3 标准库单文件，无第三方依赖。用法 `python3 docs/docs_tool.py index|lint|reap`，详见文件 docstring。

| 子命令 | 职责（一句话） |
|---|---|
| `index` | 重新生成 `INDEX.md`：扫 docs/ 全量 + 各工作区 `reviews/` 兜底，按 category / 日期分组，标 origin |
| `lint` | 新文件命名 / banner / 位置校验（毕业时跑）。`--file <doc>` 单文件 |
| `reap` | 存量三档分类（KEEP / DELETE 候选 / DECIDE）+ 处置清单生成，`--apply` 执行 git mv / git rm |

项目专属行为（声明的 sub-area / index globs / 工作区 globs）由 `docs/docs_tool.config.json` 覆盖；
配置文件不存在 = 全用通用缺省。

---

## 6. 看了这个 README 之后该怎么做

- **要给用户审阅东西**？→ HTML 写当前工作区 `reviews/`（无 trellis/conductor 则直写 `docs/`），聊天里只回路径 + 1-2 句决策点
- **任务收口（trellis finish / conductor 拆封）**？→ 逐个裁决 `reviews/`：持久结论蒸馏毕业（§1–§4），一次性检查留在归档工作区目录
- **维护常青文档 / 记 lesson**？→ 直接 fold 进 `docs/` 顶层对应 live doc，不新开 dated 文件
- **找内容**？→ 看 `INDEX.md`（`docs_tool.py index` 自动生成）
