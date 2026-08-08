#!/usr/bin/env python3
"""Report which live Conductor branches have already spoken for a set of paths.

    conflict_check.py [--conductor-dir .conductor] [--deep] [--max-expand N] <path>...

EVIDENCE ONLY — THIS TOOL DOES NOT ADJUDICATE. It cannot tell "CD-156 owns eval_all.sh and
nobody else may touch it" apart from "CD-156 mentioned eval_all.sh in passing", because both
look like the same string in the same file. Judging that is the master's job at card-creation
time; this only puts the raw lines in front of them, ranked so the likely-load-bearing hits
read first. Every run says so in its own output, so the disclaimer cannot rot away from the
tool the way a README can.

WHY IT EXISTS: on 2026-07-28 two branches wrote the same files twice in one day. The fix was a
manual "grep the other branches' briefs before creating a card", and on 2026-08-07 that manual
check caught two more collisions — but only after being run TWICE by hand, because CD-156's
brief named five BARE FILENAMES (`eval_all.sh`) while CD-158 declared a DIRECTORY
(`scripts/pipeline/eval/`). Neither prefix matching nor exact matching connects those two. So
this tool expands in both directions and labels how each hit was found.

MATCH LEVELS, most to least trustworthy:
  EXACT      the query string appears as itself
  DIR>FILE   query is a directory; the record names something inside it
  FILE<DIR   query is a file; the record declares a directory containing it
  BASENAME   basenames agree but the paths do not (or the record wrote a bare filename)
             <- the level that catches the 2026-08-07 case, and the noisiest one

SEARCH SURFACE: brief.md (the declared contract), wip.md (what is actually being touched now),
completion-report.md (what a not-yet-merged branch already changed — its edits are still in the
working tree, so a report_ready branch holds its files just as hard as an active one).
ledger.md is EXCLUDED by default (--deep includes it): a ledger records every file the branch
ever read or ran, and "I touched this once" is not "I am holding this". reviews/ is always
excluded: it is the largest artifact by far and quotes other people's paths wholesale.
"""
import argparse
import json
import os
import re
import subprocess
import sys

# Anything not yet merged/archived/rejected still holds its files: the edits live in the working
# tree regardless of whether someone is typing in that pane right now.
LIVE_STATES = {
    "planned", "brief_ready", "active", "blocked",
    "completion_suggested", "report_ready", "merge_pending",
}
DEFAULT_RECORDS = ("brief.md", "wip.md", "completion-report.md")
DEEP_RECORDS = DEFAULT_RECORDS + ("ledger.md",)
LEVEL_ORDER = {"EXACT": 0, "DIR>FILE": 1, "FILE<DIR": 2, "BASENAME": 3}
# A basename may sit at a path boundary ('/') or in prose, but must not be glued to more
# identifier characters: `eval_all.sh` must not match inside `cd158_eval_all.sh`.
_EDGE = r"[A-Za-z0-9_-]"


def repo_root(conductor_dir):
    return os.path.dirname(os.path.abspath(conductor_dir.rstrip("/"))) or "."


def norm(p):
    return p.strip().lstrip("./").rstrip("/")


def is_dir_query(root, raw):
    return raw.rstrip().endswith("/") or os.path.isdir(os.path.join(root, norm(raw)))


def expand_dir(root, rel, cap):
    """Basenames of the tracked files under a directory, plus how many were dropped.

    Bounded on purpose, and the drop count is RETURNED rather than swallowed: a tool that
    silently truncates its own coverage reads exactly like one that found nothing.
    """
    try:
        out = subprocess.run(["git", "-C", root, "ls-files", "--", rel],
                             capture_output=True, text=True, timeout=30)
        files = [f for f in out.stdout.splitlines() if f.strip()]
    except (OSError, subprocess.SubprocessError):
        return [], 0
    return files[:cap], max(0, len(files) - cap)


_AMBIGUOUS_CACHE = {}


