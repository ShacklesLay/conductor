#!/usr/bin/env python3
"""docs_tool.py — docs/ 毕业制管理 CLI（规则见 docs/README.md）。

三个子命令（python3 标准库，无第三方依赖）：

  index   重新生成 docs/INDEX.md：扫 docs/ 全量 + 各工作区 reviews/ 兜底，
          按 category / 日期分组，标 origin。幂等：树不变则输出 byte-identical。
  lint    命名 / banner / 位置校验（毕业时跑）。全树默认，--file 单文件。
          有违规 exit 1，干净 exit 0。
  reap    存量三档分类（KEEP / DELETE 候选 / DECIDE），--report 生成可人工
          逐行改写的处置清单（markdown），--apply 解析（可能被人改过的）清单
          并执行 git mv / git rm（先 dry-run 摘要 + y/N 确认，--yes 跳过确认）。

用法：
  python3 docs/docs_tool.py index
  python3 docs/docs_tool.py lint [--file docs/foo.md]
  python3 docs/docs_tool.py reap [--report out.md] [--json]
  python3 docs/docs_tool.py reap --apply report.md [--yes]

设计要点（与 README §2-§4 对应）：
  - category ↔ 目录：DECISION→decisions/，AUDIT/BUGFIX→audits/，RESEARCH→research/，
    BRIEFING→briefings/，REFERENCE/PLAN→顶层（undated）。
  - 命名：stem 以 _YYYY_MM_DD 结尾 = dated snapshot；无 = perennial。
  - banner：HTML 用 doc-banner div；MD 用首行 `> **CATEGORY** · ...` block；
    PDF 与 research/ 下无 banner 的 HTML（外部 snapshot）豁免（§4）。
  - 合法 status（5 个）：active SoT / fold-archived / superseded by X / resolved / keep 📌。
  - 毕业默认 MD：非 git HEAD 存量的新 HTML 视为违规（research/ 与 briefings/ 例外，
    §3 命名明确允许 .html）。
  - README §2 声明的「自有结构」sub-area（如 data_transformation/）lint 豁免；
    其余未声明子目录报 unknown-dir。哪些子目录算 sub-area 由配置决定（见下）。
  - reap 引用扫描沿用 legacy reap.py 语义：basename 出现即引用；index/导航文件
    （README/INDEX/CLAUDE.md/AGENTS.md/ + 项目自定义 globs）的引用不算 content
    citation；INDEX.md / reap_report* / lint_baseline* / docs_tool.py 完全不计
    （自产物防自证）。

可选 per-project 配置（`docs/docs_tool.config.json`，与本工具同目录）：
  本工具核心 path-agnostic（DOCS = 自身所在 docs/，PROJECT_ROOT = 其父）。仅 3 处
  与项目相关，缺省走通用值，存在配置文件则覆盖：
    sub_area_exempt  list[str]  README §2 声明的「自有内部结构」子目录，lint/reap 整体豁免
                                （缺省 []：通用项目无声明 sub-area）
    index_globs      list[str]  导航/catalog 文件 glob，其链接只算 catalog 不算 content
                                citation（缺省 ["README.md","INDEX.md","CLAUDE.md","AGENTS.md"]）
    workspace_globs  list[str]  收口前未毕业产物的工作区 reviews/ glob（缺省 trellis+conductor
                                三条；非 trellis/conductor 项目 glob 自然为空 → 优雅降级）
  配置文件不存在 = 全用缺省 = 一个干净的通用毕业制项目。
"""

import argparse
import fnmatch
import html as html_mod
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

DOCS = Path(__file__).resolve().parent
PROJECT_ROOT = DOCS.parent


