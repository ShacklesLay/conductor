#!/usr/bin/env python3
"""Conductor (Claude Code) registry helper.

Deterministic, derived-view operations on a project's .conductor/registry.json.
Used by hooks (which have ${CLAUDE_PLUGIN_ROOT}); NOT relied on by slash commands.

Subcommands:
  render-branch-map <conductor_dir>   Re-render branch-map.md FROM registry.json.
  validate <conductor_dir>            Exit non-zero if registry.json is malformed.
  mark-report-ready <dir> <branch>    Safely transition the current branch after
                                      its completion report exists.

The model authors registry.json content (add branches, set states) per command
instructions; this script keeps the human-readable view in sync and validates shape.
"""
import json
import os
import re
import sys
import tempfile

STATES = {
    "planned", "brief_ready", "active", "blocked", "completion_suggested",
    "report_ready", "merge_pending", "merged", "rejected", "archived",
}
REPORT_COMPLETABLE_STATES = {"active", "completion_suggested"}
BRANCH_ID_RE = re.compile(r"CD-[A-Za-z0-9][A-Za-z0-9_-]*\Z")


def load(conductor_dir):
    with open(os.path.join(conductor_dir, "registry.json"), "r") as f:
        return json.load(f)


def render_branch_map(conductor_dir):
    try:
        reg = load(conductor_dir)
    except (OSError, ValueError):
        return 0  # nothing to render; never fail a hook
    master = reg.get("master", {}) or {}
    branches = reg.get("branches", {}) or {}
    waves = reg.get("waves", []) or []

    def by_status(*sts):
        return [(bid, b) for bid, b in branches.items() if (b or {}).get("status") in sts]

    lines = []
    lines.append(f"# Conductor Map: {reg.get('project', 'project')}")
    lines.append("")
    lines.append("> Rendered from registry.json. Do not edit by hand.")
    lines.append("")
    lines.append("## Snapshot")
    lines.append(f"- Snapshot id: {master.get('snapshot_id', '')}")
    lines.append(f"- Current wave: {master.get('current_wave', '')}")
    limit = master.get("active_interactive_branch_limit")
    lines.append(f"- Active interactive branch limit: {limit if limit else 'none (bound by user attention)'}")
    lines.append("")

    lines.append("## Today View")
    lines.append("")
    lines.append("### Active Now")
    active = by_status("active")
    if active:
        for bid, b in active:
            stale = " [STALE]" if (b or {}).get("stale") else ""
            lines.append(f"- {bid} {b.get('title','')} — {b.get('role','')}{stale}")
    else:
        lines.append("- none")
    lines.append("")
    lines.append("### Planned / Brief Ready")
    planned = by_status("planned", "brief_ready")
    if planned:
        for bid, b in planned:
            dep = ", ".join((b or {}).get("depends_on", []) or [])
            lines.append(f"- {bid} {b.get('title','')}" + (f" — waits for {dep}" if dep else ""))
    else:
        lines.append("- none")
    lines.append("")
    lines.append("### Blocked / Waiting")
    blocked = by_status("blocked")
    lines.append("\n".join(f"- {bid} {b.get('title','')}" for bid, b in blocked) if blocked else "- none")
    lines.append("")
    lines.append("### Merge Pending")
    pend = by_status("report_ready", "merge_pending")
    lines.append("\n".join(f"- {bid} {b.get('title','')}" for bid, b in pend) if pend else "- none")
    lines.append("")

    lines.append("## Wave Plan")
    lines.append("")
    lines.append("| Wave | Branches | Prerequisites | Gate to unlock next wave |")
    lines.append("| --- | --- | --- | --- |")
    for w in waves:
        lines.append(
            f"| {w.get('wave','')} | {', '.join(w.get('branches', []) or [])} "
            f"| {', '.join(w.get('prerequisites', []) or []) or 'none'} | {w.get('gate','')} |"
        )
    lines.append("")

    lines.append("## Branch Registry")
    lines.append("")
    lines.append("| Branch | Type | Role | Status | Wave | Depends on | Unblocks |")
    lines.append("| --- | --- | --- | --- | --- | --- | --- |")
    for bid, b in branches.items():
        b = b or {}
        lines.append(
            f"| {bid} | {b.get('type','')} | {b.get('role','')} | {b.get('status','')} "
            f"| {b.get('execution_wave','')} | {', '.join(b.get('depends_on', []) or []) or 'none'} "
            f"| {', '.join(b.get('unblocks', []) or []) or 'none'} |"
        )
    lines.append("")

    lines.append("## Visualization")
    lines.append("")
    lines.append("```mermaid")
    lines.append("flowchart TD")
    lines.append('  ROOT["CD-MAIN master"]')
    for bid, b in branches.items():
        b = b or {}
        label = f"{bid} {b.get('role','')}".strip()
        lines.append(f'  {bid.replace("-", "_")}["{label}"]')
    for bid, b in branches.items():
        b = b or {}
        deps = (b or {}).get("depends_on", []) or []
        if deps:
            for d in deps:
                lines.append(f'  {d.replace("-", "_")} --> {bid.replace("-", "_")}')
        else:
            lines.append(f'  ROOT -.-> {bid.replace("-", "_")}')
    lines.append("```")
    lines.append("")

    out = os.path.join(conductor_dir, "branch-map.md")
    with open(out, "w") as f:
        f.write("\n".join(lines) + "\n")
    return 0