def ambiguous_basenames(root):
    """Basenames that name more than one tracked file, so they identify nothing.

    Expanding a directory into basename probes is what bridges "they wrote a bare filename" to
    "I declared a directory" — but a basename shared across the repo (README.md, __init__.py,
    config.json) then fires on every unrelated mention of it. Measured: querying
    `scripts/pipeline/eval/` pulled in its README.md and duly "matched" CD-155's `docs/README.md`.
    A basename that is not unique cannot identify a file even in principle, so it is dropped
    rather than reported as weak evidence — and the count of what was dropped is printed, because
    a tool that quietly narrows its own search reads exactly like one that found nothing.
    """
    if root in _AMBIGUOUS_CACHE:
        return _AMBIGUOUS_CACHE[root]
    seen, dupes = set(), set()
    try:
        out = subprocess.run(["git", "-C", root, "ls-files"],
                             capture_output=True, text=True, timeout=60)
        for f in out.stdout.splitlines():
            b = os.path.basename(f.strip())
            if not b:
                continue
            if b in seen:
                dupes.add(b)
            seen.add(b)
    except (OSError, subprocess.SubprocessError):
        pass
    _AMBIGUOUS_CACHE[root] = dupes
    return dupes


def tracked_by_basename(root, base):
    """Tracked files whose basename is `base` — used to recover a path from a bare filename."""
    try:
        out = subprocess.run(["git", "-C", root, "ls-files"],
                             capture_output=True, text=True, timeout=60)
        return [f for f in out.stdout.splitlines()
                if f.strip() and os.path.basename(f.strip()) == base]
    except (OSError, subprocess.SubprocessError):
        return []


def needles(root, raw, cap):
    """(regex, level) probes for one query path, plus expansion bookkeeping."""
    rel = norm(raw)
    probes, expanded, dropped = [], 0, 0
    ambiguous = 0
    bare_unresolved = False
    if not rel:
        return probes, expanded, dropped, ambiguous, bare_unresolved

    if is_dir_query(root, raw):
        # the directory itself, and anything under it
        probes.append((re.compile(re.escape(rel) + r"/(?=[A-Za-z0-9_.-])"), "DIR>FILE"))
        probes.append((re.compile(re.escape(rel) + r"/?(?![A-Za-z0-9_.\-/])"), "EXACT"))
        files, dropped = expand_dir(root, rel, cap)
        expanded = len(files)
        shared = ambiguous_basenames(root)
        for f in files:                       # the bare-filename case
            base = os.path.basename(f)
            probes.append((re.compile(re.escape(f)), "EXACT"))
            if base in shared:
                ambiguous += 1                # non-unique -> identifies nothing, skip
                continue
            probes.append((re.compile(rf"(?<!{_EDGE})" + re.escape(base) + rf"(?!{_EDGE})"),
                           "BASENAME"))
    else:
        probes.append((re.compile(re.escape(rel) + rf"(?!{_EDGE})"), "EXACT"))
        base = os.path.basename(rel)
        if base != rel:
            if base in ambiguous_basenames(root):
                ambiguous += 1   # e.g. querying a/README.md must not match b/README.md
            else:
                probes.append((re.compile(rf"(?<!{_EDGE})" + re.escape(base) + rf"(?!{_EDGE})"),
                               "BASENAME"))
        else:
            # A BARE filename was asked about. It carries no directory, so the ancestor probes
            # below produce nothing — and ancestor matching is the dimension that catches a branch
            # which claimed the containing directory rather than the file. This is the exact mirror
            # of the case directory expansion was built for (there: they wrote a bare name, we asked
            # about a directory). Measured: asking about `metrics.jsonl` missed CD-158 entirely,
            # while `eval_store/metrics.jsonl` surfaced it at FILE<DIR quoting the very lines that
            # made it a conflict. Recover the path from the repo when we can.
            for f in tracked_by_basename(root, base):
                probes.append((re.compile(re.escape(f)), "EXACT"))
                rel = f          # feed the ancestor loop below a real path
            if rel == base:
                bare_unresolved = True

    # ancestor directories: the record may have claimed a whole tree containing this path
    parts = rel.split("/")
    for i in range(1, len(parts)):
        anc = "/".join(parts[:i])
        probes.append((re.compile(re.escape(anc) + r"/(?![A-Za-z0-9_.-]*\Z)"), "FILE<DIR"))
        probes.append((re.compile(re.escape(anc) + r"/(?=\s|\*|`|$)"), "FILE<DIR"))
    return probes, expanded, dropped, ambiguous, bare_unresolved