def _load_config():
    """可选 per-project 覆盖：docs/docs_tool.config.json（与本工具同目录）。缺省全空。"""
    cfg_path = DOCS / "docs_tool.config.json"
    if cfg_path.is_file():
        try:
            return json.loads(cfg_path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as e:
            print(f"⚠ {cfg_path.name} 解析失败，全用缺省值：{e}", file=sys.stderr)
    return {}


_CONFIG = _load_config()

# ---------------------------------------------------------------- constants

CATEGORIES = ("REFERENCE", "PLAN", "DECISION", "AUDIT", "BUGFIX", "RESEARCH", "BRIEFING")
SNAPSHOT_DIR_CATS = {
    "decisions": {"DECISION"},
    "audits": {"AUDIT", "BUGFIX"},
    "research": {"RESEARCH"},
    "briefings": {"BRIEFING"},
}
TOP_CATS = {"REFERENCE", "PLAN"}
CAT_DEST = {  # category -> 归位目录（相对项目根）
    "DECISION": "docs/decisions/",
    "AUDIT": "docs/audits/",
    "BUGFIX": "docs/audits/",
    "RESEARCH": "docs/research/",
    "BRIEFING": "docs/briefings/",
    "REFERENCE": "docs/",
    "PLAN": "docs/",
}
# 项目专属（可被 docs_tool.config.json 覆盖；缺省 = 通用毕业制项目）
SUB_AREA_EXEMPT = set(_CONFIG.get("sub_area_exempt", []))  # README §2 声明的自有内部结构 sub-area
NEW_HTML_EXEMPT_DIRS = {"research", "briefings"}  # §3 命名明确允许 .html 的目录
INFRA_FILES = {"README.md", "INDEX.md", "docs_tool.py", "docs_tool.config.json"}
DOC_EXTS = {".md", ".html", ".htm", ".pdf"}
REAP_EXTS = {".md", ".html", ".htm"}

STATUS_KEYS = ["active sot", "fold-archived", "superseded", "resolved", "keep", "pinned"]
DEAD_STATUSES = {"resolved", "fold-archived", "superseded"}
LOCK_STATUSES = {"keep", "pinned", "active sot"}

# reap 引用扫描（legacy reap.py 语义）
SCAN_EXT = (".md", ".html", ".htm", ".py", ".sh", ".txt", ".ipynb", ".yaml", ".yml")
DEFAULT_INDEX_GLOBS = _CONFIG.get(
    "index_globs", ["README.md", "INDEX.md", "CLAUDE.md", "AGENTS.md"])
IGNORE_CITER_GLOBS = ["INDEX.md", "reap_report*", "lint_baseline*", "docs_tool.py"]
CORPUS_SKIP_DIRS = {".git", "__pycache__", ".ipynb_checkpoints", "node_modules"}
CORPUS_MAX_BYTES = 20 * 1024 * 1024

ASSET_DIR_RE = re.compile(r"(_assets|_frames)(_\d{4}_\d{2}_\d{2})?$")
DATED_END_RE = re.compile(r"_(\d{4})_(\d{2})_(\d{2})$")
DATE_ANY_RE = re.compile(r"\b(\d{4})-(\d{2})-(\d{2})\b")

WORKSPACE_GLOBS = _CONFIG.get("workspace_globs", [
    ".trellis/tasks/*/reviews",
    ".trellis/tasks/archive/*/reviews",
    ".conductor/branches/*/reviews",
])

HEAD_READ_BYTES = 512 * 1024  # banner / title 都在文件头部，不必整读 10MB 级 HTML

# ---------------------------------------------------------------- small utils


def read_head(path, limit=HEAD_READ_BYTES):
    try:
        with open(path, encoding="utf-8", errors="ignore") as f:
            return f.read(limit)
    except OSError:
        return ""


def esc_cell(s, maxlen=80):
    """markdown 表格 cell 安全化：去管道 / 换行，截断。"""
    s = " ".join(str(s).split())
    s = s.replace("|", "∣")
    if len(s) > maxlen:
        s = s[: maxlen - 1] + "…"
    return s if s else "—"


def filename_date(stem):
    m = DATED_END_RE.search(stem)
    return "%s-%s-%s" % m.groups() if m else None


# ---------------------------------------------------------------- banner parsing


def _parse_banner_text(text):
    """从 banner 纯文本里抽 status / date / origin / status keys（HTML 已去 tag）。"""
    low = text.lower()
    keys = {k for k in STATUS_KEYS if k in low}
    if "\U0001F4CC" in text:  # 📌
        keys.add("keep")
    m = re.search(r"status:\s*([^\n·]+)", text)
    status_raw = m.group(1).replace("*", "").strip() if m else ""
    m = DATE_ANY_RE.search(text)
    date = "%s-%s-%s" % m.groups() if m else None
    m = re.search(r"origin:\s*`?([^`\s·]+)", text)
    origin = m.group(1) if m else None
    return status_raw, keys, date, origin


def _cat_from_token(token):
    token = token.upper()
    for c in CATEGORIES:
        if c in token:
            return c
    if "POSTMORTEM" in token:
        return "BUGFIX"
    return None


def parse_md_banner(text):
    """MD 首行 metadata block：`> **CATEGORY** · date · status: ... · origin: ...`"""
    for line in text.splitlines():
        if not line.strip():
            continue
        line = line.strip()
        if not (line.startswith(">") and "**" in line):
            return None  # 首个非空行不是 metadata block → 无 banner
        m = re.match(r">\s*\*\*([^*]+)\*\*", line)
        cat = _cat_from_token(m.group(1)) if m else None
        status_raw, keys, date, origin = _parse_banner_text(line)
        return {"category": cat, "status_raw": status_raw, "status_keys": keys,
                "date": date, "origin": origin}
    return None


def parse_html_banner(text):
    """HTML doc-banner div（沿用 legacy reap.py：只看 banner 区域，不扫正文）。"""
    m = re.search(r'class=["\'][^"\']*\bdoc-banner\b', text)
    if not m:
        return None
    start = m.start()
    end = text.find("</div>", start)
    region = text[start: end if end != -1 else start + 1500]
    cat = None
    cm = re.search(r"doc-banner-([a-z]+)", region)
    if cm:
        cat = _cat_from_token(cm.group(1))
    plain = html_mod.unescape(re.sub(r"<[^>]+>", " ", region))
    status_raw, keys, date, origin = _parse_banner_text(plain)
    if cat is None:
        m2 = re.match(r"\s*([A-Z][A-Z /]+)", plain.replace('class="', " "))
        if m2:
            cat = _cat_from_token(m2.group(1))
    return {"category": cat, "status_raw": status_raw, "status_keys": keys,
            "date": date, "origin": origin}


def get_banner(path, ext):
    text = read_head(path)
    if not text:
        return None
    if ext == ".md":
        return parse_md_banner(text)
    if ext in (".html", ".htm"):
        return parse_html_banner(text)
    return None  # pdf 等：免 banner


def extract_title(path, ext):
    text = read_head(path, 64 * 1024)
    if ext == ".md":
        for line in text.splitlines()[:60]:
            if line.startswith("# "):
                return line[2:].strip()
    elif ext in (".html", ".htm"):
        m = re.search(r"<title>(.*?)</title>", text, re.S | re.I)
        if m:
            return " ".join(m.group(1).split())
    return ""


# ---------------------------------------------------------------- git helpers


def git_repo_root():
    try:
        out = subprocess.run(
            ["git", "-C", str(PROJECT_ROOT), "rev-parse", "--show-toplevel"],
            capture_output=True, text=True, timeout=30)
        if out.returncode == 0:
            return Path(out.stdout.strip())
    except (OSError, subprocess.TimeoutExpired):
        pass
    return None


def git_head_files(repo_root):
    try:
        out = subprocess.run(
            ["git", "-C", str(repo_root), "ls-tree", "-r", "HEAD", "--name-only"],
            capture_output=True, text=True, timeout=60)
        if out.returncode == 0:
            return set(out.stdout.splitlines())
    except (OSError, subprocess.TimeoutExpired):
        pass
    return None


def git_is_tracked(repo_root, abs_path):
    try:
        out = subprocess.run(
            ["git", "-C", str(repo_root), "ls-files", "--error-unmatch", "--", str(abs_path)],
            capture_output=True, text=True, timeout=30)
        return out.returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


# ---------------------------------------------------------------- docs scanning


def _dir_contains_docs(path):
    for dp, _dn, fn in os.walk(path):
        for f in fn:
            if not f.startswith(".") and os.path.splitext(f)[1].lower() in DOC_EXTS:
                return True
    return False


def _count_files(path):
    n = 0
    for _dp, _dn, fn in os.walk(path):
        n += sum(1 for f in fn if not f.startswith("."))
    return n


def scan_docs():
    """遍历 docs/ 树。

    返回 (entries, asset_dirs, others)：
      entries    doc 文件（md/html/pdf），dict 见下
      asset_dirs [(rel, n_files)] 资产目录（*_assets / *_frames* / 纯非 doc 文件目录）→ 不逐文件列
      others     非 doc、非 infra、不在资产目录里的其他文件（rel list）
    """
    entries, asset_dirs, others = [], [], []
    for dp, dn, fn in os.walk(DOCS):
        dn.sort()
        fn.sort()
        keep = []
        for d in dn:
            if d.startswith(".") or d in CORPUS_SKIP_DIRS:
                continue  # 隐藏目录 / __pycache__ 等：完全忽略
            sub = os.path.join(dp, d)
            rel_d = Path(sub).relative_to(DOCS).as_posix()
            structural = rel_d in SNAPSHOT_DIR_CATS  # decisions/ 等结构目录永不算资产目录
            if not structural and (
                    ASSET_DIR_RE.search(d)
                    or (_count_files(sub) > 0 and not _dir_contains_docs(sub))):
                asset_dirs.append((rel_d, _count_files(sub)))
            else:
                keep.append(d)
        dn[:] = keep
        for f in fn:
            if f.startswith("."):
                continue  # .gitkeep / 隐藏文件
            p = Path(dp) / f
            rel = p.relative_to(DOCS).as_posix()
            if p.name in INFRA_FILES and p.parent == DOCS:
                continue
            ext = p.suffix.lower()
            if ext not in DOC_EXTS:
                others.append(rel)
                continue
            parts = Path(rel).parts
            first_dir = parts[0] if len(parts) > 1 else None
            entries.append({
                "abs": p, "rel": rel, "ext": ext, "name": p.name,
                "stem": p.stem, "first_dir": first_dir,
                "sub_area": first_dir is not None and first_dir not in SNAPSHOT_DIR_CATS,
                "dated": filename_date(p.stem),
            })
    entries.sort(key=lambda e: e["rel"])
    asset_dirs.sort()
    others.sort()
    return entries, asset_dirs, others


def attach_banner(entry):
    if "banner" not in entry:
        entry["banner"] = get_banner(entry["abs"], entry["ext"])
    return entry["banner"]


def effective_date(entry):
    b = entry.get("banner")
    return (b and b.get("date")) or entry["dated"]


def legal_status(banner):
    return bool(banner and banner["status_keys"])


# ---------------------------------------------------------------- lint


def lint_entry(entry, head_set, repo_root):
    """对单个 docs 主树文件跑全部规则，返回 [(rule, msg)]。"""
    v = []
    rel, ext, first_dir = entry["rel"], entry["ext"], entry["first_dir"]

    if entry["sub_area"] and first_dir in SUB_AREA_EXEMPT:
        return v  # 声明过的 sub-area：自有内部结构，整体豁免
    if entry["sub_area"]:
        v.append(("unknown-dir", f"目录 `{first_dir}/` 不在 README §2 结构中"))

    dated = entry["dated"] is not None

    # --- 位置 / 命名 ---
    if not entry["sub_area"]:
        if first_dir is None and dated:
            v.append(("dated-at-top-level", "dated 快照不应在 docs/ 顶层，应按 category 归位 subdir"))
        if first_dir in SNAPSHOT_DIR_CATS and not dated:
            v.append(("undated-in-snapshot-dir",
                      f"`{first_dir}/` 收 dated snapshot，文件名应带 _YYYY_MM_DD 后缀"))

    # --- banner / status ---
    banner = attach_banner(entry)
    research_external = first_dir == "research" and ext in (".html", ".htm") and banner is None
    if ext == ".pdf" or research_external:
        pass  # §4：PDF / 外部 paper snapshot 免 banner
    elif banner is None:
        v.append(("missing-banner",
                  "缺 banner（HTML 需 doc-banner div；MD 需首行 `> **CATEGORY** · ...` block）"))
    else:
        if banner["category"] is None:
            v.append(("bad-category", "banner 无法解析出合法 category（6 类之一）"))
        if not legal_status(banner):
            raw = banner["status_raw"] or "(空)"
            v.append(("illegal-status",
                      f"status 不在 5 个合法值内（active SoT / fold-archived / "
                      f"superseded by X / resolved / keep）: {esc_cell(raw, 50)}"))

    # --- category ↔ 目录 ---
    cat = banner["category"] if banner else None
    if cat and not entry["sub_area"]:
        if first_dir is None and cat not in TOP_CATS:
            v.append(("category-dir-mismatch", f"category={cat} 应在 `{CAT_DEST[cat]}`"))
        elif first_dir in SNAPSHOT_DIR_CATS and cat not in SNAPSHOT_DIR_CATS[first_dir]:
            v.append(("category-dir-mismatch",
                      f"category={cat} 不属于 `{first_dir}/`，应在 `{CAT_DEST[cat]}`"))

    # --- 毕业默认 MD：新 HTML（非 HEAD 存量）---
    if (ext in (".html", ".htm") and first_dir not in NEW_HTML_EXEMPT_DIRS
            and head_set is not None and repo_root is not None):
        try:
            repo_rel = entry["abs"].resolve().relative_to(repo_root).as_posix()
        except ValueError:
            repo_rel = None
        if repo_rel is not None and repo_rel not in head_set:
            v.append(("new-html", "新 HTML 违反「毕业默认 MD」（非 git HEAD 存量豁免名单）"))

    return v


def cmd_lint(args):
    repo_root = git_repo_root()
    head_set = git_head_files(repo_root) if repo_root else None
    if head_set is None:
        print("⚠ git 不可用，跳过 new-html 规则", file=sys.stderr)

    entries, asset_dirs, _others = scan_docs()

    if args.file:
        target = Path(args.file).resolve()
        try:
            target.relative_to(DOCS)
        except ValueError:
            print(f"错误：{args.file} 不在 docs/ 下", file=sys.stderr)
            return 2
        picked = [e for e in entries if e["abs"] == target]
        if not picked:
            if target.name in INFRA_FILES:
                print(f"`{args.file}`：infra 文件，lint 豁免")
                return 0
            if target.suffix.lower() not in DOC_EXTS:
                print(f"`{args.file}`：非 doc 扩展名，lint 不适用")
                return 0
            print(f"`{args.file}`：在资产目录内或不存在，lint 跳过")
            return 0
        entries = picked

    exempt = sum(1 for e in entries if e["sub_area"] and e["first_dir"] in SUB_AREA_EXEMPT)
    violations = []
    for e in entries:
        for rule, msg in lint_entry(e, head_set, repo_root):
            violations.append((e["rel"], rule, msg))
    violations.sort()

    print("# docs lint")
    print()
    if violations:
        for rel, rule, msg in violations:
            print(f"- `docs/{rel}`: **{rule}** — {msg}")
        print()
        print("## 统计")
        print()
        counts = {}
        for _rel, rule, _msg in violations:
            counts[rule] = counts.get(rule, 0) + 1
        for rule in sorted(counts):
            print(f"- {rule}: {counts[rule]}")
        print()
    print(f"共 {len(violations)} 处违规 / 检查 {len(entries)} 个文件"
          f"（sub-area 豁免 {exempt} 个；跳过资产目录 {len(asset_dirs)} 个）")
    return 1 if violations else 0


# ---------------------------------------------------------------- index


def _fmt_row(cells):
    return "| " + " | ".join(cells) + " |"


def _entry_row(entry, link_prefix=""):
    b = entry.get("banner")
    cat = (b["category"] if b and b["category"] else None)
    status = "—"
    if entry["ext"] == ".pdf":
        status = "（PDF 免 banner）"
    elif b:
        status = esc_cell(b["status_raw"] or " / ".join(sorted(b["status_keys"])) or "—", 60)
    origin = esc_cell(b["origin"], 70) if b and b.get("origin") else "—"
    title = esc_cell(extract_title(entry["abs"], entry["ext"]), 60)
    date = effective_date(entry) or "—"
    rel = entry["rel"]
    return _fmt_row([f"[{rel}]({link_prefix}{rel})", date, cat or "UNKNOWN", status, origin, title])


def index_section_for(entry):
    """主树文件 → INDEX 分组：banner category 优先，缺 banner 用目录推断，再不行 UNKNOWN。"""
    b = entry.get("banner")
    cat = b["category"] if b and b["category"] else None
    if cat is None and entry["first_dir"] in SNAPSHOT_DIR_CATS:
        cat = sorted(SNAPSHOT_DIR_CATS[entry["first_dir"]])[0]  # audits → AUDIT
    if cat in ("AUDIT", "BUGFIX"):
        return "AUDIT / BUGFIX"
    return cat or "UNKNOWN"


def scan_workspace_reviews():
    """工作区 reviews/ 兜底扫描：[(rel_to_project, banner|None, ext)]。"""
    seen, items = set(), []
    for pattern in WORKSPACE_GLOBS:
        for d in sorted(PROJECT_ROOT.glob(pattern)):
            if not d.is_dir() or d in seen:
                continue
            seen.add(d)
            for p in sorted(d.rglob("*")):
                if not p.is_file():
                    continue
                ext = p.suffix.lower()
                banner = get_banner(p, ext) if ext in REAP_EXTS else None
                items.append((p.relative_to(PROJECT_ROOT).as_posix(), banner, ext))
    items.sort(key=lambda x: x[0])
    return items


def cmd_index(_args):
    entries, asset_dirs, others = scan_docs()
    for e in entries:
        attach_banner(e)

    main_tree = [e for e in entries if not e["sub_area"]]
    sub_areas = {}
    for e in entries:
        if e["sub_area"]:
            sub_areas.setdefault(e["first_dir"], []).append(e)

    lines = [
        "# docs/ 索引",
        "",
        "> **自动生成** — `python3 docs/docs_tool.py index`；手改会被下次生成覆盖。",
        "> 规则 / category 定义 / banner 约定见 [README.md](README.md)。",
        "> status 列取各文件 banner 原文；category=UNKNOWN = 未解析出 banner（待 lint / reap 处置）。",
        "> 不含 infra 文件（README.md / INDEX.md / docs_tool.py）。",
        "",
    ]
    header = _fmt_row(["文件", "日期", "category", "status", "origin", "标题"])
    sep = _fmt_row(["---"] * 6)

    section_order = ["REFERENCE", "PLAN", "DECISION", "AUDIT / BUGFIX",
                     "RESEARCH", "BRIEFING", "UNKNOWN"]
    grouped = {}
    for e in main_tree:
        grouped.setdefault(index_section_for(e), []).append(e)

    # 各 section 内排序：undated（常青）按名升序在前，dated 按日期倒序在后
    for sec in section_order:
        es = grouped.get(sec)
        if not es:
            continue
        undated = sorted((e for e in es if effective_date(e) is None), key=lambda e: e["rel"])
        dated = sorted((e for e in es if effective_date(e) is not None),
                       key=lambda e: (effective_date(e), e["rel"]), reverse=True)
        lines += [f"## {sec}（{len(es)}）", "", header, sep]
        lines += [_entry_row(e) for e in undated + dated]
        lines.append("")

    for area in sorted(sub_areas):
        es = sorted(sub_areas[area], key=lambda e: e["rel"])
        note = "自有内部结构" if area in SUB_AREA_EXEMPT else "未在 README §2 声明"
        lines += [f"## Sub-area: {area}/（{len(es)}，{note}）", "", header, sep]
        lines += [_entry_row(e) for e in es]
        lines.append("")

    if asset_dirs:
        lines += [f"## 资产目录（{len(asset_dirs)}，不逐文件列出）", "",
                  _fmt_row(["目录", "文件数", "关联文档"]), _fmt_row(["---"] * 3)]
        doc_stems = {e["stem"]: e["rel"] for e in entries}
        for rel, n in asset_dirs:
            name = Path(rel).name
            guess = "—"
            for cand in (re.sub(r"_(assets|frames)$", "", name),
                         re.sub(r"_(assets|frames)(_\d{4}_\d{2}_\d{2})$", r"\2", name)):
                if cand != name and cand in doc_stems:
                    guess = f"[{doc_stems[cand]}]({doc_stems[cand]})"
                    break
            lines.append(_fmt_row([f"`{rel}/`", str(n), guess]))
        lines.append("")

    if others:
        lines += [f"## 其他文件（{len(others)}）", ""]
        lines += [f"- `{rel}`" for rel in others]
        lines.append("")

    ws = scan_workspace_reviews()
    lines += [f"## 工作区未毕业产物（兜底扫描，{len(ws)}）", "",
              "> 扫描 `.trellis/tasks/*/reviews/`、`.trellis/tasks/archive/*/reviews/`、"
              "`.conductor/branches/*/reviews/`；收口时逐个裁决毕业/留葬（README §0）。", ""]
    if ws:
        lines += [_fmt_row(["路径（相对项目根）", "category", "status", "日期"]), _fmt_row(["---"] * 4)]
        for rel, banner, _ext in ws:
            cat = banner["category"] if banner and banner["category"] else "UNKNOWN"
            status = esc_cell(banner["status_raw"], 50) if banner and banner["status_raw"] else "—"
            date = banner["date"] if banner and banner["date"] else (filename_date(Path(rel).stem) or "—")
            lines.append(_fmt_row([f"`{rel}`", cat, status, date]))
    else:
        lines.append("（当前无 — 各工作区 reviews/ 为空或不存在）")
    lines.append("")

    out = DOCS / "INDEX.md"
    out.write_text("\n".join(lines), encoding="utf-8")
    print(f"已生成 {out.relative_to(PROJECT_ROOT)}："
          f"主树 {len(main_tree)} / sub-area {sum(len(v) for v in sub_areas.values())} / "
          f"资产目录 {len(asset_dirs)} / 工作区产物 {len(ws)}")
    return 0


# ---------------------------------------------------------------- reap


def collect_citations(targets, index_globs):
    """legacy reap.py 语义：全 root 扫 SCAN_EXT 文件，basename 出现即引用。

    returns {target_rel: {"content": [...], "index": [...]}}（citer 路径相对项目根）
    """
    bases = {}
    for t in targets:
        bases.setdefault(t["name"], []).append(t)
    cites = {t["rel_proj"]: {"content": [], "index": []} for t in targets}

    def citer_kind(basename):
        if any(fnmatch.fnmatch(basename, g) for g in IGNORE_CITER_GLOBS):
            return None
        if any(fnmatch.fnmatch(basename, g) for g in index_globs):
            return "index"
        return "content"

    for dp, dn, fn in os.walk(PROJECT_ROOT):
        dn[:] = sorted(d for d in dn if d not in CORPUS_SKIP_DIRS)
        for f in sorted(fn):
            if not f.endswith(SCAN_EXT):
                continue
            kind = citer_kind(f)
            if kind is None:
                continue
            p = Path(dp) / f
            try:
                if p.stat().st_size > CORPUS_MAX_BYTES:
                    continue
                content = p.read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue
            citer_rel = p.relative_to(PROJECT_ROOT).as_posix()
            for base, ts in bases.items():
                if base in content:
                    for t in ts:
                        if t["abs"] != p:
                            cites[t["rel_proj"]][kind].append(citer_rel)
    for v in cites.values():
        v["content"].sort()
        v["index"].sort()
    return cites


def reap_rows(index_globs):
    entries, _assets, _others = scan_docs()
    targets = []
    for e in entries:
        if e["ext"] not in REAP_EXTS:
            continue
        e["rel_proj"] = f"docs/{e['rel']}"
        attach_banner(e)
        targets.append(e)
    cites = collect_citations(targets, index_globs)

    rows = []
    for e in targets:
        b = e["banner"]
        keys = b["status_keys"] if b else set()
        cat = b["category"] if b else None
        pinned = bool(keys & LOCK_STATUSES) or cat in TOP_CATS
        dead = bool(keys & DEAD_STATUSES)
        c = cites[e["rel_proj"]]
        if pinned or c["content"]:
            bucket = "KEEP"
        elif dead:
            bucket = "DELETE"
        else:
            bucket = "DECIDE"

        # 归位目的地（与 lint 同一套 category/目录规则；sub-area 不提 move）
        dest = None
        if cat and not e["sub_area"]:
            expect = CAT_DEST[cat]
            cur = f"docs/{e['first_dir']}/" if e["first_dir"] else "docs/"
            if cur != expect:
                if cat in TOP_CATS:
                    dest = None  # REFERENCE/PLAN 落 snapshot dir：罕见，留人工
                else:
                    dest = expect

        why = []
        if pinned:
            why.append("PINNED（status lock 或 REFERENCE/PLAN）")
        if c["content"]:
            tops = ", ".join(Path(x).name for x in c["content"][:3])
            why.append(f"被内容引用×{len(c['content'])}: {tops}" +
                       ("…" if len(c["content"]) > 3 else ""))
        if dead:
            why.append("status=已了结（" + "/".join(sorted(keys & DEAD_STATUSES)) + "）")
        if bucket == "DELETE" and c["index"]:
            why.append("⚠ 删除前先解链 index×%d: %s" % (
                len(c["index"]), ", ".join(Path(x).name for x in c["index"][:3])))
        if bucket == "DECIDE" and not keys and not c["content"]:
            why.append("孤儿无 status → 人工裁决：pin / 归位 / 删")
        if b is None:
            why.append("无 banner")
        if dest:
            why.append(f"按新规则应归位 `{dest}`")
        if e["sub_area"]:
            why.append(f"sub-area {e['first_dir']}/（不提归位）")

        if bucket == "KEEP":
            action = f"move:{dest}" if dest else "keep"
        elif bucket == "DELETE":
            action = "delete"
        else:
            action = "decide"

        rows.append({
            "file": e["rel_proj"], "bucket": bucket, "category": cat,
            "status": (b["status_raw"] or " / ".join(sorted(keys)) if b else None),
            "pinned": pinned, "content_refs": c["content"], "index_refs": c["index"],
            "why": why, "action": action,
        })
    return rows


GRAMMAR_BLOCK = """\
> **本清单可逐行人工改写后回灌**：`python3 docs/docs_tool.py reap --apply <本文件> [--yes]`
> `--apply` 只解析表格行（以 `|` 开头、首格为反引号路径的行），按最后一格 ACTION 执行：
>
> | ACTION 写法 | 含义 |
> |---|---|
> | `keep` / `keep-in-place` | 原地保留，无操作 |
> | `move:<dest>` | `git mv` 到 `<dest>`；以 `/` 结尾视为目录（保留原文件名），否则为完整目标路径 |
> | `delete` | `git rm`（git 历史可恢复） |
> | `decide` | 尚未裁决 — `--apply` 跳过并计入 skipped |
>
> 路径与 `<dest>` 均相对项目根，且必须落在 `docs/` 内。
> untracked 文件自动降级为普通 move / delete（带警告）。执行前有 dry-run 摘要 + y/N 确认。"""


def cmd_reap(args):
    if args.apply:
        return reap_apply(args)

    index_globs = args.index if args.index else DEFAULT_INDEX_GLOBS
    rows = reap_rows(index_globs)

    if args.json:
        import json
        print(json.dumps(rows, ensure_ascii=False, indent=2))
        return 0

    counts = {"KEEP": 0, "DELETE": 0, "DECIDE": 0}
    for r in rows:
        counts[r["bucket"]] += 1

    lines = [
        "# reap 处置清单（docs/ 存量三档分类）",
        "",
        GRAMMAR_BLOCK,
        "",
        f"扫描 {len(rows)} 个 docs 文件（md/html）— "
        f"🗑 DELETE 候选 {counts['DELETE']} / ❓ DECIDE {counts['DECIDE']} / 🔒 KEEP {counts['KEEP']}。"
        f"引用扫描 root=`{PROJECT_ROOT.name}/`，index globs: "
        + ", ".join(f"`{g}`" for g in index_globs) + "。",
        "",
    ]
    header = _fmt_row(["文件", "bucket", "category", "status", "引用", "说明", "ACTION"])
    sep = _fmt_row(["---"] * 7)
    sections = [("DELETE", "## 一、DELETE 候选（status 已了结 + 无 pin + 无内容引用）"),
                ("DECIDE", "## 二、DECIDE（孤儿 / 无 status，需人工裁决）"),
                ("KEEP", "## 三、KEEP（pinned 或被内容引用；含归位建议）")]
    for bucket, title in sections:
        bucket_rows = [r for r in rows if r["bucket"] == bucket]
        lines += [f"{title} — {len(bucket_rows)}", ""]
        if not bucket_rows:
            lines += ["（无）", ""]
            continue
        lines += [header, sep]
        for r in sorted(bucket_rows, key=lambda r: r["file"]):
            cite = (f"content×{len(r['content_refs'])} / index×{len(r['index_refs'])}")
            lines.append(_fmt_row([
                f"`{r['file']}`", r["bucket"], r["category"] or "—",
                esc_cell(r["status"] or "—", 40), cite,
                esc_cell("; ".join(r["why"]), 150), f"`{r['action']}`",
            ]))
        lines.append("")

    text = "\n".join(lines)
    if args.report:
        out = Path(args.report)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(text, encoding="utf-8")
        print(f"已写 {out} — DELETE {counts['DELETE']} / DECIDE {counts['DECIDE']} / KEEP {counts['KEEP']}")
    else:
        print(text)
    return 0


# ---------------------------------------------------------------- reap --apply

ACTION_RE = re.compile(r"^(keep(-in-place)?|delete|decide|move:(\S+))$")


def parse_report(path):
    """解析（可能被人改过的）处置清单 → [(file_rel, action)]；语法错则报错退出。"""
    items, errors = [], []
    for ln, line in enumerate(Path(path).read_text(encoding="utf-8").splitlines(), 1):
        if not line.lstrip().startswith("|"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) < 2:
            continue
        m = re.match(r"^`([^`]+)`$", cells[0])
        if not m or not m.group(1).startswith("docs/"):
            continue  # 表头 / 分隔行 / 语法说明表
        file_rel = m.group(1)
        raw = cells[-1]
        am = re.search(r"`([^`]+)`", raw)
        action = (am.group(1) if am else raw).strip()
        if not ACTION_RE.match(action):
            errors.append(f"  L{ln}: `{file_rel}` 非法 ACTION: {raw!r}")
            continue
        items.append((file_rel, action))
    if errors:
        print("清单解析失败（修正后重试）：", file=sys.stderr)
        print("\n".join(errors), file=sys.stderr)
        sys.exit(2)
    return items


def reap_apply(args):
    items = parse_report(args.apply)
    if not items:
        print("清单里没有可解析的表格行。", file=sys.stderr)
        return 2

    repo_root = git_repo_root()
    moves, deletes, keeps, decides, problems = [], [], [], [], []
    for file_rel, action in items:
        src = (PROJECT_ROOT / file_rel).resolve()
        try:
            src.relative_to(DOCS)
        except ValueError:
            problems.append(f"{file_rel}: 不在 docs/ 内，拒绝")
            continue
        if action == "decide":
            decides.append(file_rel)
            continue
        if action.startswith("keep"):
            keeps.append(file_rel)
            continue
        if not src.is_file():
            problems.append(f"{file_rel}: 文件不存在")
            continue
        if action == "delete":
            deletes.append((file_rel, src))
        else:  # move:<dest>
            dest = action[len("move:"):]
            dst = (PROJECT_ROOT / dest).resolve()
            if dest.endswith("/") or dst.is_dir():
                dst = dst / src.name
            try:
                dst.relative_to(DOCS)
            except ValueError:
                problems.append(f"{file_rel}: move 目的地 {dest} 不在 docs/ 内，拒绝")
                continue
            if dst.exists():
                problems.append(f"{file_rel}: 目的地已存在 {dst.relative_to(PROJECT_ROOT)}")
                continue
            moves.append((file_rel, src, dst))

    print(f"dry-run 摘要：move {len(moves)} / delete {len(deletes)} / "
          f"keep {len(keeps)} / decide-skipped {len(decides)} / 问题 {len(problems)}")
    for file_rel, _src, dst in moves:
        print(f"  MOVE   {file_rel} -> {dst.relative_to(PROJECT_ROOT).as_posix()}")
    for file_rel, _src in deletes:
        print(f"  DELETE {file_rel}")
    for file_rel in decides:
        print(f"  SKIP（未裁决） {file_rel}")
    for p in problems:
        print(f"  ⚠ {p}")
    if not moves and not deletes:
        print("无可执行操作。")
        return 0 if not problems else 1

    if not args.yes:
        try:
            ans = input(f"执行以上 {len(moves)} 个 move + {len(deletes)} 个 delete? [y/N] ")
        except EOFError:
            ans = ""
        if ans.strip().lower() != "y":
            print("已取消。")
            return 1

    failed = 0

    def run_git(cmd):
        r = subprocess.run(["git", "-C", str(repo_root)] + cmd,
                           capture_output=True, text=True)
        if r.returncode != 0:
            print(f"  ✗ git {' '.join(cmd)}: {r.stderr.strip()}", file=sys.stderr)
        return r.returncode == 0

    for file_rel, src, dst in moves:
        dst.parent.mkdir(parents=True, exist_ok=True)
        if repo_root and git_is_tracked(repo_root, src):
            ok = run_git(["mv", str(src), str(dst)])
        else:
            print(f"  ⚠ {file_rel} untracked，降级普通 move")
            try:
                shutil.move(str(src), str(dst))
                ok = True
            except OSError as e:
                print(f"  ✗ move {file_rel}: {e}", file=sys.stderr)
                ok = False
        failed += 0 if ok else 1
        if ok:
            print(f"  ✓ moved {file_rel}")
    for file_rel, src in deletes:
        if repo_root and git_is_tracked(repo_root, src):
            ok = run_git(["rm", "-f", str(src)])
        else:
            print(f"  ⚠ {file_rel} untracked，降级普通 delete")
            try:
                src.unlink()
                ok = True
            except OSError as e:
                print(f"  ✗ delete {file_rel}: {e}", file=sys.stderr)
                ok = False
        failed += 0 if ok else 1
        if ok:
            print(f"  ✓ deleted {file_rel}")

    print(f"完成：成功 {len(moves) + len(deletes) - failed} / 失败 {failed} / "
          f"decide-skipped {len(decides)}（git 状态自查 `git status`，commit 由人来）")
    return 1 if failed else 0


# ---------------------------------------------------------------- main


def main():
    ap = argparse.ArgumentParser(
        prog="docs_tool.py",
        description="docs/ 毕业制管理 CLI：index / lint / reap（规则见 docs/README.md）")
    sub = ap.add_subparsers(dest="cmd", required=True)

    sub.add_parser("index", help="重新生成 docs/INDEX.md（含工作区 reviews/ 兜底扫描）")

    lp = sub.add_parser("lint", help="命名 / banner / 位置校验；违规 exit 1")
    lp.add_argument("--file", help="只校验单个文件（毕业时用）")

    rp = sub.add_parser("reap", help="存量三档分类 + 处置清单生成 / 执行")
    rp.add_argument("--report", help="清单写到该 md 文件（默认打印 stdout）")
    rp.add_argument("--apply", help="解析处置清单并执行 git mv / git rm")
    rp.add_argument("--yes", action="store_true", help="跳过 y/N 确认（配 --apply）")
    rp.add_argument("--json", action="store_true", help="机器可读输出（不出清单）")
    rp.add_argument("--index", action="append", default=None,
                    help="index/catalog 文件 glob，其引用不算 content citation"
                         "（可重复；缺省取 docs_tool.config.json 的 index_globs，"
                         "再缺省 README.md INDEX.md CLAUDE.md AGENTS.md）")

    args = ap.parse_args()
    if args.cmd == "index":
        return cmd_index(args)
    if args.cmd == "lint":
        return cmd_lint(args)
    return cmd_reap(args)


if __name__ == "__main__":
    sys.exit(main())
