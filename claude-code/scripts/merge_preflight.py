#!/usr/bin/env python3
"""merge_preflight.py — mechanical pre-verify gate for `cd-merge`.

WHY THIS EXISTS
    An adversarial verify pass costs 10-30 minutes. A meaningful share of REJECTs are
    caused by defects a one-second mechanical check catches: a ghost entry left in the
    shared git index, a completion report missing mandatory sections, a commit that swept
    a sibling branch's file, numbers measured against an artifact that was rewritten
    afterwards. This script runs those checks BEFORE the merge lifecycle starts, so a
    card that is certain to be rejected never takes the global merge lock and never burns
    a verify pass.

CONTRACT
    * READ-ONLY. Every git invocation is a query; nothing is staged, committed or reset.
    * Runs without the merge lock, from any cwd, by a human or by CI.
    * Every failure prints a copy-pasteable fix, not just a verdict.
    * Project facts are DERIVED from git (repo root, subdirectory prefix, ignore rules),
      never hardcoded. The only project-side configuration is an optional
      `<conductor_dir>/preflight.json`; its absence is the normal case.

USAGE
    merge_preflight.py <conductor_dir> <branch_id> [options]
    merge_preflight.py --selftest

    --artifact PATH     recompute sha256 for PATH (file or directory tree) and require
                        the digest to appear in the report. Repeatable. This is the hook
                        for cards that land gitignored data products.
    --commit SHA        restrict the commit scan to these commits. Repeatable.
                        Default: auto-discover from the report plus `git log --grep`.
    --strict            treat warnings as failures (exit 1).
    --json              machine-readable output.

EXIT CODES
    0 = pass (warnings allowed unless --strict)   1 = at least one failure
    2 = usage or environment error (cannot judge — treat as "did not run")

OPTIONAL PROJECT CONFIG  <conductor_dir>/preflight.json
    {
      "extra_report_sections": ["..."],   # additional mandatory `## ` sections
      "artifact_paths": ["path/to/product.jsonl"]   # default --artifact values
    }
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

# The nine sections the `cd-complete` report template mandates. Matching is
# prefix-based on the normalized heading, so the template's own longer forms
# ("Artifacts / Files", "Validation / Checks") satisfy the short keys.
REQUIRED_SECTIONS = [
    "Result",
    "Artifacts",
    "Decisions Made Locally",
    "Proposed Global Decisions",
    "Validation",
    "STATE reconcile",
    "Risks",
    "候选不变量",
    "Suggested Merge Note",
]

MERGE_NOTE_SECTION = "Suggested Merge Note"
MERGE_NOTE_WORD_BUDGET = 150

CHECKS = [
    ("staged-ghosts", "shared-index ghosts"),
    ("report-sections", "report sections"),
    ("commit-scope", "commit file scope"),
    ("artifact-digests", "artifact digests"),
    ("invariants-format", "invariants ledger format"),
]

# The invariants ledger is written during merge (admission), and admission is exactly when
# entries accrete clauses. A ledger's own prose discipline can only be self-imposed, and a
# self-imposed rule is not a gate — so preflight runs the project's own ledger checker and
# refuses to proceed while the ledger is out of shape. Every merge passes through here, so
# a violation admitted during merge N blocks merge N+1 at the latest.
#
# Deliberately delegated, never reimplemented here: the format rules — and the capacity
# numbers, which live in the ledger's own header — belong to the project that owns the
# ledger. A second copy in this generic script would drift out of sync and be believed.
# Projects with no ledger, or no checker, are unaffected.
INVARIANTS_GATE = ("docs/docs_tool.py", "invariants")
INVARIANTS_GATE_TIMEOUT = 120
# argparse's own wording when a subparser name is unknown. A project whose tool predates the
# invariants checker rejects the call this way — exit 2, usage on stderr, ledger never read.
# That is the "no checker" case wearing a failure's clothes; see _gate_lacks_subcommand.
ARGPARSE_UNKNOWN_SUBCOMMAND = ("invalid choice", "unrecognized arguments")

HEADING_RE = re.compile(r"^(#{1,6})\s+(.*?)\s*#*\s*$")
COMMENT_RE = re.compile(r"<!--.*?-->", re.DOTALL)
SHA256_RE = re.compile(r"\b[0-9a-f]{64}\b")
# \b on both sides means a token inside a 64-hex sha256 can never match.
# Decimal byte counts are excluded by the trailing SIZE UNIT, not by requiring an a-f
# digit: 4.0% of reps/streaming commits and 5.6% of reps/conductor commits are
# all-digit abbreviations (theory: (10/16)^7 ~ 3.7%), so an a-f requirement silently
# drops ~1 commit in 25 from auto-discovery. Excluding "<n> B" has no false negatives.
COMMITISH_RE = re.compile(
    r"\b[0-9a-f]{7,40}\b(?!\s*(?:[KMGTP]?i?B\b|bytes?\b|字节))")
# Path-ish tokens: slash-bearing paths first (higher precision), then bare filenames
# with an extension. Candidates only count once they resolve to a real file on disk.
PATHISH_RE = re.compile(r"[\w~@.+-]*(?:/[\w~@.+-]+)+|[\w~@+-]+(?:\.[\w+-]+)+")
PLACEHOLDER_RE = re.compile(r"^(?:[-*]\s*)?(?:\.{2,}|…|<[^>]*>|TODO|TBD|N/?A)\s*$", re.IGNORECASE)
TEMPLATE_LITERALS = {
    "3–6 sentences on the outcome.",
    "paths produced or changed",
    "what you ran/verified",
    "decision:",
}
MAX_AUTO_COMMITS = 30


class Finding:
    def __init__(self, check: str, level: str, message: str, fix: list[str] | None = None):
        self.check = check
        self.level = level  # fail | warn | info
        self.message = message
        self.fix = fix or []

    def as_dict(self) -> dict:
        return {"check": self.check, "level": self.level, "message": self.message, "fix": self.fix}


class Env:
    """Everything derived (not configured) about where this project lives."""

    def __init__(self, conductor_dir: Path, branch: str):
        self.conductor_dir = conductor_dir
        self.branch = branch
        self.project_dir = conductor_dir.parent.resolve()
        self.report = conductor_dir / "branches" / branch / "completion-report.md"
        self.brief = conductor_dir / "branches" / branch / "brief.md"
        self.git_root: Path | None = None
        self.prefix = ""  # project_dir relative to git_root, e.g. "subproject/"
        self.conductor_ignored: bool | None = None
        rc, out = git(self.project_dir, "rev-parse", "--show-toplevel")
        if rc == 0 and out.strip():
            self.git_root = Path(out.strip())
            rc, out = git(self.project_dir, "rev-parse", "--show-prefix")
            self.prefix = out.strip() if rc == 0 else ""
            # `--no-index` is mandatory: plain `check-ignore` answers "not ignored" as soon
            # as anything under the path is tracked — which is exactly the case we are
            # trying to detect (records force-added into a gitignored dir).
            rc, _ = git(self.project_dir, "check-ignore", "-q", "--no-index",
                        str(self.conductor_dir))
            self.conductor_ignored = rc == 0


def git(cwd: Path, *args: str) -> tuple[int, str]:
    """Read-only git query. Returns (returncode, stdout)."""
    try:
        proc = subprocess.run(
            ["git", "-C", str(cwd), *args],
            capture_output=True,
            text=True,
            env={**os.environ, "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"},
        )
    except OSError as exc:  # git missing
        return 127, str(exc)
    return proc.returncode, proc.stdout


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def sha256_tree(root: Path) -> tuple[str, int]:
    """Deterministic digest of a directory: sha256 over `<relpath> <filesha>` lines."""
    files = sorted(p for p in root.rglob("*") if p.is_file())
    h = hashlib.sha256()
    for path in files:
        h.update(f"{path.relative_to(root).as_posix()} {sha256_file(path)}\n".encode())
    return h.hexdigest(), len(files)


# --------------------------------------------------------------------------- #
# report parsing
# --------------------------------------------------------------------------- #

def normalize_heading(text: str) -> str:
    return re.sub(r"\s+", " ", text.strip()).lower()


def parse_sections(text: str) -> dict[str, str]:
    """Map normalized `## ` heading -> section body (HTML comments stripped).

    Only `#`/`##` switch context. Deeper headings (`###` and below) are BODY of the
    enclosing `##` section — a report that answers `## Proposed Global Decisions` with
    `### PGD-1` sub-blocks is complete, and must not read as an empty section.
    """
    sections: dict[str, str] = {}
    current: str | None = None
    buf: list[str] = []
    for line in text.splitlines():
        match = HEADING_RE.match(line)
        if match and len(match.group(1)) <= 2:
            if current is not None:
                sections[current] = "\n".join(buf)
            level, title = match.group(1), match.group(2)
            current = normalize_heading(title) if len(level) == 2 else None
            buf = []
            continue
        if current is not None:
            buf.append(line)
    if current is not None:
        sections[current] = "\n".join(buf)
    return {k: COMMENT_RE.sub("", v) for k, v in sections.items()}


def find_section(sections: dict[str, str], required: str) -> str | None:
    key = normalize_heading(required)
    for heading, body in sections.items():
        if heading.startswith(key):
            return body
    return None


def is_placeholder(body: str) -> bool:
    lines = [ln.strip() for ln in body.splitlines() if ln.strip()]
    if not lines:
        return True
    return all(
        PLACEHOLDER_RE.match(ln) or normalize_heading(ln).strip("-* ") in TEMPLATE_LITERALS
        for ln in lines
    )


def count_words(body: str) -> tuple[int, int, int]:
    """(latin_words, cjk_chars, estimated_words). CJK counts 1.5 chars per word."""
    latin = len(re.findall(r"[A-Za-z0-9][A-Za-z0-9'’\-]*", body))
    cjk = len(re.findall(r"[㐀-鿿぀-ヿ＀-￯]", body))
    return latin, cjk, latin + round(cjk / 1.5)


# --------------------------------------------------------------------------- #
# checks
# --------------------------------------------------------------------------- #

def check_staged_ghosts(env: Env) -> list[Finding]:
    check = "staged-ghosts"
    if env.git_root is None:
        return [Finding(check, "warn", "not a git worktree — index check skipped")]
    rc, out = git(env.project_dir, "status", "--porcelain", "--untracked-files=no")
    if rc != 0:
        return [Finding(check, "warn", "`git status` failed — index check skipped")]
    ghosts = [ln for ln in out.splitlines() if ln[:1] == "A"]
    if not ghosts:
        return [Finding(check, "info", "no `A*` entries in the shared index")]
    paths = [ln[3:].strip().strip('"') for ln in ghosts]
    fix = [f"git -C {env.git_root} reset -- {json.dumps(p, ensure_ascii=False)}" for p in paths]
    fix.append("# `reset` only unstages; worktree content is untouched.")
    fix.append(
        "# Root cause: a staged path in a SHARED index is unowned — the next `git commit`"
    )
    fix.append("# from any branch sweeps it. Scope the range on the COMMIT, not on `git add`:")
    prefix_hint = f"{env.prefix}<path>" if env.prefix else "<path>"
    fix.append(f"#   git -C {env.git_root} commit -m '<msg>' -- {prefix_hint}")
    if env.prefix:
        fix.append(
            f"# This project lives in a subdirectory: committed paths MUST carry the"
            f" `{env.prefix}` prefix, or git records a ghost at the repo root."
        )
    return [
        Finding(
            check,
            "fail",
            f"{len(ghosts)} staged `A*` entry/entries in the shared index:\n"
            + "\n".join(f"    {ln}" for ln in ghosts),
            fix,
        )
    ]


def check_report_sections(env: Env, extra: list[str]) -> list[Finding]:
    check = "report-sections"
    text = env.report.read_text(encoding="utf-8", errors="replace")
    sections = parse_sections(text)
    required = REQUIRED_SECTIONS + [s for s in extra if s not in REQUIRED_SECTIONS]
    missing, placeholder = [], []
    for name in required:
        body = find_section(sections, name)
        if body is None:
            missing.append(name)
        elif is_placeholder(body):
            placeholder.append(name)

    findings: list[Finding] = []
    if missing:
        fix = [f"# add to {env.report}:"] + [f"## {name}" for name in missing]
        if "候选不变量" in missing:
            fix.append("# `候选不变量` may be `- 无` — but write the reason, never omit the section.")
        findings.append(
            Finding(check, "fail", f"{len(missing)} mandatory section(s) missing: "
                    + ", ".join(missing), fix)
        )
    if placeholder:
        findings.append(
            Finding(
                check,
                "warn",
                "section(s) present but empty / still template placeholder: "
                + ", ".join(placeholder),
                [f"# answer each explicitly in {env.report}; a placeholder is an incomplete report"],
            )
        )
    if not missing and not placeholder:
        findings.append(Finding(check, "info", f"all {len(required)} mandatory sections answered"))

    note = find_section(sections, MERGE_NOTE_SECTION)
    if note is not None and not is_placeholder(note):
        latin, cjk, est = count_words(note)
        detail = f"latin_words={latin} cjk_chars={cjk} estimated_words={est}"
        if est > MERGE_NOTE_WORD_BUDGET:
            findings.append(
                Finding(
                    check,
                    "warn",
                    f"Suggested Merge Note over the {MERGE_NOTE_WORD_BUDGET}-word archive"
                    f" budget ({detail}; CJK counted at 1.5 chars/word)",
                    ["# compress the note, or record in the verdict that the overrun is accepted"],
                )
            )
        else:
            findings.append(Finding(check, "info", f"merge note within budget ({detail})"))
    return findings


def discover_commits(env: Env, report_text: str, explicit: list[str]) -> tuple[list[str], list[Finding]]:
    findings: list[Finding] = []
    if env.git_root is None:
        return [], [Finding("commit-scope", "warn", "not a git worktree — commit scan skipped")]

    def resolve(token: str) -> str | None:
        rc, out = git(env.project_dir, "rev-parse", "--verify", "--quiet", f"{token}^{{commit}}")
        return out.strip() if rc == 0 and out.strip() else None

    if explicit:
        resolved = []
        for token in explicit:
            full = resolve(token)
            if full is None:
                findings.append(
                    Finding("commit-scope", "fail", f"--commit {token} does not resolve to a commit",
                            [f"git -C {env.git_root} log --oneline -5   # find the real sha"])
                )
            else:
                resolved.append(full)
        return resolved, findings

    # A card's own commits belong in `## Artifacts / Files`. Scanning the whole report instead
    # attributes every CITED commit to this card — reports quote sibling cards' commits as
    # evidence all the time, and those files then look like a sweep.
    artifacts = find_section(parse_sections(report_text), "Artifacts")
    declared: set[str] = set()
    if artifacts:
        unresolved = []
        for token in dict.fromkeys(COMMITISH_RE.findall(artifacts)):
            full = resolve(token)
            if full:
                declared.add(full)
            else:
                unresolved.append(token)
        if unresolved:
            findings.append(
                Finding("commit-scope", "warn",
                        "the report's artifact list names commit(s) that do not exist in this "
                        f"repository: {', '.join(unresolved)}",
                        ["# a card that commits to ANOTHER repo cannot be scanned from here —",
                         "# check that repo's `git show --stat` by hand, and say which repo the",
                         "# report means; otherwise these are typos"])
            )
    grepped: set[str] = set()
    rc, out = git(env.project_dir, "log", f"--grep={env.branch}", "--format=%H", "-n", "50")
    if rc == 0:
        grepped = {ln.strip() for ln in out.splitlines() if ln.strip()}

    # A commit that merely MENTIONS the branch id may belong to a sibling branch ("responds
    # to CD-131"). When the report names its own commits, those are authoritative and the
    # grep-only extras are reported for attribution instead of being scanned as this
    # branch's work — otherwise every sibling reference produces a phantom sweep warning.
    if declared:
        extra = sorted(grepped - declared)
        if extra:
            names = []
            for sha in extra:
                _, subject = git(env.project_dir, "show", "-s", "--format=%h %s", sha)
                names.append(f"    {subject.strip()}")
            findings.append(
                Finding("commit-scope", "warn",
                        f"{len(extra)} commit(s) mention {env.branch} but the report does not "
                        f"name them:\n" + "\n".join(names),
                        ["# either they are this branch's and the report is incomplete, or they",
                         "# belong to a sibling branch that referenced this one — decide which,",
                         "# then re-run with --commit <sha> ... to scope the scan explicitly"])
            )
        candidates = declared
    elif artifacts and COMMITISH_RE.search(artifacts):
        # It named commits; none of them are here. Guessing from `--grep` would substitute
        # someone else's work for the card's, which is worse than saying "cannot scan".
        candidates = set()
    else:
        candidates = grepped
        if candidates:
            findings.append(
                Finding("commit-scope", "warn",
                        f"the report's artifact list names no commit; scanning "
                        f"{len(candidates)} commit(s) whose message mentions {env.branch} "
                        f"(attribution unverified)",
                        ["# list the card's commits under `## Artifacts / Files` so attribution",
                         "# is not guessed from commit messages"])
            )
    if not candidates:
        if not findings:  # the cross-repo / no-name cases already said why
            findings.append(
                Finding("commit-scope", "warn",
                        "no commits found (the report names none, and no commit message mentions "
                        f"{env.branch})",
                        ["# if the card did commit, re-run with:  --commit <sha> [--commit <sha>]",
                         "# if the card intentionally committed nothing, say so in the report"])
            )
        return [], findings
    ordered: list[tuple[str, str]] = []
    for sha in candidates:
        rc, out = git(env.project_dir, "show", "-s", "--format=%ct", sha)
        ordered.append((out.strip() or "0", sha))
    ordered.sort()
    shas = [sha for _, sha in ordered][-MAX_AUTO_COMMITS:]
    return shas, findings


def check_commit_scope(env: Env, report_text: str, explicit: list[str]) -> list[Finding]:
    check = "commit-scope"
    shas, findings = discover_commits(env, report_text, explicit)
    for sha in shas:
        rc, out = git(env.project_dir, "show", "-s", "--format=%h %s", sha)
        subject = out.strip()
        rc, out = git(env.project_dir, "show", "--pretty=format:", "--name-only", sha)
        files = [ln.strip() for ln in out.splitlines() if ln.strip()]
        listing = "\n".join(f"    {f}" for f in files) or "    (no files)"
        findings.append(Finding(check, "info", f"{subject} — {len(files)} file(s):\n{listing}"))

        outside = [f for f in files if env.prefix and not f.startswith(env.prefix)]
        if outside:
            findings.append(
                Finding(check, "warn",
                        f"{sha[:7]} touches {len(outside)} path(s) outside this project's "
                        f"`{env.prefix}` subtree:\n" + "\n".join(f"    {f}" for f in outside),
                        [f"git -C {env.git_root} show --stat {sha}",
                         "# confirm each is intentional; a missing subdirectory prefix looks"
                         " exactly like this"])
            )
        conductor_rel = os.path.relpath(env.conductor_dir.resolve(), env.git_root)
        in_conductor = [f for f in files if f.startswith(conductor_rel.rstrip("/") + "/")]
        if in_conductor and env.conductor_ignored:
            findings.append(
                Finding(check, "fail",
                        f"{sha[:7]} commits {len(in_conductor)} path(s) under the gitignored "
                        f"conductor dir:\n" + "\n".join(f"    {f}" for f in in_conductor),
                        [f"# `{conductor_rel}` is gitignored: these files can only have been",
                         "# force-added. Rewrite the commit range without them."])
            )
        undeclared = [
            f for f in files
            if f not in report_text and os.path.basename(f) not in report_text
        ]
        if undeclared:
            # Deliberately INFO, not WARN: a good report may summarize ("six call sites
            # migrated") instead of listing every file, so "not named" is a pointer for the
            # human/verifier, not a defect. Turning it into a verdict manufactures false reds.
            findings.append(
                Finding(check, "info",
                        f"{sha[:7]}: {len(undeclared)} of these file(s) are not named in the "
                        f"report — check ownership against sibling branches:\n"
                        + "\n".join(f"    {f}" for f in undeclared))
            )
    return findings


def resolve_artifact(env: Env, raw: str) -> Path | None:
    """Resolve a report/CLI path. Project dir first so the answer does not depend on cwd."""
    if os.path.isabs(raw):
        path = Path(raw)
        return path if path.exists() else None
    for base in (env.project_dir, env.git_root or env.project_dir, Path.cwd()):
        candidate = (base / raw).resolve()
        if candidate.exists():
            return candidate
    return None


def check_artifact_digests(env: Env, report_text: str, artifacts: list[str]) -> list[Finding]:
    check = "artifact-digests"
    findings: list[Finding] = []

    for raw in artifacts:
        path = resolve_artifact(env, raw)
        if path is None:
            findings.append(
                Finding(check, "fail", f"--artifact {raw}: not found on disk",
                        ["# a report claiming an artifact that is not on disk is a fabricated"
                         " deliverable", f"ls -l {raw}"])
            )
            continue
        if path.is_dir():
            digest, count = sha256_tree(path)
            what = f"tree digest over {count} file(s)"
        else:
            digest, what = sha256_file(path), "file digest"
        if digest in report_text:
            findings.append(Finding(check, "info", f"{raw}: {digest} ({what}) — declared in report"))
        else:
            findings.append(
                Finding(check, "fail",
                        f"{raw}: on-disk {what} is {digest}, which appears NOWHERE in the report",
                        ["# the report's numbers were measured against a DIFFERENT object than",
                         "# the one on disk now. Gitignored products change invisibly to",
                         "# `git status`. Re-measure against the current object and lock every",
                         "# number in the report to this digest:",
                         f"sha256sum {raw}"])
            )

    declared = set(SHA256_RE.findall(report_text))
    paired = 0
    for line in report_text.splitlines():
        digests = SHA256_RE.findall(line)
        if not digests:
            continue
        tokens = [t.strip("`'\"(),;:") for t in PATHISH_RE.findall(line)]
        for candidate in sorted(tokens, key=lambda t: ("/" not in t, -len(t))):
            path = resolve_artifact(env, candidate)
            if path is None or not path.is_file():
                continue
            actual = sha256_file(path)
            paired += 1
            if actual in digests:
                findings.append(Finding(check, "info", f"{candidate}: declared digest matches disk"))
            else:
                findings.append(
                    Finding(check, "fail",
                            f"{candidate}: report declares {digests[0]} on the same line but the"
                            f" file hashes to {actual}",
                            ["# evidence and object are not from the same moment — re-measure",
                             f"sha256sum {candidate}",
                             "# if that digest belongs to a DIFFERENT object, put it on the same",
                             "# line as its own path so the pairing is unambiguous"])
                )
            break

    if not artifacts and not paired:
        hint = (f"{len(declared)} digest(s) declared in the report, none paired with a"
                " resolvable path on the same line") if declared else "no digests declared"
        findings.append(
            Finding(check, "info",
                    f"no artifact digest reconciled ({hint})",
                    ["# MANDATORY for any card that writes a gitignored data product:",
                     "#   merge_preflight.py <conductor_dir> <branch> --artifact <product path>"])
        )
    return findings


# --------------------------------------------------------------------------- #
# driver
# --------------------------------------------------------------------------- #

def load_config(conductor_dir: Path) -> tuple[dict, list[Finding]]:
    path = conductor_dir / "preflight.json"
    if not path.is_file():
        return {}, []
    try:
        config = json.loads(path.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError) as exc:
        return {}, [Finding("config", "fail", f"{path}: unreadable ({exc})",
                            ["# fix the JSON, or delete the file to fall back to defaults"])]
    known = {"extra_report_sections", "artifact_paths"}
    unknown = sorted(set(config) - known)
    findings = []
    if unknown:
        findings.append(Finding("config", "warn",
                                f"{path}: unknown key(s) ignored: {', '.join(unknown)}",
                                [f"# supported keys: {', '.join(sorted(known))}"]))
    return config, findings


def _gate_lacks_subcommand(proc: "subprocess.CompletedProcess[str]") -> bool:
    """True when the checker rejected the subcommand name rather than judging the ledger."""
    if proc.returncode != 2:
        return False
    out = (proc.stderr or "") + (proc.stdout or "")
    return INVARIANTS_GATE[1] in out and any(m in out for m in ARGPARSE_UNKNOWN_SUBCOMMAND)


def check_invariants_format(env: Env) -> list[Finding]:
    """Run the project's own invariants-ledger checker; a red ledger blocks the merge."""
    check = "invariants-format"
    ledger = env.conductor_dir / "INVARIANTS.md"
    if not ledger.is_file():
        return [Finding(check, "info", "no INVARIANTS.md — project keeps no ledger")]
    gate = env.project_dir / INVARIANTS_GATE[0]
    if not gate.is_file():
        return [Finding(check, "info",
                        f"ledger present but {INVARIANTS_GATE[0]} is not — format unchecked")]
    try:
        proc = subprocess.run([sys.executable, str(gate), INVARIANTS_GATE[1]],
                              cwd=env.project_dir, capture_output=True, text=True,
                              timeout=INVARIANTS_GATE_TIMEOUT)
    except (OSError, subprocess.SubprocessError) as exc:
        return [Finding(check, "warn", f"could not run {INVARIANTS_GATE[0]}: {exc}")]
    if proc.returncode == 0:
        return [Finding(check, "info", "ledger within its declared limits, no self-referential edit history")]
    # Surface the checker's own violation lines: the fix belongs to the tool that knows the
    # rule, and echoing the verdict alone would send the reader looking for the reason.
    detail = [ln for ln in proc.stdout.splitlines() if ln.startswith("- [")]
    # A tool that exists but does not implement the subcommand is the "no checker" case, not a
    # red ledger: argparse rejects the unknown name before any ledger is read, so there is no
    # verdict to report. Without this branch such a project fails EVERY merge on a check that
    # never ran — the exact opposite of "projects with no checker are unaffected".
    if not detail and _gate_lacks_subcommand(proc):
        return [Finding(check, "info",
                        f"ledger present but {INVARIANTS_GATE[0]} does not implement "
                        f"`{INVARIANTS_GATE[1]}` — format unchecked")]
    return [Finding(check, "fail",
                    f"{ledger} violates its own prose discipline ({len(detail) or '?'} finding(s))",
                    detail + [f"# full output: python3 {INVARIANTS_GATE[0]} {INVARIANTS_GATE[1]}"])]


