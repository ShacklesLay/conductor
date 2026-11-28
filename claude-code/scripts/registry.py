#!/usr/bin/env python3
"""Conductor (Claude Code) registry helper.

Deterministic, derived-view operations on a project's .conductor/registry.json.
Used by hooks (which have ${CLAUDE_PLUGIN_ROOT}); NOT relied on by slash commands.

Subcommands:
  render-branch-map <conductor_dir>   Re-render branch-map.md FROM registry.json.
  alloc-index <conductor_dir>         Allocate + persist the next branch id (CD-NNN),
                                      under an exclusive lock. Prints the id.
  validate <conductor_dir>            Exit non-zero if registry.json is malformed.
  mark-report-ready <dir> <branch>    Safely transition the current branch after
                                      its completion report exists.
  begin-merge <dir> <branch>          Atomically lock a report-ready branch and
                                      transition it to merge_pending.
  abort-merge <dir> <branch>          Release its merge lock and return it to
                                      report_ready.
  finalize-merge <dir> <branch> <record>
                                      Immutably archive a verified merge record,
                                      mark the branch merged, and clear bindings.

The model authors registry.json content (add branches, set states) per command
instructions; this script keeps the human-readable view in sync and validates shape.
"""
import hashlib
import json
import os
import re
import sys
import tempfile
import time

STATES = {
    "planned", "brief_ready", "active", "blocked", "completion_suggested",
    "report_ready", "merge_pending", "merged", "rejected", "archived",
}
REPORT_COMPLETABLE_STATES = {"active", "completion_suggested"}
BRANCH_ID_RE = re.compile(r"CD-[A-Za-z0-9][A-Za-z0-9_-]*\Z")
MERGE_RECORD_SECTIONS = (
    "## Summary",
    "## Proposed Global Decisions",
    "## Candidate invariant dispositions",
    "## Snapshot delta",
)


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
    lines.append(f"- Active interactive branch limit: {limit if limit else 'none (governed by write-ownership & resource conflict domains)'}")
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


def _resolve_session_id():
    for var in ("CD_SID", "CLAUDE_SESSION_ID", "CLAUDE_CODE_SESSION_ID", "CODEX_THREAD_ID"):
        val = os.environ.get(var, "").strip()
        if val:
            return val
    raw_meta = os.environ.get("ANTIGRAVITY_SOURCE_METADATA", "").strip()
    if raw_meta:
        try:
            meta = json.loads(raw_meta)
            if isinstance(meta, dict):
                tool = meta.get("tool") or {}
                cid = tool.get("conversationId") or meta.get("conversationId") or ""
                if isinstance(cid, str) and cid.strip():
                    return cid.strip()
        except (ValueError, TypeError):
            pass
    return ""


def current_branch(conductor_dir):
    """Resolve the caller's branch without trusting the requested target."""
    branch_id = os.environ.get("CD_BRANCH", "").strip()
    if branch_id:
        return branch_id

    session_id = _resolve_session_id()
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


def safe_max_index(reg):
    """Highest numeric branch index, IGNORING non-numeric keys.

    The inline jq this replaces (`[.branches|keys[]|sub("CD-";"")|tonumber]|max`) had no such
    guard: one non-numeric key crashed the WHOLE expression with "Invalid numeric literal",
    taking id allocation down with it. That is not hypothetical — on 2026-08-07 a manual
    cd-bind fallback auto-vivified `CD-E01` into `.branches` and every /cd-branch broke until
    the key was removed by hand. Skipping unparseable keys is the only safe read.
    """
    best = 0
    for key in (reg.get("branches", {}) or {}):
        m = re.fullmatch(r"CD-(\d+)", key)
        if m:
            best = max(best, int(m.group(1)))
    return best