def live_branches(conductor_dir):
    with open(os.path.join(conductor_dir, "registry.json")) as f:
        reg = json.load(f)
    out = []
    for bid, b in sorted((reg.get("branches") or {}).items()):
        b = b or {}
        if b.get("status") in LIVE_STATES:
            out.append((bid, b.get("status", "?"), b.get("title", "")))
    return out


def scan(conductor_dir, branch, records, probes):
    """Best (i.e. most trustworthy) level per matching line, tagged with the query that hit it.

    Carrying the query matters when several paths are checked in one run. Output groups by branch,
    so without the tag a reader sees "CD-158 was hit" and cannot tell WHICH path did it — measured:
    that is how a real diagnosis went wrong, with the hit read but its cause credited to a separate
    grep run afterwards.
    """
    hits = {}
    for rec in records:
        path = os.path.join(conductor_dir, "branches", branch, rec)
        try:
            with open(path, errors="replace") as f:
                lines = f.readlines()
        except OSError:
            continue
        for n, line in enumerate(lines, 1):
            for rx, level, query in probes:
                if rx.search(line):
                    key = (rec, n)
                    if key not in hits or LEVEL_ORDER[level] < LEVEL_ORDER[hits[key][0]]:
                        hits[key] = (level, line.strip(), query)
    return hits


def main(argv):
    ap = argparse.ArgumentParser(add_help=True, description=__doc__.split("\n")[0])
    ap.add_argument("paths", nargs="+")
    ap.add_argument("--conductor-dir", default=".conductor")
    ap.add_argument("--deep", action="store_true",
                    help="also scan ledger.md (noisy: a ledger names everything ever read)")
    ap.add_argument("--max-expand", type=int, default=200,
                    help="cap on files expanded per directory query (default 200)")
    a = ap.parse_args(argv[1:])

    cdir = a.conductor_dir
    if not os.path.isfile(os.path.join(cdir, "registry.json")):
        print(f"no registry at {cdir}/registry.json", file=sys.stderr)
        return 2
    root = repo_root(cdir)
    records = DEEP_RECORDS if a.deep else DEFAULT_RECORDS

    probes, notes = [], []
    for raw in a.paths:
        p, expanded, dropped, ambiguous, bare_unresolved = needles(root, raw, a.max_expand)
        probes.extend((rx, lv, raw) for rx, lv in p)   # tag: which query produced it
        if expanded:
            notes.append(
                f"{raw}: expanded {expanded} tracked file(s)"
                + (f", DROPPED {dropped} over --max-expand" if dropped else "")
                + (f"; {ambiguous} basename(s) skipped as non-unique repo-wide "
                   f"(they identify nothing — full-path EXACT probes still cover them)"
                   if ambiguous else ""))
        elif is_dir_query(root, raw):
            notes.append(f"{raw}: directory, but git tracks no tracked files under it — "
                         f"bare-filename bridging is INACTIVE for this query")
        elif ambiguous:
            notes.append(f"{raw}: basename is not unique repo-wide; matched on full path only")
        if bare_unresolved:
            notes.append(
                f"{raw}: BARE filename with no tracked file to resolve it — ancestor-directory "
                f"matching is INACTIVE for this query. A branch that claimed the containing "
                f"DIRECTORY (rather than this file) will NOT appear below. Re-run with a path "
                f"(e.g. some/dir/{raw}) if you know where it lives.")

    total, branches_hit = 0, 0
    for bid, status, title in live_branches(cdir):
        hits = scan(cdir, bid, records, probes)
        if not hits:
            continue
        branches_hit += 1
        print(f"\n{bid} [{status}] {title}")
        for (rec, n), (level, text, query) in sorted(
                hits.items(), key=lambda kv: (LEVEL_ORDER[kv[1][0]], kv[0][0], kv[0][1])):
            total += 1
            via = f"  <- {query}" if len(a.paths) > 1 else ""
            print(f"  {level:<9} branches/{bid}/{rec}:{n}{via}")
            print(f"    {text[:200]}")

    print()
    for note in notes:
        print(f"note: {note}")
    if total:
        print(f"\n{total} piece(s) of evidence across {branches_hit} branch(es).")
    else:
        print("\nNo evidence found in any live branch's brief/wip/report.")
    print("This tool does NOT adjudicate: it cannot separate 'claimed' from 'mentioned in "
          "passing'. Read the lines and decide.")
    if not a.deep:
        print("ledger.md was not scanned (--deep includes it).")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