def preflight(conductor_dir: Path, branch: str, artifacts: list[str],
              commits: list[str]) -> tuple[list[Finding], Env]:
    env = Env(conductor_dir, branch)
    findings: list[Finding] = []

    if not conductor_dir.is_dir():
        raise Usage(f"conductor dir not found: {conductor_dir}")
    if not env.brief.is_file():
        findings.append(Finding("report-sections", "warn", f"brief not found: {env.brief}"))
    if not env.report.is_file():
        findings.append(
            Finding("report-sections", "fail", f"completion report not found: {env.report}",
                    [f"# the branch has not reported yet; run /conductor-cc:cd-complete in {branch}"])
        )
        return findings, env

    config, config_findings = load_config(conductor_dir)
    findings += config_findings
    report_text = env.report.read_text(encoding="utf-8", errors="replace")

    findings += check_staged_ghosts(env)
    findings += check_report_sections(env, list(config.get("extra_report_sections") or []))
    findings += check_commit_scope(env, report_text, commits)
    findings += check_artifact_digests(
        env, report_text, artifacts or list(config.get("artifact_paths") or [])
    )
    findings += check_invariants_format(env)
    return findings, env


class Usage(Exception):
    pass


LEVEL_MARK = {"fail": "🔴 FAIL", "warn": "🟡 WARN", "info": "✅ ok"}