def alloc_index(conductor_dir):
    """Allocate the next branch id and persist the bump, under an exclusive lock.

    Prints the allocated id (e.g. CD-160) on stdout so a command body can capture it.

    WHY IT IS A SUBCOMMAND and not a line of jq in cd-branch: allocation has three concerns
    that a read-only expression cannot cover — the non-numeric-key guard above, PERSISTING the
    bump (`next_index` existed in the schema but nothing ever read or wrote it, so it silently
    rotted while every caller re-derived the max), and mutual exclusion between two allocators
    racing on the same file. Keeping all three in one place also means cd-branch's two modes
    (author-a-brief, and --adopt) share exactly one implementation.
    """
    registry_path = os.path.join(conductor_dir, "registry.json")
    lock_path = os.path.join(conductor_dir, ".next-index.lock")
    fd = None
    for attempt in range(50):          # ~5s ceiling; a lock held longer is a stuck process
        try:
            fd = os.open(lock_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            break
        except FileExistsError:
            time.sleep(0.1)
    if fd is None:
        print(
            f"could not acquire {lock_path} after 5s — another allocation is stuck; "
            f"remove the lock file if no other conductor process is running",
            file=sys.stderr,
        )
        return 1
    try:
        try:
            reg = load(conductor_dir)
        except (OSError, ValueError) as e:
            print(f"registry.json unreadable: {e}", file=sys.stderr)
            return 1
        branches = reg.get("branches", {}) or {}
        nxt = reg.get("next_index")
        if not isinstance(nxt, int) or isinstance(nxt, bool) or nxt < 1:
            nxt = 0                                # missing/corrupt field -> derive it below
        # Ids are chronological handles ("CD-158 is yesterday's card"), so a counter that has
        # fallen BEHIND the branches actually on record must not be trusted even though the
        # low ids it would hand out are unused. Without this clamp a registry carrying CD-158
        # and a stale next_index=5 allocates CD-005 — no collision, but the ordering that makes
        # ids readable is gone, and branch-map sorts it into the distant past.
        nxt = max(nxt, safe_max_index(reg) + 1)
        # Belt and braces for id shapes safe_max_index cannot see (e.g. a hand-added CD-0042).
        while f"CD-{nxt:03d}" in branches:
            nxt += 1
        reg["next_index"] = nxt + 1
        try:
            write_atomic(registry_path, reg)
        except OSError as e:
            print(f"could not update registry.json: {e}", file=sys.stderr)
            return 1
        print(f"CD-{nxt:03d}")
        return 0
    finally:
        os.close(fd)
        try:
            os.unlink(lock_path)
        except OSError:
            pass


def registry_branch(conductor_dir, target_branch):
    """Load and validate the registry entry used by lifecycle mutations."""
    registry_path = os.path.join(conductor_dir, "registry.json")
    try:
        reg = load(conductor_dir)
    except (OSError, ValueError) as e:
        raise RuntimeError(f"registry.json unreadable: {e}") from e
    if not isinstance(reg, dict) or not isinstance(reg.get("branches"), dict):
        raise RuntimeError("registry.json has no branches object")
    branch = reg["branches"].get(target_branch)
    if not isinstance(branch, dict):
        raise RuntimeError(f"branch not found in registry: {target_branch}")
    return registry_path, reg, branch


def merge_paths(conductor_dir, target_branch):
    branch_dir = os.path.join(conductor_dir, "branches", target_branch)
    return {
        "lock": os.path.join(conductor_dir, ".merge-lock"),
        "report": os.path.join(branch_dir, "completion-report.md"),
        "approved": os.path.join(branch_dir, "report.approved"),
        "record": os.path.join(branch_dir, "merge-record.md"),
        "archive": os.path.join(
            conductor_dir, "snapshots", "merges", f"{target_branch}.md"
        ),
    }


def lock_owner(lock_path):
    try:
        with open(lock_path, "r") as f:
            return f.read().strip()
    except FileNotFoundError:
        return ""


def acquire_merge_lock(lock_path, target_branch):
    """Create the global merge lock without clobbering a competing merge."""
    try:
        fd = os.open(lock_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError:
        owner = lock_owner(lock_path)
        if owner == target_branch:
            return False
        raise RuntimeError(
            f"merge lock is already held by {owner or 'an unknown branch'}"
        )
    try:
        with os.fdopen(fd, "w") as f:
            f.write(target_branch)
            f.flush()
            os.fsync(f.fileno())
    except BaseException:
        try:
            os.unlink(lock_path)
        except OSError:
            pass
        raise
    return True


def _approved_sentinel_sha(approved_path):
    """Return pinned 64-hex sha256 inside report.approved if hash-bound, else ''."""
    try:
        with open(approved_path, "r", encoding="utf-8") as f:
            raw = f.read().strip()
    except OSError:
        return ""
    if not raw:
        return ""
    m = re.fullmatch(r"(?:sha256:)?([0-9a-f]{64})", raw)
    return m.group(1) if m else "__INVALID__"


def _report_sha256(report_path):
    with open(report_path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def begin_merge(conductor_dir, target_branch):
    """Acquire the merge lock and explicitly enter merge_pending."""
    if not BRANCH_ID_RE.fullmatch(target_branch):
        print(f"invalid branch id: {target_branch!r}", file=sys.stderr)
        return 1
    paths = merge_paths(conductor_dir, target_branch)
    fresh_lock = False
    try:
        registry_path, reg, branch = registry_branch(conductor_dir, target_branch)
        if not os.path.isfile(paths["report"]):
            raise RuntimeError(f"completion report missing: {paths['report']}")
        status = branch.get("status")
        if status not in {"report_ready", "merge_pending"}:
            raise RuntimeError(
                f"cannot begin merge for {target_branch} from state {status!r}"
            )

        fresh_lock = acquire_merge_lock(paths["lock"], target_branch)
        if fresh_lock:
            # Always wipe any pre-existing sentinel on a fresh lock so a branch can
            # never self-approve before begin-merge (R2).
            try:
                os.unlink(paths["approved"])
            except FileNotFoundError:
                pass

        if status == "report_ready":
            branch["status"] = "merge_pending"
            write_atomic(registry_path, reg)
    except (OSError, RuntimeError) as e:
        if fresh_lock:
            try:
                if lock_owner(paths["lock"]) == target_branch:
                    os.unlink(paths["lock"])
            except OSError:
                pass
        print(f"could not begin merge: {e}", file=sys.stderr)
        return 1

    render_branch_map(conductor_dir)
    print(f"{target_branch}: merge_pending")
    return 0


def approve_merge(conductor_dir, target_branch, verified_sha):
    """Write a hash-bound approval sentinel ONLY while lock is held and report digest matches."""
    if not BRANCH_ID_RE.fullmatch(target_branch):
        print(f"invalid branch id: {target_branch!r}", file=sys.stderr)
        return 1
    sha = (verified_sha or "").strip().lower()
    if sha.startswith("sha256:"):
        sha = sha[7:]
    if not re.fullmatch(r"[0-9a-f]{64}", sha):
        print(f"invalid verified sha256: {verified_sha!r}", file=sys.stderr)
        return 1
    paths = merge_paths(conductor_dir, target_branch)
    try:
        _, _, branch = registry_branch(conductor_dir, target_branch)
        if branch.get("status") != "merge_pending":
            raise RuntimeError(f"cannot approve {target_branch} from state {branch.get('status')!r}; run begin-merge first")
        owner = lock_owner(paths["lock"])
        if owner != target_branch:
            raise RuntimeError(f"merge lock is not held by {target_branch} (owner={owner!r})")
        if not os.path.isfile(paths["report"]):
            raise RuntimeError(f"completion report missing: {paths['report']}")
        live_sha = _report_sha256(paths["report"])
        if live_sha != sha:
            raise RuntimeError(
                f"completion-report.md changed after verification (verified={sha}, live={live_sha})"
            )
        with open(paths["approved"], "w", encoding="utf-8") as f:
            f.write(f"sha256:{sha}\n")
            f.flush()
            os.fsync(f.fileno())
    except (OSError, RuntimeError) as e:
        print(f"could not approve merge: {e}", file=sys.stderr)
        return 1
    print(f"{target_branch}: approved sha256:{sha}")
    return 0


def abort_merge(conductor_dir, target_branch):
    """Return a rejected or cancelled merge attempt to report_ready."""
    if not BRANCH_ID_RE.fullmatch(target_branch):
        print(f"invalid branch id: {target_branch!r}", file=sys.stderr)
        return 1
    paths = merge_paths(conductor_dir, target_branch)
    try:
        registry_path, reg, branch = registry_branch(conductor_dir, target_branch)
        owner = lock_owner(paths["lock"])
        if owner and owner != target_branch:
            raise RuntimeError(f"merge lock belongs to {owner}, not {target_branch}")
        status = branch.get("status")
        if status not in {"report_ready", "merge_pending"}:
            raise RuntimeError(
                f"cannot abort merge for {target_branch} from state {status!r}"
            )
        if status == "merge_pending":
            branch["status"] = "report_ready"
            write_atomic(registry_path, reg)

        try:
            os.unlink(paths["approved"])
        except FileNotFoundError:
            pass
        if owner == target_branch:
            os.unlink(paths["lock"])
    except (OSError, RuntimeError) as e:
        print(f"could not abort merge: {e}", file=sys.stderr)
        return 1

    render_branch_map(conductor_dir)
    print(f"{target_branch}: report_ready")
    return 0


def create_immutable(path, content):
    """Create an immutable-by-contract archive, allowing identical replay."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    try:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
    except FileExistsError:
        with open(path, "rb") as f:
            if f.read() != content:
                raise RuntimeError(f"immutable archive differs: {path}")
        return False
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(content)
            f.flush()
            os.fsync(f.fileno())
    except BaseException:
        try:
            os.unlink(path)
        except OSError:
            pass
        raise
    return True


def validate_merge_record(paths, target_branch):
    if os.path.islink(paths["record"]):
        raise RuntimeError(f"merge record may not be a symlink: {paths['record']}")
    try:
        with open(paths["record"], "rb") as f:
            content = f.read()
        with open(paths["report"], "rb") as f:
            report = f.read()
    except OSError as e:
        raise RuntimeError(f"merge input unreadable: {e}") from e
    if len(content) > 128 * 1024:
        raise RuntimeError("merge record exceeds 128 KiB")
    try:
        text = content.decode("utf-8")
    except UnicodeDecodeError as e:
        raise RuntimeError(f"merge record is not UTF-8: {e}") from e
    required = [
        f"# Merge Record: {target_branch}",
        (
            f"- completion_report: .conductor/branches/{target_branch}/"
            "completion-report.md"
        ),
        f"- completion_report_sha256: {hashlib.sha256(report).hexdigest()}",
        "- verifier: APPROVE",
        *MERGE_RECORD_SECTIONS,
    ]
    missing = [marker for marker in required if marker not in text]
    if missing:
        raise RuntimeError(
            "merge record missing required marker(s): " + ", ".join(missing)
        )
    return content


def binding_paths_for(conductor_dir, branch, target_branch):
    """Find every valid session binding for a branch, including stale resume ids."""
    session_id = str(branch.get("bound_session_id") or "").strip()
    if session_id and os.path.basename(session_id) != session_id:
        raise RuntimeError(f"invalid bound session id for {target_branch}")

    bindings_dir = os.path.join(conductor_dir, "bindings")
    try:
        names = os.listdir(bindings_dir)
    except FileNotFoundError:
        names = []
    matches = []
    current_path = (
        os.path.join(bindings_dir, f"{session_id}.json") if session_id else ""
    )
    for name in names:
        if not name.endswith(".json"):
            continue
        path = os.path.join(bindings_dir, name)
        try:
            with open(path, "r") as f:
                binding = json.load(f)
        except (OSError, ValueError) as e:
            if path == current_path:
                raise RuntimeError(f"bound session record unreadable: {e}") from e
            continue
        if (
            isinstance(binding, dict)
            and binding.get("role") == "branch"
            and binding.get("branch_id") == target_branch
        ):
            matches.append(path)
        elif path == current_path:
            raise RuntimeError(
                f"bound session record does not belong to {target_branch}"
            )
    return matches


def archive_for_merge(conductor_dir, target_branch, branch, paths, record):
    """Keep each verified closeout immutable when a branch is explicitly reopened."""
    legacy = os.path.join("snapshots", "merges", f"{target_branch}.md")
    relative = branch.get("merge_archive_path", legacy)
    round_pattern = rf"snapshots/merges/{re.escape(target_branch)}/[0-9a-f]{{64}}\.md"
    if not isinstance(relative, str) or not (
        relative == legacy or re.fullmatch(round_pattern, relative)
    ):
        raise RuntimeError(f"invalid merge archive path for {target_branch}")
    previous = os.path.join(conductor_dir, relative)
    if os.path.islink(previous):
        raise RuntimeError(f"merge archive may not be a symlink: {previous}")
    # An already-merged branch can only replay its current archive byte-for-byte.
    if branch["status"] == "merged":
        return previous
    history = branch.get("reopen_history") or []
    if not os.path.exists(previous):
        if history or relative != legacy:
            raise RuntimeError(f"previous merge archive missing: {previous}")
        return previous
    with open(previous, "rb") as f:
        old_record = f.read()
    if old_record == record:
        return previous
    last = history[-1] if isinstance(history, list) and history else None
    digests = last.get("sha256") if isinstance(last, dict) else None
    if not isinstance(digests, dict) or last.get("previous_status") != "merged" or (
        digests.get("immutable_merge_archive")
        != hashlib.sha256(old_record).hexdigest()
    ):
        raise RuntimeError("different merge record requires reopen evidence matching the previous archive")
    with open(paths["report"], "rb") as f:
        digest = hashlib.sha256(f.read()).hexdigest()
    return os.path.join(conductor_dir, "snapshots", "merges", target_branch, f"{digest}.md")


def finalize_merge(conductor_dir, target_branch, record_path):
    """Archive first, then commit merged state; cleanup is resumable."""
    if not BRANCH_ID_RE.fullmatch(target_branch):
        print(f"invalid branch id: {target_branch!r}", file=sys.stderr)
        return 1
    paths = merge_paths(conductor_dir, target_branch)
    if os.path.realpath(record_path) != os.path.realpath(paths["record"]):
        print(
            f"refusing non-canonical merge record: expected {paths['record']}",
            file=sys.stderr,
        )
        return 1
    try:
        registry_path, reg, branch = registry_branch(conductor_dir, target_branch)
        status = branch.get("status")
        if status not in {"merge_pending", "merged"}:
            raise RuntimeError(
                f"cannot finalize merge for {target_branch} from state {status!r}"
            )

        owner = lock_owner(paths["lock"])
        if owner and owner != target_branch:
            raise RuntimeError(f"merge lock belongs to {owner}, not {target_branch}")
        if status == "merge_pending":
            if owner != target_branch:
                raise RuntimeError(f"merge lock missing for {target_branch}")
            if not os.path.isfile(paths["approved"]):
                raise RuntimeError(f"approval sentinel missing: {paths['approved']}")
            pinned = _approved_sentinel_sha(paths["approved"])
            if not pinned or pinned == "__INVALID__" or pinned != _report_sha256(paths["report"]):
                raise RuntimeError(
                    f"approval sentinel must pin the live completion-report.md sha256 for {target_branch} "
                    "(use `registry.py approve-merge .conductor <id> <sha256>`)"
                )

        record = validate_merge_record(paths, target_branch)
        binding_paths = binding_paths_for(conductor_dir, branch, target_branch)
        paths["archive"] = archive_for_merge(conductor_dir, target_branch, branch, paths, record)
        create_immutable(paths["archive"], record)

        relative_archive = os.path.relpath(paths["archive"], conductor_dir)
        if status != "merged" or branch.get("merge_archive_path") != relative_archive:
            branch["status"] = "merged"
            branch["merge_archive_path"] = relative_archive
            write_atomic(registry_path, reg)

        for binding_path in binding_paths:
            os.unlink(binding_path)
        if branch.get("bound_session_id") is not None:
            branch["bound_session_id"] = None
            write_atomic(registry_path, reg)
        if owner == target_branch:
            os.unlink(paths["lock"])
    except (OSError, RuntimeError) as e:
        print(f"could not finalize merge: {e}", file=sys.stderr)
        return 1

    render_branch_map(conductor_dir)
    print(f"{target_branch}: merged; archive={paths['archive']}")

    # Ledger check on the way out. This merge already committed and archived, so a bad status
    # elsewhere must NOT fail the call — a non-zero here would invite a retry of a finished
    # merge. Warn instead. WHY it runs here at all: `validate` only ever ran when someone
    # thought to type it, and five branches consequently sat on a status the validator never
    # accepted for eight days (2026-07-20 -> 07-28) before anyone noticed. Merge is the one
    # step every branch passes through, so it is where the check earns its keep.
    try:
        errs = status_errors(load(conductor_dir))
    except (OSError, ValueError) as e:
        errs = [f"registry.json unreadable after merge: {e}"]
    if errs:
        print(
            "warning: registry validate failed after merge (merge itself is complete; "
            "the ledger has a separate problem to fix):",
            file=sys.stderr,
        )
        print("\n".join(errs), file=sys.stderr)
    return 0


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


def status_errors(reg):
    """Branch entries whose status is outside STATES. Shared by validate and finalize_merge."""
    errs = []
    for bid, b in (reg.get("branches", {}) or {}).items():
        st = (b or {}).get("status")
        if st not in STATES:
            errs.append(f"{bid}: invalid status {st!r}")
    return errs


def validate(conductor_dir):
    try:
        reg = load(conductor_dir)
    except OSError as e:
        print(f"registry.json unreadable: {e}", file=sys.stderr)
        return 1
    except ValueError as e:
        print(f"registry.json is not valid JSON: {e}", file=sys.stderr)
        return 1
    errs = status_errors(reg)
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
    if cmd == "alloc-index":
        return alloc_index(conductor_dir)
    if cmd == "mark-report-ready":
        if len(argv) != 4:
            print("usage: registry.py mark-report-ready <conductor_dir> <branch_id>", file=sys.stderr)
            return 2
        return mark_report_ready(conductor_dir, argv[3])
    if cmd == "begin-merge":
        if len(argv) != 4:
            print("usage: registry.py begin-merge <conductor_dir> <branch_id>", file=sys.stderr)
            return 2
        return begin_merge(conductor_dir, argv[3])
    if cmd == "approve-merge":
        if len(argv) != 5:
            print("usage: registry.py approve-merge <conductor_dir> <branch_id> <verified_sha256>", file=sys.stderr)
            return 2
        return approve_merge(conductor_dir, argv[3], argv[4])
    if cmd == "abort-merge":
        if len(argv) != 4:
            print("usage: registry.py abort-merge <conductor_dir> <branch_id>", file=sys.stderr)
            return 2
        return abort_merge(conductor_dir, argv[3])
    if cmd == "finalize-merge":
        if len(argv) != 5:
            print(
                "usage: registry.py finalize-merge <conductor_dir> "
                "<branch_id> <merge-record>",
                file=sys.stderr,
            )
            return 2
        return finalize_merge(conductor_dir, argv[3], argv[4])
    print(f"unknown subcommand: {cmd}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