def current_branch(conductor_dir):
    """Resolve the caller's branch without trusting the requested target."""
    branch_id = os.environ.get("CD_BRANCH", "").strip()
    if branch_id:
        return branch_id

    session_id = os.environ.get("CLAUDE_SESSION_ID", "").strip()
    if not session_id:
        return ""
    try:
        with open(os.path.join(conductor_dir, "bindings", f"{session_id}.json"), "r") as f:
            binding = json.load(f)
    except (OSError, ValueError):
        return ""
    if not isinstance(binding, dict):
        return ""
    if binding.get("role") != "branch":
        return ""
    return str(binding.get("branch_id") or "").strip()


def write_atomic(path, value):
    """Replace a JSON file atomically in place while preserving its mode."""
    directory = os.path.dirname(path)
    mode = os.stat(path).st_mode & 0o777
    fd, tmp_path = tempfile.mkstemp(prefix=".registry.", suffix=".tmp", dir=directory)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "w") as f:
            json.dump(value, f, ensure_ascii=False, indent=2)
            f.write("\n")
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp_path, path)
    except BaseException:
        try:
            os.close(fd)
        except OSError:
            pass
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def mark_report_ready(conductor_dir, target_branch):
    """Apply the single allowed completion-report transition.

    This is the engine-neutral privileged core used by the Claude and Codex hook
    adapters. It fails closed unless the target is the current branch, the report
    exists at the canonical path, and the source state is completable.
    """
    if not BRANCH_ID_RE.fullmatch(target_branch):
        print(f"invalid branch id: {target_branch!r}", file=sys.stderr)
        return 1

    caller_branch = current_branch(conductor_dir)
    if not caller_branch:
        print("current branch is unresolved", file=sys.stderr)
        return 1
    if caller_branch != target_branch:
        print(
            f"refusing report-ready transition for {target_branch}: "
            f"current branch is {caller_branch}",
            file=sys.stderr,
        )
        return 1

    registry_path = os.path.join(conductor_dir, "registry.json")
    try:
        reg = load(conductor_dir)
    except (OSError, ValueError) as e:
        print(f"registry.json unreadable: {e}", file=sys.stderr)
        return 1
    if not isinstance(reg, dict) or not isinstance(reg.get("branches"), dict):
        print("registry.json has no branches object", file=sys.stderr)
        return 1

    branch = reg["branches"].get(target_branch)
    if not isinstance(branch, dict):
        print(f"branch not found in registry: {target_branch}", file=sys.stderr)
        return 1

    status = branch.get("status")
    if status == "report_ready":
        return 0
    if status not in REPORT_COMPLETABLE_STATES:
        print(
            f"refusing report-ready transition for {target_branch}: "
            f"protected or incomplete state {status!r}",
            file=sys.stderr,
        )
        return 1

    report_path = os.path.join(
        conductor_dir, "branches", target_branch, "completion-report.md"
    )
    if not os.path.isfile(report_path):
        print(f"completion report missing: {report_path}", file=sys.stderr)
        return 1

    branch["status"] = "report_ready"
    try:
        write_atomic(registry_path, reg)
    except OSError as e:
        print(f"could not update registry.json: {e}", file=sys.stderr)
        return 1
    render_branch_map(conductor_dir)
    return 0


def validate(conductor_dir):
    try:
        reg = load(conductor_dir)
    except OSError as e:
        print(f"registry.json unreadable: {e}", file=sys.stderr)
        return 1
    except ValueError as e:
        print(f"registry.json is not valid JSON: {e}", file=sys.stderr)
        return 1
    errs = []
    for bid, b in (reg.get("branches", {}) or {}).items():
        st = (b or {}).get("status")
        if st not in STATES:
            errs.append(f"{bid}: invalid status {st!r}")
    if errs:
        print("\n".join(errs), file=sys.stderr)
        return 1
    print("registry.json OK")
    return 0


def main(argv):
    if len(argv) < 3:
        print(__doc__)
        return 0
    cmd, conductor_dir = argv[1], argv[2]
    if cmd == "render-branch-map":
        return render_branch_map(conductor_dir)
    if cmd == "validate":
        return validate(conductor_dir)
    if cmd == "mark-report-ready":
        if len(argv) != 4:
            print("usage: registry.py mark-report-ready <conductor_dir> <branch_id>", file=sys.stderr)
            return 2
        return mark_report_ready(conductor_dir, argv[3])
    print(f"unknown subcommand: {cmd}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