def render(findings: list[Finding], env: Env, branch: str, strict: bool) -> str:
    fails = [f for f in findings if f.level == "fail"]
    warns = [f for f in findings if f.level == "warn"]
    out = [f"=== cd-merge preflight — {branch} ===",
           f"report : {env.report}",
           f"repo   : {env.git_root or '(not a git worktree)'}"
           + (f"   subtree: {env.prefix}" if env.prefix else "")]
    out.append("")
    for check, title in CHECKS:
        group = [f for f in findings if f.check == check]
        level = "fail" if any(f.level == "fail" for f in group) else (
            "warn" if any(f.level == "warn" for f in group) else "info")
        out.append(f"[{title}] {LEVEL_MARK[level]}")
        for finding in group:
            out.append(f"  {LEVEL_MARK[finding.level].split()[0]} {finding.message}")
            for line in finding.fix:
                out.append(f"      {line}")
        out.append("")
    for finding in [f for f in findings if f.check == "config"]:
        out.append(f"[config] {LEVEL_MARK[finding.level].split()[0]} {finding.message}")
        for line in finding.fix:
            out.append(f"      {line}")
    blocked = bool(fails) or (strict and bool(warns))
    verdict = "FAIL" if blocked else ("PASS (with warnings)" if warns else "PASS")
    out.append(f"VERDICT: {verdict} — {len(fails)} fail / {len(warns)} warn")
    if blocked:
        out.append("Do NOT begin-merge, do NOT spawn the verifier: send the fixes above back to "
                   "the branch. No lock was taken, so no abort-merge is needed.")
    else:
        out.append("Mechanical gate clear. Proceed to begin-merge + adversarial verify; the "
                   "verifier need not repeat these checks, only the judgement ones.")
    return "\n".join(out)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(add_help=True, description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("conductor_dir", nargs="?")
    parser.add_argument("branch_id", nargs="?")
    parser.add_argument("--artifact", action="append", default=[])
    parser.add_argument("--commit", action="append", default=[])
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args(argv[1:])

    if args.selftest:
        return selftest()
    if not args.conductor_dir or not args.branch_id:
        parser.print_usage(sys.stderr)
        print("error: conductor_dir and branch_id are required (or use --selftest)",
              file=sys.stderr)
        return 2

    try:
        findings, env = preflight(Path(args.conductor_dir), args.branch_id,
                                 args.artifact, args.commit)
    except Usage as exc:
        print(f"merge_preflight.py: {exc}", file=sys.stderr)
        return 2

    fails = [f for f in findings if f.level == "fail"]
    warns = [f for f in findings if f.level == "warn"]
    if args.json:
        print(json.dumps({"branch": args.branch_id,
                          "blocked": bool(fails) or (args.strict and bool(warns)),
                          "fails": len(fails), "warns": len(warns),
                          "findings": [f.as_dict() for f in findings]},
                         ensure_ascii=False, indent=2))
    else:
        print(render(findings, env, args.branch_id, args.strict))
    return 1 if (fails or (args.strict and warns)) else 0


# --------------------------------------------------------------------------- #
# selftest — every check must be provably able to go red
# --------------------------------------------------------------------------- #

GOOD_REPORT = """# Completion Report: CD-999 — fixture

## Result
It did the thing, and the thing is verifiable.

## Artifacts / Files
- product.jsonl
- src/tool.py

## Decisions Made Locally
- picked the boring option

## Proposed Global Decisions
- none

## Validation / Checks
- ran the gate; 3/3

## STATE reconcile
- 触及的 STATE 面：未触及
- 是否已同步：N/A

## Risks
- none known

## 候选不变量
- 无（本卡只落代码，无跨分支稳定经验）

## Suggested Merge Note
Fixture card. Landed one product file and one script, gate green.
"""


def _git(cwd: Path, *args: str) -> None:
    env = {**os.environ, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null",
           "GIT_TERMINAL_PROMPT": "0"}
    subprocess.run(["git", "-C", str(cwd), "-c", "core.hooksPath=/dev/null",
                    "-c", "user.name=preflight selftest",
                    "-c", "user.email=preflight@example.invalid",
                    "-c", "commit.gpgsign=false", *args],
                   check=True, capture_output=True, text=True, env=env)


def _fixture(root: Path, report: str = GOOD_REPORT, *, subdir: str = "proj",
             extra_files: dict[str, str] | None = None,
             force_files: list[str] | None = None,
             declare_commit: bool = True) -> Path:
    """Build a git repo with a project subdir, a conductor dir, a report and a product.

    `extra_files` / `force_files` ride along in the card's OWN commit — that is how a real
    sweep happens (the branch's commit carries a file it does not own). `declare_commit`
    writes that commit's sha into the report, which is what a complete report does.
    """
    _git_init(root)
    project = root / subdir
    (project / ".conductor" / "branches" / "CD-999").mkdir(parents=True)
    (project / ".conductor" / "branches" / "CD-999" / "brief.md").write_text("# Brief\n")
    report_path = project / ".conductor" / "branches" / "CD-999" / "completion-report.md"
    report_path.write_text(report)
    (project / "product.jsonl").write_text('{"row": 1}\n')
    (project / "src").mkdir()
    (project / "src" / "tool.py").write_text("print('hi')\n")
    ignore_line = ".conductor/" if subdir == "." else f"{subdir}/.conductor/"
    (root / ".gitignore").write_text(f"{ignore_line}\n")
    # Two commits on purpose: repo scaffolding lands in a commit the branch does not own
    # (no branch id in the subject, not referenced by the report), so commit discovery
    # picks up only the card's own commit — as it does in a real shared worktree.
    _git(root, "add", ".gitignore")
    _git(root, "commit", "-q", "-m", "chore: repo scaffolding")
    paths = [f"{subdir}/product.jsonl", f"{subdir}/src/tool.py"]
    for rel, content in (extra_files or {}).items():
        (root / rel).parent.mkdir(parents=True, exist_ok=True)
        (root / rel).write_text(content)
        paths.append(rel)
    _git(root, "add", *paths)
    for rel in force_files or []:
        _git(root, "add", "-f", rel)
    _git(root, "commit", "-q", "-m", "fixture: land product and tool (CD-999)")
    if declare_commit:
        _, sha = git(root, "rev-parse", "--short", "HEAD")
        report_path.write_text(report.replace(
            "## Artifacts / Files\n", f"## Artifacts / Files\n- commit {sha.strip()}\n", 1))
    return project / ".conductor"


def _git_init(root: Path) -> None:
    root.mkdir(parents=True, exist_ok=True)
    _git(root, "init", "-q", "-b", "main", ".")


def _levels(findings: list[Finding], check: str) -> set[str]:
    return {f.level for f in findings if f.check == check}


def selftest() -> int:
    """Counterexample suite: each case asserts a specific check goes red (or stays green).

    A check that can never fire is as useless as a false positive, so every check owns at
    least one fixture that MUST turn it red, and the clean fixture must stay green.
    """
    cases: list[tuple[str, callable]] = []

    def case(name):
        def deco(fn):
            cases.append((name, fn))
            return fn
        return deco

    @case("clean fixture is green")
    def _(root: Path):
        cd = _fixture(root)
        findings, _env = preflight(cd, "CD-999", [], [])
        assert not [f for f in findings if f.level == "fail"], _dump(findings)
        assert not [f for f in findings if f.level == "warn"], _dump(findings)

    @case("staged ghost (A) turns index check red")
    def _(root: Path):
        cd = _fixture(root)
        (root / "ghost.md").write_text("stray\n")
        _git(root, "add", "ghost.md")
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "fail" in _levels(findings, "staged-ghosts"), _dump(findings)
        assert any("reset --" in ln for f in findings for ln in f.fix), "no copyable fix"

    @case("added-then-deleted ghost (AD) turns index check red")
    def _(root: Path):
        cd = _fixture(root)
        (root / "ghost.md").write_text("stray\n")
        _git(root, "add", "ghost.md")
        (root / "ghost.md").unlink()
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "fail" in _levels(findings, "staged-ghosts"), _dump(findings)

    @case("unstaged modification alone stays green")
    def _(root: Path):
        cd = _fixture(root)
        (root / "proj" / "src" / "tool.py").write_text("print('edited')\n")
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "fail" not in _levels(findings, "staged-ghosts"), _dump(findings)

    @case("missing sections turn report check red")
    def _(root: Path):
        stripped = GOOD_REPORT.split("## Risks")[0]
        cd = _fixture(root, report=stripped)
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "fail" in _levels(findings, "report-sections"), _dump(findings)
        msg = " ".join(f.message for f in findings if f.level == "fail")
        for name in ("Risks", "候选不变量", "Suggested Merge Note"):
            assert name in msg, f"{name} not named in {msg}"

    @case("template heading variants are accepted (no false red)")
    def _(root: Path):
        cd = _fixture(root)
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "fail" not in _levels(findings, "report-sections"), _dump(findings)

    @case("section answered with ### sub-blocks is not a false placeholder")
    def _(root: Path):
        report = GOOD_REPORT.replace(
            "## Proposed Global Decisions\n- none",
            "## Proposed Global Decisions\n\n### PGD-1 — a real decision\n"
            "- Scope affected: everything\n- Recommended disposition: needs_user")
        cd = _fixture(root, report=report)
        findings, _env = preflight(cd, "CD-999", [], [])
        assert not [f for f in findings if f.level in {"fail", "warn"}], _dump(findings)

    @case("placeholder-only section warns")
    def _(root: Path):
        report = GOOD_REPORT.replace("- none known", "- ...")
        cd = _fixture(root, report=report)
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "warn" in _levels(findings, "report-sections"), _dump(findings)

    @case("empty 候选不变量 warns instead of passing silently")
    def _(root: Path):
        report = GOOD_REPORT.replace("- 无（本卡只落代码，无跨分支稳定经验）", "")
        cd = _fixture(root, report=report)
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "warn" in _levels(findings, "report-sections"), _dump(findings)

    @case("over-long merge note warns")
    def _(root: Path):
        report = GOOD_REPORT.replace(
            "Fixture card. Landed one product file and one script, gate green.",
            " ".join(["word"] * 200))
        cd = _fixture(root, report=report)
        findings, _env = preflight(cd, "CD-999", [], [])
        assert any("Merge Note over" in f.message for f in findings), _dump(findings)

    @case("commit touching a file the report never names is surfaced (as a pointer)")
    def _(root: Path):
        cd = _fixture(root, extra_files={"proj/sibling_owned.md": "someone else's file\n"})
        findings, _env = preflight(cd, "CD-999", [], [])
        assert any("sibling_owned.md" in f.message and "not named in the report" in f.message
                   for f in findings), _dump(findings)
        # a summarizing report is not a defect: this must not colour the verdict
        assert not [f for f in findings if f.level == "fail"], _dump(findings)

    @case("commit outside the project subtree warns")
    def _(root: Path):
        cd = _fixture(root, extra_files={"outside.md": "wrong prefix\n"})
        findings, _env = preflight(cd, "CD-999", [], [])
        assert any("outside this project" in f.message for f in findings), _dump(findings)

    @case("commit under a gitignored conductor dir fails")
    def _(root: Path):
        cd = _fixture(root, force_files=["proj/.conductor/branches/CD-999/brief.md"])
        findings, _env = preflight(cd, "CD-999", [], [])
        assert any("gitignored conductor dir" in f.message and f.level == "fail"
                   for f in findings), _dump(findings)

    @case("a sibling commit merely mentioning the branch is flagged, not scanned as ours")
    def _(root: Path):
        cd = _fixture(root)
        (root / "proj" / "sibling_file.md").write_text("owned by another branch\n")
        _git(root, "add", "proj/sibling_file.md")
        _git(root, "commit", "-q", "-m", "docs: respond to the CD-999 family of traps")
        findings, _env = preflight(cd, "CD-999", [], [])
        assert any("does not name them" in f.message for f in findings), _dump(findings)
        assert not any("sibling_file.md" in f.message for f in findings), \
            "sibling commit was scanned as ours: " + _dump(findings)

    @case("report naming no commit warns instead of guessing silently")
    def _(root: Path):
        cd = _fixture(root, declare_commit=False)
        findings, _env = preflight(cd, "CD-999", [], [])
        assert any("names no commit" in f.message for f in findings), _dump(findings)

    @case("a commit CITED as evidence elsewhere in the report is not attributed to this card")
    def _(root: Path):
        cd = _fixture(root)
        (root / "proj" / "someone_elses.md").write_text("another card's file\n")
        _git(root, "add", "proj/someone_elses.md")
        _git(root, "commit", "-q", "-m", "another card's work")
        _, foreign = git(root, "rev-parse", "--short", "HEAD")
        report = (cd / "branches" / "CD-999" / "completion-report.md").read_text()
        # cited under Validation, exactly how reports quote sibling cards as evidence
        (cd / "branches" / "CD-999" / "completion-report.md").write_text(report.replace(
            "## Validation / Checks", f"## Validation / Checks\n- compared against {foreign.strip()}"))
        findings, _env = preflight(cd, "CD-999", [], [])
        assert not any("someone_elses.md" in f.message for f in findings), \
            "a cited commit was scanned as this card's: " + _dump(findings)

    @case("artifact list naming commits from another repo says so instead of guessing")
    def _(root: Path):
        report = GOOD_REPORT.replace("## Artifacts / Files\n",
                                     "## Artifacts / Files\n- commit deadbee (other repo)\n", 1)
        cd = _fixture(root, report=report, declare_commit=False)
        findings, _env = preflight(cd, "CD-999", [], [])
        assert any("do not exist in this repository" in f.message for f in findings), _dump(findings)
        # must NOT fall back to grep and scan the fixture commit as this card's
        assert not any("product.jsonl" in f.message and "file(s):" in f.message
                       for f in findings), "fell back to guessing: " + _dump(findings)

    @case("an ALL-DIGIT abbreviated sha is still discovered")
    def _(root: Path):
        # ~4% of real commits abbreviate to digits only ((10/16)^7). An earlier fix
        # excluded byte counts by demanding an a-f digit, which silently dropped those
        # commits from auto-discovery — this case is what makes that shortcut fail.
        cd = _fixture(root, declare_commit=False)
        sha = ""
        for i in range(400):                      # walk commits until one is all-digit
            (root / "proj" / "src" / "tool.py").write_text(f"print({i})\n")
            _git(root, "commit", "-q", "-am", f"bump {i}")
            _, short = git(root, "rev-parse", "--short", "HEAD")
            if short.strip().isdigit():
                sha = short.strip()
                break
        assert sha, "no all-digit short sha in 400 commits — rerun; this is probabilistic"
        report = (cd / "branches" / "CD-999" / "completion-report.md").read_text()
        (cd / "branches" / "CD-999" / "completion-report.md").write_text(
            report.replace("## Artifacts / Files\n",
                           f"## Artifacts / Files\n- commit {sha}\n", 1))
        findings, _env = preflight(cd, "CD-999", [], [])
        # Assert on the ATTRIBUTION MECHANISM, not the outcome: when the sha is not
        # recognised the code silently falls back to `git log --grep`, which lists the
        # same files — so asserting "tool.py appears" passes either way and proves nothing.
        assert not any("names no commit" in f.message for f in findings), \
            f"all-digit sha {sha} was not seen as a commit, so attribution fell back to " \
            "guessing: " + _dump(findings)
        assert not any("do not exist in this repository" in f.message for f in findings), \
            f"all-digit sha {sha} was not recognised as a commit: " + _dump(findings)
        assert any("tool.py" in f.message for f in findings), \
            f"all-digit sha {sha} resolved but its files were not listed: " + _dump(findings)

    @case("artifact byte count is not a commit, while a real sha still is")
    def _(root: Path):
        report = GOOD_REPORT.replace(
            "- product.jsonl", "- docs/INDEX.md (1054740 B)\n- product.jsonl")
        cd = _fixture(root, report=report)
        findings, _env = preflight(cd, "CD-999", [], [])
        assert not any("1054740" in f.message for f in findings), _dump(findings)
        assert not [f for f in findings if f.level in {"fail", "warn"}], _dump(findings)

    @case("unresolvable --commit fails")
    def _(root: Path):
        cd = _fixture(root)
        findings, _env = preflight(cd, "CD-999", [], ["deadbee"])
        assert "fail" in _levels(findings, "commit-scope"), _dump(findings)

    @case("--artifact digest absent from report fails")
    def _(root: Path):
        cd = _fixture(root)
        findings, _env = preflight(cd, "CD-999", ["product.jsonl"], [])
        assert "fail" in _levels(findings, "artifact-digests"), _dump(findings)
        assert any("sha256sum" in ln for f in findings for ln in f.fix), "no copyable fix"

    @case("--artifact digest present in report passes")
    def _(root: Path):
        cd = _fixture(root)
        product = cd.parent / "product.jsonl"
        report = GOOD_REPORT.replace("- product.jsonl",
                                     f"- product.jsonl (sha256 {sha256_file(product)})")
        (cd / "branches" / "CD-999" / "completion-report.md").write_text(report)
        findings, _env = preflight(cd, "CD-999", ["product.jsonl"], [])
        assert "fail" not in _levels(findings, "artifact-digests"), _dump(findings)

    @case("artifact rewritten after the report was measured fails")
    def _(root: Path):
        cd = _fixture(root)
        product = cd.parent / "product.jsonl"
        report = GOOD_REPORT.replace("- product.jsonl",
                                     f"- product.jsonl (sha256 {sha256_file(product)})")
        (cd / "branches" / "CD-999" / "completion-report.md").write_text(report)
        product.write_text('{"row": 1}\n{"row": 2}\n')  # gitignored-style silent rewrite
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "fail" in _levels(findings, "artifact-digests"), _dump(findings)

    @case("directory artifact hashes as a tree")
    def _(root: Path):
        cd = _fixture(root)
        digest, count = sha256_tree(cd.parent / "src")
        assert count == 1 and len(digest) == 64
        findings, _env = preflight(cd, "CD-999", ["src"], [])
        assert "fail" in _levels(findings, "artifact-digests"), _dump(findings)

    @case("missing report fails and stops")
    def _(root: Path):
        cd = _fixture(root)
        (cd / "branches" / "CD-999" / "completion-report.md").unlink()
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "fail" in _levels(findings, "report-sections"), _dump(findings)

    @case("broken preflight.json fails loudly, unknown key warns")
    def _(root: Path):
        cd = _fixture(root)
        (cd / "preflight.json").write_text("{not json")
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "fail" in _levels(findings, "config"), _dump(findings)
        (cd / "preflight.json").write_text('{"artifact_paths": ["product.jsonl"], "nope": 1}')
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "warn" in _levels(findings, "config"), _dump(findings)
        # artifact_paths from config must actually be honoured
        assert "fail" in _levels(findings, "artifact-digests"), _dump(findings)

    @case("extra_report_sections from config is enforced")
    def _(root: Path):
        cd = _fixture(root)
        (cd / "preflight.json").write_text('{"extra_report_sections": ["Benchmark deltas"]}')
        findings, _env = preflight(cd, "CD-999", [], [])
        assert any("Benchmark deltas" in f.message for f in findings if f.level == "fail"), \
            _dump(findings)

    # The ledger's RULES are the owning project's to test (its checker owns its own
    # counterexample suite). What must be proven HERE is the wiring: a red checker really
    # blocks the merge, a green one really does not, and projects without either stay
    # untouched. A stub checker keeps the two suites from testing each other's subject.
    def _stub_gate(project: Path, exit_code: int, stdout: str = "") -> None:
        gate = project / "docs" / "docs_tool.py"
        gate.parent.mkdir(parents=True, exist_ok=True)
        gate.write_text("import sys\n"
                        f"print({stdout!r})\n"
                        f"sys.exit({exit_code})\n")

    @case("a red invariants ledger blocks the merge, quoting the violation")
    def _(root: Path):
        cd = _fixture(root)
        (cd / "INVARIANTS.md").write_text("# ledger\n\n[a/b] entry\n")
        _stub_gate(cd.parent, 1, "- [cap-entry] L3: 单条 900 码点 > 表头声明的 500")
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "fail" in _levels(findings, "invariants-format"), _dump(findings)
        assert any("cap-entry" in ln for f in findings for ln in f.fix), \
            "violation detail was not surfaced: " + _dump(findings)

    @case("a green invariants ledger does not block")
    def _(root: Path):
        cd = _fixture(root)
        (cd / "INVARIANTS.md").write_text("# ledger\n\n[a/b] entry\n")
        _stub_gate(cd.parent, 0)
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "fail" not in _levels(findings, "invariants-format"), _dump(findings)

    @case("a checker that predates the `invariants` subcommand is unchecked, not a failure")
    def _(root: Path):
        # The regression this guards: docs_tool.py exists with only index/lint/reap, argparse
        # exits 2 on the unknown name, and every merge in that project failed on a check that
        # never opened the ledger. Observed 2026-09-01 on CD-004.
        cd = _fixture(root)
        (cd / "INVARIANTS.md").write_text("# ledger\n\n[a/b] entry\n")
        gate = cd.parent / "docs" / "docs_tool.py"
        gate.parent.mkdir(parents=True, exist_ok=True)
        gate.write_text(
            "import argparse, sys\n"
            "p = argparse.ArgumentParser()\n"
            "sub = p.add_subparsers(dest='cmd', required=True)\n"
            "for name in ('index', 'lint', 'reap'):\n"
            "    sub.add_parser(name)\n"
            "p.parse_args()\n")
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "fail" not in _levels(findings, "invariants-format"), _dump(findings)
        assert any("does not implement" in f.message for f in findings), _dump(findings)

    @case("ledger without a project checker is reported as unchecked, not as a pass")
    def _(root: Path):
        cd = _fixture(root)
        (cd / "INVARIANTS.md").write_text("# ledger\n\n[a/b] entry\n")
        findings, _env = preflight(cd, "CD-999", [], [])
        assert "fail" not in _levels(findings, "invariants-format"), _dump(findings)
        assert any("format unchecked" in f.message for f in findings), _dump(findings)

    @case("project with no ledger is untouched by the check")
    def _(root: Path):
        cd = _fixture(root)
        findings, _env = preflight(cd, "CD-999", [], [])
        assert _levels(findings, "invariants-format") == {"info"}, _dump(findings)
        assert not [f for f in findings if f.level in {"fail", "warn"}], _dump(findings)

    @case("no subdirectory prefix: repo-root project still works")
    def _(root: Path):
        cd = _fixture(root, subdir=".")
        findings, _env = preflight(cd, "CD-999", [], [])
        assert not [f for f in findings if f.level == "fail"], _dump(findings)

    passed = 0
    failures: list[str] = []
    for name, fn in cases:
        tmp = Path(tempfile.mkdtemp(prefix="preflight-selftest-"))
        try:
            fn(tmp / "repo")
            passed += 1
            print(f"  ok   {name}")
        except AssertionError as exc:
            failures.append(f"{name}: {exc}")
            print(f"  RED  {name}: {exc}")
        except Exception as exc:  # fixture/environment problem — not a silent pass
            failures.append(f"{name}: {type(exc).__name__}: {exc}")
            print(f"  ERR  {name}: {type(exc).__name__}: {exc}")
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
    print(f"\nselftest: {passed}/{len(cases)} cases behaved as specified")
    if failures:
        print("FAILED:\n  " + "\n  ".join(failures), file=sys.stderr)
        return 1
    return 0


def _dump(findings: list[Finding]) -> str:
    return "findings=" + json.dumps([f.as_dict() for f in findings], ensure_ascii=False)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
