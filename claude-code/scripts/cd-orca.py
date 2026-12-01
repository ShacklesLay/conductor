#!/usr/bin/env python3
"""Orca-native runtime, federation addressing, status & mailbox helper for Conductor v2.

Primary source of truth for live sessions is Orca itself (`orca worktree ps --json`
and `orca terminal list --json`), scoped by physical `.conductor/` ownership and
persistent `.conductor/federation.yaml` (never volatile user-home caches).

Message delivery uses Orca's native orchestration mailbox (`orca orchestration send
--type status|escalation --body-file <file> --json`), eliminating PTY text injection
and rc=7 composer collisions.

Subcommands:
  session-id
  probe-env
  federation [--json]
  find-pane <target>
  brand-pane <branch-id> [handle-or-pane-key] [conductor-dir]
  sync-session-pane <session-id> <branch-id> [conductor-dir]
  clear-session-pane <session-id>
  stamp-conductor [handle-or-pane-key] [conductor-dir]
  recover-branch <conductor-dir> <session-id>
  focus-branch <target>
  list-panes [--all]
  status [--all] [--json] [--unlock] [--lock]
  deliver [--type <t>] [--subject <s>] [--from <h>] [--body-file <f>] <target> [msg...]
  notify [--to <t1,t2>] [--all-active] [--ref <h>] [--path <p>] [--type <t>]
         [--subject <s>] [--body-file <f>] [--decision] [target] [msg...]
  escalate [--to <target>] [--options <opts>] [--impact <scope>] <question...>
  spawn-branch <raw-args...>
  spawn-explainer [agy|codex|claude] [--here|--workspace <name>|--worktree]
  spawn-secretary [agy|codex|claude] [--here|--workspace <name>|--worktree]
  retire-branch [--prune-merged] [<branch-id>...]
"""

import datetime
import fcntl
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager


DEFAULT_AGENT_CMDS = {"agy", "antigravity", "claude", "node", "codex"}
ROLE_ALIASES = {
    "master": "CD-MAIN",
    "main": "CD-MAIN",
    "secretary": "CD-S01",
    "sec": "CD-S01",
    "explainer": "CD-E01",
}
LEADING_ID_RE = re.compile(r"^\s*\[(CD-[A-Za-z0-9][A-Za-z0-9_-]*)\]")


def now_iso():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def resolve_session_id():
    """Resolve current session id across Antigravity, Claude, and Codex.

    Explicit CD_SID wins. When ANTIGRAVITY_SOURCE_METADATA is present (running
    inside Antigravity CLI), prefer its conversationId over any inherited
    CLAUDE_* / CODEX_* env vars from an outer shell.
    """
    explicit = (os.environ.get("CD_SID") or "").strip()
    if explicit:
        return explicit
    raw_meta = (os.environ.get("ANTIGRAVITY_SOURCE_METADATA") or "").strip()
    if raw_meta:
        try:
            meta = json.loads(raw_meta)
            if isinstance(meta, dict):
                tool = meta.get("tool") or {}
                cid = (tool.get("conversationId") if isinstance(tool, dict) else None) or meta.get("conversationId") or ""
                if isinstance(cid, str) and cid.strip():
                    return cid.strip()
        except (ValueError, TypeError):
            pass
    for var in ("CLAUDE_CODE_SESSION_ID", "CLAUDE_SESSION_ID", "CODEX_THREAD_ID"):
        val = (os.environ.get(var) or "").strip()
        if val:
            return val
    return ""


def find_orca_bin():
    """Locate Orca CLI cleanly; avoid /usr/bin/orca screen-reader outside Orca."""
    for env_var in ("ORCA_CLI_COMMAND", "CD_ORCA_FALLBACK_BIN"):
        env_cmd = (os.environ.get(env_var) or "").strip()
        if env_cmd and os.path.isfile(env_cmd) and os.access(env_cmd, os.X_OK):
            return env_cmd

    in_orca = bool(
        os.environ.get("TERM_PROGRAM") == "Orca"
        or os.environ.get("ORCA_PANE_KEY")
        or os.environ.get("ORCA_TERMINAL_HANDLE")
    )
    if in_orca:
        p = shutil.which("orca")
        if p and os.path.realpath(p) != "/usr/bin/orca":
            return p

    ide = shutil.which("orca-ide")
    if ide:
        return ide
    return ""


def find_conductor_dir(start_path=None):
    """Physical path to nearest ancestor `.conductor/`, or ''."""
    if start_path is not None and not str(start_path).strip():
        return ""
    d = os.path.abspath(start_path or os.getcwd())
    while True:
        cand = os.path.join(d, ".conductor")
        if os.path.isdir(cand):
            return os.path.realpath(cand)
        parent = os.path.dirname(d)
        if parent == d:
            return ""
        d = parent


def find_project_root(start_path=None):
    """Logical directory holding `.conductor/`, else git toplevel, else cwd."""
    d = os.path.abspath(start_path or os.getcwd())
    cur = d
    while True:
        if os.path.isdir(os.path.join(cur, ".conductor")):
            return cur
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
    try:
        out = subprocess.check_output(
            ["git", "rev-parse", "--show-toplevel"],
            cwd=d,
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        if out:
            return out
    except (OSError, subprocess.CalledProcessError):
        pass
    return d


def _worktree_path_from_id(wt_id):
    wt_id = (wt_id or "").strip()
    if "::" in wt_id:
        return wt_id.split("::")[1]
    return ""


def env_worktree_owns_conductor(conductor_dir):
    """Guard against tests in /tmp stamping an inherited live Orca terminal."""
    if os.environ.get("CD_ORCA_DISABLE") == "1":
        return False
    if not conductor_dir:
        return False
    wt_path = _worktree_path_from_id(os.environ.get("ORCA_WORKTREE_ID"))
    if not wt_path:
        return True
    real_cd = os.path.realpath(conductor_dir)
    wt_cd = find_conductor_dir(wt_path)
    if wt_cd and wt_cd == real_cd:
        return True
    real_wt = os.path.realpath(wt_path)
    proj_logical = os.path.abspath(os.path.dirname(conductor_dir))
    proj_real = os.path.dirname(real_cd)
    for base in (proj_logical, proj_real):
        if base == real_wt or base.startswith(real_wt + os.sep) or real_wt.startswith(base + os.sep):
            return True
    return False


def run_orca(args):
    """Execute `orca ...` and return (rc, json_dict_or_None, raw_stdout, raw_stderr)."""
    orca = find_orca_bin()
    if not orca:
        return 127, None, "", "orca CLI not found"
    try:
        proc = subprocess.run(
            [orca] + list(args),
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError as e:
        return 127, None, "", str(e)
    data = None
    out = (proc.stdout or "").strip()
    if out:
        try:
            data = json.loads(out)
        except ValueError:
            pass
    return proc.returncode, data, out, (proc.stderr or "").strip()


def orca_terminals(worktree_selector=None):
    args = ["terminal", "list", "--limit", "200", "--json"]
    if worktree_selector:
        args = ["terminal", "list", "--worktree", worktree_selector, "--limit", "200", "--json"]
    rc, data, _, _ = run_orca(args)
    if rc != 0 or not isinstance(data, dict) or not data.get("ok"):
        return []
    res = data.get("result") or {}
    terms = res.get("terminals") if isinstance(res, dict) else None
    return [t for t in terms if isinstance(t, dict)] if isinstance(terms, list) else []


def orca_worktrees():
    rc, data, _, _ = run_orca(["worktree", "ps", "--limit", "200", "--json"])
    if rc != 0 or not isinstance(data, dict) or not data.get("ok"):
        return []
    res = data.get("result") or {}
    wts = res.get("worktrees") if isinstance(res, dict) else None
    return [w for w in wts if isinstance(w, dict)] if isinstance(wts, list) else []


def terminal_pane_key(term):
    if not isinstance(term, dict):
        return ""
    if term.get("paneKey"):
        return term["paneKey"]
    tab = term.get("tabId") or ""
    leaf = term.get("leafId") or ""
    return f"{tab}:{leaf}" if tab and leaf else ""


def _agent_state(ag):
    if not isinstance(ag, dict):
        return "?"
    ps = ag.get("programStatus")
    if isinstance(ps, dict) and ps.get("state"):
        return str(ps["state"])
    return str(ag.get("state") or "?")


def load_registry(conductor_dir):
    if not conductor_dir:
        return {}
    reg_path = os.path.join(conductor_dir, "registry.json")
    try:
        with open(reg_path, "r", encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


# ---------------------------------------------------------------------------
# Persistent Federation Topology (.conductor/federation.yaml)
# ---------------------------------------------------------------------------

def _parse_yaml_or_json(path):
    text = open(path, "r", encoding="utf-8").read()
    if path.endswith(".json"):
        return json.loads(text)
    try:
        import yaml
    except ImportError as e:
        raise RuntimeError(
            f"cannot parse {path}: PyYAML is required for YAML federation files "
            f"(install PyYAML or use .conductor/federation.json)"
        ) from e
    return yaml.safe_load(text) or {}


def find_federation_file(start_path=None):
    """Walk up from start_path (never volatile ~) to find `.conductor/federation.yaml`."""
    d = os.path.abspath(start_path or os.getcwd())
    if os.path.basename(d) == ".conductor":
        d = os.path.dirname(d)
    home_real = os.path.realpath(os.path.expanduser("~"))
    while True:
        real_d = os.path.realpath(d)
        if real_d != home_real:
            for fname in ("federation.yaml", "federation.yml", "federation.json"):
                cand = os.path.join(d, ".conductor", fname)
                if os.path.isfile(cand):
                    return cand
        parent = os.path.dirname(d)
        if parent == d:
            return ""
        d = parent


def load_federation(start_conductor_dir=None):
    """Load persistent federation entries."""
    entries = []
    seen_cd = {}

    def add_entry(alias, proj_root, extra_aliases=None):
        proj_root = os.path.abspath(proj_root)
        cd = os.path.join(proj_root, ".conductor")
        if not os.path.isdir(cd):
            return
        real_cd = os.path.realpath(cd)
        reg = load_registry(real_cd)
        proj_name = (reg.get("project") or os.path.basename(proj_root) or alias).strip()
        aliases = []
        for a in [alias, os.path.basename(proj_root), proj_name] + list(extra_aliases or []):
            a = (str(a) if a is not None else "").strip()
            if a and a not in aliases:
                aliases.append(a)
        if real_cd in seen_cd:
            existing = seen_cd[real_cd]
            for a in aliases:
                if a not in existing["aliases"]:
                    existing["aliases"].append(a)
            return
        ent = {
            "alias": alias or os.path.basename(proj_root),
            "aliases": aliases,
            "project_root": proj_root,
            "conductor_dir": real_cd,
            "project_name": proj_name,
        }
        entries.append(ent)
        seen_cd[real_cd] = ent

    start_cd = os.path.realpath(start_conductor_dir) if start_conductor_dir else find_conductor_dir()
    fed_file = find_federation_file(os.path.dirname(start_cd) if start_cd else os.getcwd())
    if fed_file:
        fed_base = os.path.dirname(os.path.dirname(os.path.abspath(fed_file)))
        try:
            doc = _parse_yaml_or_json(fed_file)
        except Exception as e:
            print(f"warning: {e}", file=sys.stderr)
            doc = {}
        if isinstance(doc, dict):
            root_alias = (doc.get("root_alias") or "").strip()
            projects = doc.get("projects") or {}
            if isinstance(projects, dict):
                for alias, spec in projects.items():
                    if isinstance(spec, str):
                        p = spec.strip()
                        extras = []
                    elif isinstance(spec, dict):
                        p = (spec.get("path") or "").strip()
                        extras = spec.get("aliases") or []
                    else:
                        continue
                    if not p:
                        continue
                    abs_p = p if os.path.isabs(p) else os.path.normpath(os.path.join(fed_base, p))
                    add_entry(str(alias).strip(), abs_p, extras)
            elif isinstance(projects, list):
                for item in projects:
                    if isinstance(item, dict) and item.get("path"):
                        p = str(item["path"]).strip()
                        abs_p = p if os.path.isabs(p) else os.path.normpath(os.path.join(fed_base, p))
                        add_entry(str(item.get("alias") or item.get("name") or os.path.basename(abs_p)), abs_p, item.get("aliases"))
            if root_alias:
                add_entry(root_alias, fed_base)
            else:
                add_entry(os.path.basename(fed_base), fed_base)

    if start_cd:
        proj_root = os.path.dirname(start_cd)
        add_entry(os.path.basename(proj_root), proj_root)

    return entries


def alias_for_conductor(conductor_dir, fed_entries):
    real_cd = os.path.realpath(conductor_dir) if conductor_dir else ""
    for ent in fed_entries:
        if ent["conductor_dir"] == real_cd:
            return ent["alias"]
    if real_cd:
        return os.path.basename(os.path.dirname(real_cd))
    return ""


# ---------------------------------------------------------------------------
# Pane sidecar store (secondary fallback only; Orca live state is primary)
# ---------------------------------------------------------------------------

def pane_store_path(conductor_dir):
    return os.path.join(conductor_dir, "runtime", "orca-panes.json")


def load_pane_store(conductor_dir):
    path = pane_store_path(conductor_dir)
    if not os.path.isfile(path):
        return {"schema_version": 1, "panes": {}}
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, dict) and isinstance(data.get("panes"), dict):
            return data
    except (OSError, ValueError):
        pass
    return {"schema_version": 1, "panes": {}}


def write_pane_store(conductor_dir, data):
    rt_dir = os.path.join(conductor_dir, "runtime")
    os.makedirs(rt_dir, exist_ok=True)
    path = pane_store_path(conductor_dir)
    tmp_path = os.path.join(rt_dir, f".orca-panes.{os.getpid()}.tmp")
    with open(tmp_path, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write("\n")
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp_path, path)


@contextmanager
def locked_pane_store(conductor_dir):
    rt_dir = os.path.join(conductor_dir, "runtime")
    os.makedirs(rt_dir, exist_ok=True)
    lock_path = os.path.join(rt_dir, "orca-panes.lock")
    lock_fd = open(lock_path, "a+")
    try:
        fcntl.flock(lock_fd.fileno(), fcntl.LOCK_EX)
        data = load_pane_store(conductor_dir)
        yield data
        write_pane_store(conductor_dir, data)
    finally:
        try:
            fcntl.flock(lock_fd.fileno(), fcntl.LOCK_UN)
        finally:
            lock_fd.close()


# ---------------------------------------------------------------------------
# Canonical [CD-NNN] Title Enforcement (prefix-only matching, fixes B1 & I6)
# ---------------------------------------------------------------------------

def normalize_branch_id(raw):
    s = (raw or "").strip()
    if len(s) >= 2 and s.startswith("[") and s.endswith("]"):
        s = s[1:-1].strip()
    if not s:
        return ""
    return ROLE_ALIASES.get(s.lower(), s)


def leading_branch_id(text):
    """Return the Conductor ID ONLY if it is the leading `[CD-NNN]` prefix (prevents B1 mis-addressing)."""
    m = LEADING_ID_RE.match(text or "")
    return m.group(1) if m else ""


def ensure_bracketed_title(branch_id, raw_title):
    """Guarantee stable leading `[CD-NNN]` prefix."""
    prefix = f"[{branch_id}]"
    title = (raw_title or "").strip()
    if not title or title == branch_id:
        return f"{prefix} branch"
    if leading_branch_id(title) == branch_id:
        return title
    return f"{prefix} {title}"


def stable_title_for(conductor_dir, branch_id):
    branch_id = normalize_branch_id(branch_id)
    reg = load_registry(conductor_dir)
    proj = (reg.get("project") or "").strip()
    if branch_id == "CD-MAIN":
        return f"[CD-MAIN][master] {proj}".strip() if proj else "[CD-MAIN][master]"
    if branch_id == "CD-E01":
        return "[CD-E01][sidecar][explainer] Dirty questions"
    if branch_id == "CD-S01":
        return f"[CD-S01][secretary] {proj}".strip() if proj else "[CD-S01][secretary] Multi-branch Coordinator"
    entry = (reg.get("branches") or {}).get(branch_id) or {}
    st = (entry.get("stable_title") or "").strip()
    if st:
        return ensure_bracketed_title(branch_id, st)
    t = (entry.get("title") or "").strip()
    if t:
        return f"[{branch_id}] {t}"
    return f"[{branch_id}] branch"


# ---------------------------------------------------------------------------
# Live Orca Addressing (Primary) + Sidecar Fallback (Secondary)
# ---------------------------------------------------------------------------

def _matches_branch_prefix(text, branch_id):
    """Strict leading-prefix match: `[CD-020] follow-up to [CD-019]` matches ONLY CD-020."""
    return leading_branch_id(text) == branch_id


def resolve_target_spec(raw_target, current_cd=None, worktrees=None):
    """Parse `<target>` into (resolved_conductor_dir_or_sentinel, branch_id, is_direct_handle).

    Fixes I5 (bare target outside any .conductor fails closed as __UNRESOLVED__)
    and I6 (uses rsplit('/', 1) so ../models/CD-007 resolves cleanly).
    """
    raw = (raw_target or "").strip()
    if not raw:
        return "__UNRESOLVED__", "", False
    if raw.startswith("term_"):
        return "", raw, True

    mine = os.path.realpath(current_cd) if current_cd else find_conductor_dir()
    if "/" not in raw:
        bid = normalize_branch_id(raw)
        if not mine:
            return "__UNRESOLVED__", bid, False
        return mine, bid, False

    proj_key, bid_raw = raw.rsplit("/", 1)
    proj_key = proj_key.strip()
    bid = normalize_branch_id(bid_raw)
    if not proj_key or not bid:
        return "__UNRESOLVED__", bid, False

    # 1. Persistent federation.yaml lookup
    fed = load_federation(mine)
    pk_low = proj_key.lower()
    for ent in fed:
        if any(a.lower() == pk_low for a in ent["aliases"]):
            return ent["conductor_dir"], bid, False

    # 2. Direct relative/absolute directory path check (e.g. ../models/CD-007)
    base_root = os.path.dirname(mine) if mine else os.getcwd()
    for cand_root in (proj_key, os.path.join(base_root, proj_key)):
        if os.path.isdir(os.path.join(cand_root, ".conductor")):
            return os.path.realpath(os.path.join(cand_root, ".conductor")), bid, False

    # 3. Dynamic discovery against live Orca worktrees
    wts = worktrees if worktrees is not None else orca_worktrees()
    for wt in wts:
        if not isinstance(wt, dict):
            continue
        wpath = wt.get("path") or ""
        wcd = find_conductor_dir(wpath)
        if not wcd:
            continue
        wroot = os.path.dirname(wcd)
        reg = load_registry(wcd)
        names = {
            os.path.basename(wroot).lower(),
            str(reg.get("project") or "").strip().lower(),
            str(wt.get("repo") or "").strip().lower(),
        }
        if pk_low in names:
            return wcd, bid, False

    return "__UNRESOLVED__", bid, False


def _index_live_orca(worktrees=None, terminals=None):
    wts = worktrees if worktrees is not None else orca_worktrees()
    terms = terminals if terminals is not None else orca_terminals()
    term_by_pk = {}
    term_by_handle = {}
    for t in terms:
        if not isinstance(t, dict):
            continue
        pk = terminal_pane_key(t)
        h = t.get("handle") or ""
        if pk:
            term_by_pk[pk] = t
        if h:
            term_by_handle[h] = t

    agents_by_pk = {}
    agents_by_handle = {}
    agent_records = []
    for wt in wts:
        if not isinstance(wt, dict):
            continue
        wpath = wt.get("path") or ""
        wcd = find_conductor_dir(wpath)
        for ag in wt.get("agents") or []:
            if not isinstance(ag, dict):
                continue
            pk = ag.get("paneKey") or ""
            addr = ag.get("address") or ""
            t = term_by_pk.get(pk) or term_by_handle.get(addr)
            handle = addr or (t.get("handle") if t else "")
            if pk:
                agents_by_pk[pk] = ag
            if handle:
                agents_by_handle[handle] = ag
            agent_records.append({
                "worktree": wt,
                "conductor_dir": wcd,
                "agent": ag,
                "terminal": t,
                "handle": handle,
                "pane_key": pk or (terminal_pane_key(t) if t else ""),
                "conversation_name": ag.get("conversationName") or "",
                "title": (t.get("title") if t else "") or "",
            })
    return wts, terms, term_by_pk, term_by_handle, agents_by_pk, agents_by_handle, agent_records


def resolve_live_cmd(term, agents_by_pk, agents_by_handle=None, agent=None):
    ag = agent
    if ag is None and isinstance(term, dict):
        pk = terminal_pane_key(term)
        h = term.get("handle") or ""
        ag = agents_by_pk.get(pk) or (agents_by_handle or {}).get(h)
    if isinstance(ag, dict):
        if ag.get("hasLivePty") is False or ag.get("orphaned") is True:
            return "bash"
        if ag.get("hasLivePty") is True:
            return ag.get("agentType") or (term.get("agentIdentity") if isinstance(term, dict) else "") or "agent"
    ident = (term.get("agentIdentity") if isinstance(term, dict) else "") or ""
    return ident if ident else "bash"


def _record_branch_id(rec):
    """Title-first leading `[CD-NNN]` extraction (fixes I1 & B1)."""
    return leading_branch_id(rec["title"]) or leading_branch_id(rec["conversation_name"])


def find_pane(target_spec, conductor_dir=None, worktrees=None, terminals=None):
    """Resolve `<target>` to `(terminal_like_dict, live_cmd, resolved_conductor_dir)` using live Orca state first."""
    if not target_spec:
        return None, "", ""

    wts, terms, term_by_pk, term_by_handle, agents_by_pk, agents_by_handle, agent_records = _index_live_orca(
        worktrees=worktrees, terminals=terminals
    )
    target_cd, branch_id, is_direct = resolve_target_spec(target_spec, current_cd=conductor_dir, worktrees=wts)

    if is_direct:
        t = term_by_handle.get(branch_id)
        ag = agents_by_handle.get(branch_id)
        if t or ag:
            synth = t or {
                "handle": branch_id,
                "paneKey": ag.get("paneKey", ""),
                "title": ag.get("conversationName") or "",
                "connected": True,
            }
            wcd = find_conductor_dir((t.get("worktreePath") if t else "") or "")
            return synth, resolve_live_cmd(t, agents_by_pk, agents_by_handle, agent=ag), wcd
        return None, "", ""

    if target_cd == "__UNRESOLVED__" or not target_cd or not branch_id:
        return None, "", ""

    # Pass 1 (PRIMARY): live Orca `worktree ps` agents matched by (owning .conductor, leading [CD-NNN] prefix)
    candidates = []
    for rec in agent_records:
        if rec["conductor_dir"] != target_cd:
            continue
        if not (_matches_branch_prefix(rec["title"], branch_id) or _matches_branch_prefix(rec["conversation_name"], branch_id)):
            continue
        if not rec["handle"]:
            continue
        ag = rec["agent"]
        live_pty = ag.get("hasLivePty") is not False
        not_orphaned = ag.get("orphaned") is not True
        title_match = _matches_branch_prefix(rec["title"], branch_id)
        updated = ag.get("updatedAt") or ag.get("stateStartedAt") or 0
        candidates.append(((live_pty, not_orphaned, title_match, updated), rec))

    if candidates:
        candidates.sort(key=lambda x: x[0], reverse=True)
        best = candidates[0][1]
        term_dict = best["terminal"] or {
            "handle": best["handle"],
            "paneKey": best["pane_key"],
            "worktreePath": (best["worktree"].get("path") or ""),
            "worktreeId": (best["worktree"].get("worktreeId") or ""),
            "title": best["title"] or best["conversation_name"],
            "connected": True,
        }
        cmd = resolve_live_cmd(best["terminal"], agents_by_pk, agents_by_handle, agent=best["agent"])
        return term_dict, cmd, best["conductor_dir"]

    # Pass 2: live Orca terminals with leading `[CD-NNN]` tab title
    for t in terms:
        if not isinstance(t, dict) or not t.get("connected", True):
            continue
        if not _matches_branch_prefix(t.get("title") or "", branch_id):
            continue
        t_cd = find_conductor_dir(t.get("worktreePath") or "")
        if t_cd != target_cd:
            continue
        return t, resolve_live_cmd(t, agents_by_pk, agents_by_handle), t_cd

    # Pass 3 (FALLBACK): `.conductor/runtime/orca-panes.json` sidecar
    store = load_pane_store(target_cd)
    for entry in (store.get("panes") or {}).values():
        if not isinstance(entry, dict) or entry.get("branch_id") != branch_id:
            continue
        owner = entry.get("conductor_dir") or target_cd
        if os.path.realpath(owner) != target_cd:
            continue
        pk = entry.get("pane_key") or ""
        h = entry.get("terminal_handle") or ""
        t = (term_by_pk.get(pk) if pk else None) or (term_by_handle.get(h) if h else None)
        if isinstance(t, dict) and t.get("connected", True):
            if h != t.get("handle"):
                try:
                    with locked_pane_store(target_cd) as live_store:
                        for v in (live_store.get("panes") or {}).values():
                            if isinstance(v, dict) and v.get("branch_id") == branch_id and (
                                not v.get("pane_key") or v.get("pane_key") == terminal_pane_key(t)
                            ):
                                v["terminal_handle"] = t.get("handle")
                                v["updated_at"] = now_iso()
                except OSError:
                    pass
            return t, resolve_live_cmd(t, agents_by_pk, agents_by_handle), target_cd

    return None, "", ""


def lookup_terminal_by_id(ident, terms):
    if not ident:
        return None
    for t in terms:
        if isinstance(t, dict) and (t.get("handle") == ident or terminal_pane_key(t) == ident):
            return t
    return None


def stamp_pane(branch_id, ident="", conductor_dir="", session_id="", engine=""):
    branch_id = normalize_branch_id(branch_id)
    cd = os.path.realpath(conductor_dir) if conductor_dir else find_conductor_dir()
    if not cd:
        return ""
    using_env = not ident
    if using_env and not env_worktree_owns_conductor(cd):
        return ""

    target_handle = (os.environ.get("ORCA_TERMINAL_HANDLE") or "").strip() if using_env else ident
    target_pk = (os.environ.get("ORCA_PANE_KEY") or "").strip() if using_env else ident
    if not target_handle and not target_pk:
        return ""

    terms = orca_terminals()
    term = lookup_terminal_by_id(target_handle, terms) or lookup_terminal_by_id(target_pk, terms)

    handle = (term.get("handle") if term else "") or (
        target_handle if target_handle.startswith("term_") else ""
    ) or target_pk
    pk = (terminal_pane_key(term) if term else "") or (
        target_pk if ":" in target_pk else ""
    )
    tab_id = (term.get("tabId") if term else "") or (os.environ.get("ORCA_TAB_ID") if using_env else "") or (
        pk.split(":", 1)[0] if ":" in pk else ""
    )
    wt_id = (term.get("worktreeId") if term else "") or (os.environ.get("ORCA_WORKTREE_ID") if using_env else "")
    wt_path = (term.get("worktreePath") if term else "") or _worktree_path_from_id(wt_id)
    if not handle and not pk:
        return ""

    store_key = pk or handle
    title = stable_title_for(cd, branch_id)

    with locked_pane_store(cd) as store:
        panes = store.setdefault("panes", {})
        for k in list(panes.keys()):
            v = panes[k]
            if not isinstance(v, dict):
                continue
            same_term = (pk and v.get("pane_key") == pk) or (handle and v.get("terminal_handle") == handle)
            if same_term and k != store_key:
                del panes[k]
        prev = panes.get(store_key) or {}
        panes[store_key] = {
            "terminal_handle": handle,
            "pane_key": pk or prev.get("pane_key", ""),
            "tab_id": tab_id or prev.get("tab_id", ""),
            "worktree_id": wt_id or prev.get("worktree_id", ""),
            "worktree_path": wt_path or prev.get("worktree_path", ""),
            "branch_id": branch_id,
            "conductor_dir": cd,
            "session_id": session_id or prev.get("session_id", ""),
            "engine": engine or prev.get("engine", ""),
            "title": title,
            "updated_at": now_iso(),
        }

    if handle and os.environ.get("CD_ORCA_NO_RENAME") != "1":
        run_orca(["terminal", "rename", "--terminal", handle, "--title", title, "--json"])
    return handle


def cmd_brand_pane(args):
    if not args:
        print("brand-pane: branch id required", file=sys.stderr)
        return 2
    branch_id = normalize_branch_id(args[0])
    ident = args[1] if len(args) > 1 else ""
    cd_dir = args[2] if len(args) > 2 else ""
    stamp_pane(branch_id, ident=ident, conductor_dir=cd_dir)
    return 0


def cmd_sync_session_pane(args):
    if len(args) < 2:
        return 1
    sid, branch_id = args[0], normalize_branch_id(args[1])
    cd_dir = args[2] if len(args) > 2 else ""
    if not sid or not branch_id:
        return 1
    cd = os.path.realpath(cd_dir) if cd_dir else find_conductor_dir()
    if not cd or not env_worktree_owns_conductor(cd):
        return 1
    if not (os.environ.get("ORCA_TERMINAL_HANDLE") or os.environ.get("ORCA_PANE_KEY")):
        return 1
    engine = ""
    if branch_id not in ("CD-MAIN", "CD-E01", "CD-S01"):
        reg = load_registry(cd)
        engine = ((reg.get("branches") or {}).get(branch_id) or {}).get("engine") or ""
    handle = stamp_pane(branch_id, conductor_dir=cd, session_id=sid, engine=engine)
    if not handle:
        return 1
    print(handle)
    return 0


def cmd_clear_session_pane(args):
    sid = args[0] if args else ""
    if not sid:
        return 1
    cd = find_conductor_dir()
    if not cd or not env_worktree_owns_conductor(cd):
        return 1
    env_handle = (os.environ.get("ORCA_TERMINAL_HANDLE") or "").strip()
    env_pk = (os.environ.get("ORCA_PANE_KEY") or "").strip()
    cleared_handle = ""
    cleared_branch = ""
    with locked_pane_store(cd) as store:
        panes = store.get("panes") or {}
        for k in list(panes.keys()):
            v = panes[k]
            if not isinstance(v, dict):
                continue
            if (sid and v.get("session_id") == sid) or (
                (env_pk and v.get("pane_key") == env_pk)
                or (env_handle and v.get("terminal_handle") == env_handle)
            ):
                cleared_handle = v.get("terminal_handle") or env_handle
                cleared_branch = v.get("branch_id") or ""
                del panes[k]
    if cleared_handle and cleared_branch and os.environ.get("CD_ORCA_NO_RENAME") != "1":
        terms = orca_terminals()
        term = lookup_terminal_by_id(cleared_handle, terms)
        cur_title = (term.get("title") if term else "") or ""
        if cur_title == cleared_branch or _matches_branch_prefix(cur_title, cleared_branch):
            run_orca(["terminal", "rename", "--terminal", cleared_handle, "--title", "unbound", "--json"])
    return 0


def cmd_stamp_conductor(args):
    ident = args[0] if len(args) > 0 else ""
    cd_dir = args[1] if len(args) > 1 else ""
    cd = os.path.realpath(cd_dir) if cd_dir else find_conductor_dir()
    if not cd:
        return 0
    using_env = not ident
    if using_env and not env_worktree_owns_conductor(cd):
        return 0
    pk = (os.environ.get("ORCA_PANE_KEY") or "").strip() if using_env else ident
    h = (os.environ.get("ORCA_TERMINAL_HANDLE") or "").strip() if using_env else ident
    if not pk and not h:
        return 0
    with locked_pane_store(cd) as store:
        panes = store.setdefault("panes", {})
        for v in panes.values():
            if not isinstance(v, dict):
                continue
            if (pk and v.get("pane_key") == pk) or (h and v.get("terminal_handle") == h):
                v["conductor_dir"] = cd
                v["updated_at"] = now_iso()
    return 0


def cmd_recover_branch(args):
    if len(args) < 1:
        return 1
    cd = os.path.realpath(args[0])
    if not os.path.isdir(cd) or not env_worktree_owns_conductor(cd):
        return 1
    pk = (os.environ.get("ORCA_PANE_KEY") or "").strip()
    h = (os.environ.get("ORCA_TERMINAL_HANDLE") or "").strip()
    if not pk and not h:
        return 1
    store = load_pane_store(cd)
    for v in (store.get("panes") or {}).values():
        if not isinstance(v, dict):
            continue
        owner = v.get("conductor_dir") or ""
        if owner and os.path.realpath(owner) != cd:
            continue
        if (pk and v.get("pane_key") == pk) or (h and v.get("terminal_handle") == h):
            bid = v.get("branch_id") or ""
            if bid:
                print(bid)
                return 0
    return 1


def cmd_find_pane(args):
    if not args:
        return 0
    term, cmd, _ = find_pane(args[0])
    if term:
        print(f"{term['handle']}|{cmd}")
    return 0


def cmd_focus_branch(args):
    if not args:
        print("focus-branch: branch id required", file=sys.stderr)
        return 2
    target = args[0]
    term, _, _ = find_pane(target)
    if not term:
        print(f"focus-branch: no live Orca terminal found for {target}", file=sys.stderr)
        return 1
    rc, data, _, err = run_orca(["terminal", "switch", "--terminal", term["handle"], "--json"])
    if rc != 0 or (isinstance(data, dict) and data.get("ok") is False):
        print(f"focus-branch: orca terminal switch failed for {term['handle']}: {err}", file=sys.stderr)
        return 1
    print(f"FOCUSED {target} {term['handle']}")
    return 0


def cmd_list_panes(args=None):
    show_all = "--all" in (args or [])
    mine = find_conductor_dir()
    fed = load_federation(mine)
    _, terms, _, _, agents_by_pk, agents_by_handle, agent_records = _index_live_orca()
    if not terms and not agent_records:
        print("(no live Orca terminals)")
        return 0

    branch_by_pk = {}
    branch_by_handle = {}
    for ent in (fed if show_all else ([e for e in fed if e["conductor_dir"] == mine] if mine else [])):
        for v in (load_pane_store(ent["conductor_dir"]).get("panes") or {}).values():
            if not isinstance(v, dict) or not v.get("branch_id"):
                continue
            if v.get("pane_key"):
                branch_by_pk[v["pane_key"]] = v["branch_id"]
            if v.get("terminal_handle"):
                branch_by_handle[v["terminal_handle"]] = v["branch_id"]

    seen_handles = set()
    count = 0
    for rec in agent_records:
        cd = rec["conductor_dir"]
        if not show_all and mine and cd != mine:
            continue
        h = rec["handle"]
        if not h or h in seen_handles:
            continue
        seen_handles.add(h)
        bid = _record_branch_id(rec) or branch_by_pk.get(rec["pane_key"]) or branch_by_handle.get(h) or ""
        proj = alias_for_conductor(cd, fed) if show_all else ""
        label = f"{proj}/{bid}" if (proj and bid) else (bid or proj)
        ag = rec["agent"]
        state = _agent_state(ag)
        cmd = resolve_live_cmd(rec["terminal"], agents_by_pk, agents_by_handle, agent=ag)
        title = (rec["title"] or rec["conversation_name"]).replace("\n", " ")
        print(f"{h}  branch={label}  state={state}  cmd={cmd}  title={title}")
        count += 1

    for t in terms:
        h = t.get("handle") or ""
        if not h or h in seen_handles:
            continue
        t_cd = find_conductor_dir(t.get("worktreePath") or "")
        if not show_all and mine and t_cd != mine:
            continue
        seen_handles.add(h)
        pk = terminal_pane_key(t)
        bid = leading_branch_id(t.get("title") or "") or branch_by_pk.get(pk) or branch_by_handle.get(h) or ""
        proj = alias_for_conductor(t_cd, fed) if show_all else ""
        label = f"{proj}/{bid}" if (proj and bid) else (bid or proj)
        cmd = resolve_live_cmd(t, agents_by_pk, agents_by_handle)
        title = (t.get("title") or "").replace("\n", " ")
        print(f"{h}  branch={label}  state=live  cmd={cmd}  title={title}")
        count += 1

    if count == 0:
        print("(no Orca terminals in this conductor workspace)")
    return 0


# ---------------------------------------------------------------------------
# Item 5: Live Orca-driven `status [--all] [--json] [--unlock] [--lock]`
# ---------------------------------------------------------------------------

def _fmt_duration_ms(ts_ms, now_ms):
    if not isinstance(ts_ms, (int, float)) or ts_ms <= 0:
        return "-"
    sec = max(0, int((now_ms - ts_ms) / 1000))
    if sec < 60:
        return f"{sec}s"
    if sec < 3600:
        return f"{sec // 60}m"
    if sec < 86400:
        h, m = divmod(sec // 60, 60)
        return f"{h}h{m:02d}m" if m else f"{h}h"
    return f"{sec // 86400}d"


def _clean_preview(raw, max_len=78):
    if not raw:
        return ""
    s = re.sub(r"[\r\n]+", " ⏎ ", str(raw))
    s = re.sub(r"[•⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏⣽⣻⢿⡿⣟⣯⣷]+", " ", s)
    s = re.sub(r"\s+", " ", s).strip()
    if len(s) > max_len:
        s = s[: max_len - 1].rstrip() + "…"
    return s


def _agent_preview(rec):
    """Per-agent preview only; only fall back to worktree.preview if worktree has a single agent (fixes B3)."""
    ag = rec["agent"]
    raw = ag.get("lastAssistantMessage") or ag.get("preview") or ""
    if not raw:
        wt_agents = rec["worktree"].get("agents") or []
        if len(wt_agents) == 1:
            raw = rec["worktree"].get("preview") or ""
    return _clean_preview(raw)


def cmd_status(args):
    show_all = "--all" in args
    as_json = "--json" in args
    mine = find_conductor_dir()

    # M8: handle --unlock / --lock directly
    if mine:
        flag_path = os.path.join(mine, ".firewall-off")
        if "--unlock" in args:
            open(flag_path, "a").close()
            if not as_json:
                print("read-firewall: RELAXED (.conductor/.firewall-off created)")
        elif "--lock" in args:
            try:
                os.unlink(flag_path)
            except FileNotFoundError:
                pass
            if not as_json:
                print("read-firewall: ACTIVE (.conductor/.firewall-off removed)")

    fed = load_federation(mine)
    _, _, _, _, _, _, agent_records = _index_live_orca()

    projects = []
    seen_cd = set()
    if show_all:
        for ent in fed:
            projects.append(ent)
            seen_cd.add(ent["conductor_dir"])
        for rec in agent_records:
            cd = rec["conductor_dir"]
            if cd and cd not in seen_cd and os.path.isfile(os.path.join(cd, "registry.json")):
                proot = os.path.dirname(cd)
                reg = load_registry(cd)
                projects.append({
                    "alias": os.path.basename(proot),
                    "aliases": [os.path.basename(proot), str(reg.get("project") or "")],
                    "project_root": proot,
                    "conductor_dir": cd,
                    "project_name": reg.get("project") or os.path.basename(proot),
                })
                seen_cd.add(cd)
    elif mine:
        match = [e for e in fed if e["conductor_dir"] == mine]
        if match:
            projects = match
        else:
            proot = os.path.dirname(mine)
            reg = load_registry(mine)
            projects = [{
                "alias": os.path.basename(proot),
                "aliases": [os.path.basename(proot)],
                "project_root": proot,
                "conductor_dir": mine,
                "project_name": reg.get("project") or os.path.basename(proot),
            }]

    if not projects:
        if as_json:
            print(json.dumps({"projects": []}, ensure_ascii=False))
        else:
            print("No .conductor found — run /cd-init.")
        return 0

    now_ms = int(time.time() * 1000)

    live_by_key = {}
    for rec in agent_records:
        cd = rec["conductor_dir"]
        if not cd or (not show_all and mine and cd != mine):
            continue
        bid = _record_branch_id(rec)
        if not bid:
            store = load_pane_store(cd)
            for v in (store.get("panes") or {}).values():
                if isinstance(v, dict) and (
                    (rec["pane_key"] and v.get("pane_key") == rec["pane_key"])
                    or (rec["handle"] and v.get("terminal_handle") == rec["handle"])
                ):
                    bid = v.get("branch_id") or ""
                    break
        if not bid:
            continue
        key = (cd, bid)
        ag = rec["agent"]
        score = (
            ag.get("hasLivePty") is not False,
            ag.get("orphaned") is not True,
            ag.get("updatedAt") or ag.get("stateStartedAt") or 0,
        )
        prev = live_by_key.get(key)
        if prev is None or score > prev[0]:
            live_by_key[key] = (score, rec)

    report_projects = []
    for ent in projects:
        cd = ent["conductor_dir"]
        reg = load_registry(cd)
        branches = reg.get("branches") or {}
        master_info = reg.get("master") or {}
        rows = []

        for special_id, role_label in (("CD-MAIN", "master"), ("CD-S01", "secretary"), ("CD-E01", "explainer")):
            pair = live_by_key.get((cd, special_id))
            if pair:
                rec = pair[1]
                ag = rec["agent"]
                state = _agent_state(ag)
                if ag.get("orphaned"):
                    state = "orphaned"
                elif ag.get("hasLivePty") is False:
                    state = "exited"
                ref_ts = ag.get("stateStartedAt") or ag.get("updatedAt") or ag.get("lastOutputAt") or 0
                rows.append({
                    "id": special_id,
                    "qualified_id": f"{ent['alias']}/{special_id}" if show_all else special_id,
                    "role": role_label,
                    "reg_status": role_label,
                    "wave": None,
                    "stale": False,
                    "title": rec["title"] or rec["conversation_name"] or role_label,
                    "live": True,
                    "state": state,
                    "engine": ag.get("agentType") or "",
                    "handle": rec["handle"],
                    "duration": _fmt_duration_ms(ref_ts, now_ms),
                    "tool": ag.get("toolName") or "",
                    "preview": _agent_preview(rec),
                })

        for bid, b in branches.items():
            if not isinstance(b, dict):
                continue
            st = b.get("status") or "unknown"
            pair = live_by_key.get((cd, bid))
            if st in ("merged", "rejected", "archived") and not pair:
                continue
            row = {
                "id": bid,
                "qualified_id": f"{ent['alias']}/{bid}" if show_all else bid,
                "role": b.get("role") or "",
                "reg_status": st,
                "wave": b.get("execution_wave"),
                "stale": bool(b.get("stale")),
                "title": b.get("title") or "",
                "live": bool(pair),
                "state": "offline",
                "engine": b.get("engine") or "",
                "handle": "",
                "duration": "-",
                "tool": "",
                "preview": "",
                "lingering_after_close": bool(pair and st in ("merged", "rejected", "archived")),
            }
            if pair:
                rec = pair[1]
                ag = rec["agent"]
                astate = _agent_state(ag)
                if ag.get("orphaned"):
                    astate = "orphaned"
                elif ag.get("hasLivePty") is False:
                    astate = "exited"
                ref_ts = ag.get("stateStartedAt") or ag.get("updatedAt") or ag.get("lastOutputAt") or 0
                row.update({
                    "state": astate,
                    "engine": ag.get("agentType") or row["engine"],
                    "handle": rec["handle"],
                    "duration": _fmt_duration_ms(ref_ts, now_ms),
                    "tool": ag.get("toolName") or "",
                    "preview": _agent_preview(rec),
                })
            rows.append(row)

        merge_lock = ""
        lock_file = os.path.join(cd, ".merge-lock")
        if os.path.isfile(lock_file):
            try:
                merge_lock = open(lock_file).read().strip()
            except OSError:
                pass

        report_projects.append({
            "alias": ent["alias"],
            "project": ent["project_name"],
            "conductor_dir": cd,
            "current_wave": master_info.get("current_wave"),
            "firewall_relaxed": os.path.isfile(os.path.join(cd, ".firewall-off")),
            "merge_lock": merge_lock,
            "items": rows,
        })

    if as_json:
        print(json.dumps({"generated_at": now_iso(), "projects": report_projects}, ensure_ascii=False, indent=2))
        return 0

    for proj in report_projects:
        hdr = f"=== {proj['alias']} ({proj['project']})  wave={proj['current_wave']}"
        if proj["merge_lock"]:
            hdr += f"  merge_lock={proj['merge_lock']}"
        if proj["firewall_relaxed"]:
            hdr += "  firewall=RELAXED"
        hdr += " ==="
        print(hdr)
        if not proj["items"]:
            print("  (no active/open branches)")
            continue
        for r in proj["items"]:
            wave_s = f"W{r['wave']}" if r["wave"] is not None else "-"
            stale_s = " [STALE]" if r["stale"] else ""
            linger_s = " [LINGERING-TAB]" if r.get("lingering_after_close") else ""
            eng_s = f"<{r['engine']}>" if r["engine"] else ""
            tool_s = f" tool={r['tool']}" if r["tool"] else ""
            h_s = f" {r['handle']}" if r["handle"] else ""
            line = (
                f"  {r['qualified_id']:<20} [{r['reg_status']:<12}] "
                f"orca={r['state']:<8} ({r['duration']:<5}) {wave_s:<3} {eng_s:<13}"
                f"{tool_s}{stale_s}{linger_s}  {r['title']}{h_s}"
            )
            print(line)
            if r["preview"]:
                print(f"      preview: {r['preview']}")
    return 0


def cmd_federation(args):
    as_json = "--json" in args
    mine = find_conductor_dir()
    fed_file = find_federation_file(os.path.dirname(mine) if mine else os.getcwd())
    entries = load_federation(mine)
    if as_json:
        print(json.dumps({"federation_file": fed_file, "projects": entries}, ensure_ascii=False, indent=2))
        return 0
    print(f"federation_file: {fed_file or '(none — single project mode)'}")
    for e in entries:
        print(f"  {e['alias']:<16} -> {e['project_root']}  (aliases: {', '.join(e['aliases'])})")
    return 0


# ---------------------------------------------------------------------------
# Item 1: `spawn-branch` (default = --here, supports agy / codex / claude)
# ---------------------------------------------------------------------------

def _tokenize_spawn_args(args):
    """Split a single '$ARGUMENTS' string safely while preserving multi-arg argv tokens."""
    if len(args) == 1:
        s = str(args[0])
        if (s.startswith("--workspace=") or s.startswith("--ws=")) and not any(q in s for q in ('"', "'")):
            val = s.split("=", 1)[1]
            if " --" not in val and val.rsplit(" ", 1)[-1] not in ("agy", "antigravity", "codex", "claude"):
                return [s]
        try:
            return shlex.split(s)
        except ValueError:
            return s.split()
    return [str(a) for a in args if str(a) != ""]


def parse_spawn_args(args, cd_tmux_script):
    """Extract Orca workspace flags (--here default, --workspace/--ws, --worktree/--new-workspace)."""
    tokens = _tokenize_spawn_args(args)
    ws_mode = "here"
    ws_name = ""
    clean_args = []
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        if tok in ("--here", "--same-workspace"):
            ws_mode = "here"
            ws_name = ""
        elif tok in ("--worktree", "--new-workspace"):
            ws_mode = "new"
            ws_name = ""
        elif tok in ("--workspace", "--ws"):
            if i + 1 >= len(tokens) or not tokens[i + 1].strip() or tokens[i + 1].startswith("--"):
                raise ValueError(f"{tok} requires a workspace name")
            ws_mode = "named"
            ws_name = tokens[i + 1].strip()
            i += 1
        elif tok.startswith("--workspace="):
            ws_name = tok.split("=", 1)[1].strip()
            if not ws_name:
                raise ValueError("--workspace= requires a non-empty name")
            ws_mode = "named"
        elif tok.startswith("--ws="):
            ws_name = tok.split("=", 1)[1].strip()
            if not ws_name:
                raise ValueError("--ws= requires a non-empty name")
            ws_mode = "named"
        else:
            clean_args.append(tok)
        i += 1
    try:
        out = subprocess.check_output(
            ["bash", cd_tmux_script, "resolve-spawn"] + clean_args,
            text=True,
        ).strip()
    except (OSError, subprocess.CalledProcessError) as e:
        raise RuntimeError(f"resolve-spawn failed: {e}") from e
    parts = out.split("|")
    while len(parts) < 4:
        parts.append("")
    return parts[0], parts[1], parts[2], parts[3], ws_mode, ws_name


def extract_terminal_from_create(data):
    if not isinstance(data, dict):
        return {}
    res = data.get("result") or data
    if isinstance(res, dict) and isinstance(res.get("terminal"), dict):
        return res["terminal"]
    return res if isinstance(res, dict) else {}


def branch_workspace_display_name(conductor_dir, branch_id, max_len=32):
    reg = load_registry(conductor_dir)
    entry = (reg.get("branches") or {}).get(branch_id) or {}
    raw = entry.get("stable_title") or entry.get("title") or ""
    short = re.sub(r"^(?:\[[^\]]+\]\s*)+", "", raw).strip()
    short = re.sub(r"\s+", " ", short)
    if not short:
        return branch_id
    label = f"{branch_id} {short}"
    if len(label) > max_len:
        label = label[: max_len - 1].rstrip() + "…"
    return label


def _safe_worktree_slug(label, fallback):
    ascii_part = re.sub(r"[^a-z0-9]+", "-", (label or "").lower()).strip("-")
    if ascii_part:
        return ascii_part[:40]
    digest = hashlib.sha1((label or fallback).encode("utf-8")).hexdigest()[:8]
    return f"ws-{digest}"


def _find_matching_workspace(proj_root, cd_dir, target_name, slug=""):
    if not target_name and not slug:
        return None
    real_proj = os.path.realpath(proj_root)
    real_cd = os.path.realpath(cd_dir) if cd_dir and os.path.isdir(cd_dir) else ""
    candidates = []
    for w in orca_worktrees():
        if not isinstance(w, dict) or w.get("isArchived"):
            continue
        w_path = w.get("path") or ""
        if not w_path:
            continue
        same_proj = os.path.realpath(w_path) == real_proj
        if not same_proj and real_cd:
            same_proj = find_conductor_dir(w_path) == real_cd
        if same_proj:
            candidates.append(w)

    if target_name:
        for exact in (True, False):
            for w in candidates:
                dn = (w.get("displayName") or "").strip()
                wid = (w.get("worktreeId") or "").strip()
                matched = (
                    (dn == target_name or wid == target_name)
                    if exact
                    else (dn.lower() == target_name.lower())
                )
                if matched and wid:
                    return f"id:{wid}", wid, w.get("path") or proj_root

    # Fallback recovery when a dedicated workspace was renamed in the sidebar
    if slug:
        slug_low = slug.lower()
        slug_re = re.compile(rf"^{re.escape(slug_low)}(?:-\d+)?$")
        ws_suffix_re = re.compile(rf"::workspace:{re.escape(slug_low)}(?:-\d+)?$")
        for w in candidates:
            if w.get("isMainWorktree"):
                continue
            wid = (w.get("worktreeId") or "").strip()
            w_path = w.get("path") or ""
            w_branch = (w.get("branch") or "").strip().lower()
            w_branch_tail = w_branch.rsplit("/", 1)[-1] if w_branch else ""
            w_base = os.path.basename(w_path.rstrip(os.sep)).lower() if w_path else ""
            if wid and (
                slug_re.match(w_base)
                or slug_re.match(w_branch_tail)
                or ws_suffix_re.search(wid.lower())
            ):
                return f"id:{wid}", wid, w_path or proj_root
    return None


def _create_orca_worktree(proj_root, slug, display_name=""):
    wt_arg = _select_existing_worktree(proj_root)
    repo_id = ""
    if wt_arg.startswith("path:"):
        real_proj = os.path.realpath(proj_root)
        first_match = None
        main_match = None
        for w in orca_worktrees():
            if not isinstance(w, dict) or w.get("isArchived"):
                continue
            wp = w.get("path") or ""
            wid = (w.get("worktreeId") or w.get("id") or "").strip()
            if wp and wid and os.path.realpath(wp) == real_proj:
                if first_match is None:
                    first_match = w
                if w.get("isMainWorktree"):
                    main_match = w
                    break
        chosen = main_match or first_match
        if chosen:
            chosen_id = (chosen.get("worktreeId") or chosen.get("id") or "").strip()
            wt_arg = f"id:{chosen_id}"
            repo_id = (chosen.get("repoId") or "").strip()

    def _attempt(use_slug):
        cmd = [
            "worktree", "create",
            "--name", use_slug,
            "--parent-worktree", wt_arg,
            "--setup", "inherit",
            "--activate",
            "--json",
        ]
        if repo_id:
            cmd.extend(["--repo", f"id:{repo_id}"])
        elif wt_arg.startswith("path:"):
            cmd.extend(["--repo", wt_arg])
        return run_orca(cmd)

    rc, data, _, err = _attempt(slug)
    if rc != 0 or not isinstance(data, dict) or data.get("ok") is False:
        # Retry once with a suffixed slug in case an archived workspace/branch still holds `slug`
        fallback_slug = f"{slug[:34]}-{int(time.time()) % 10000}"
        rc2, data2, _, err2 = _attempt(fallback_slug)
        if rc2 == 0 and isinstance(data2, dict) and data2.get("ok") is not False:
            rc, data, err = rc2, data2, err2
        else:
            raise RuntimeError(f"orca worktree create failed: {err or data}")
    res = data.get("result")
    if not isinstance(res, dict):
        res = data
    wt = res.get("worktree") if isinstance(res.get("worktree"), dict) else res
    new_id = wt.get("id") or wt.get("worktreeId") or ""
    new_path = wt.get("path") or ""
    if not new_path:
        raise RuntimeError(f"orca worktree create did not return a worktree path: {data}")
    phys_cd = os.path.realpath(os.path.join(proj_root, ".conductor"))
    dst_cd = os.path.join(new_path, ".conductor")
    if os.path.isdir(phys_cd) and not os.path.exists(dst_cd) and not os.path.islink(dst_cd):
        os.symlink(phys_cd, dst_cd)
    selector = f"id:{new_id}" if new_id else f"path:{new_path}"
    if display_name:
        run_orca([
            "worktree", "set",
            "--worktree", selector,
            "--display-name", display_name,
            "--json",
        ])
    return selector, new_id, new_path


def _select_existing_worktree(proj_root):
    env_wt = (os.environ.get("ORCA_WORKTREE_ID") or "").strip()
    wt_path = _worktree_path_from_id(env_wt)
    if wt_path and os.path.realpath(wt_path) == os.path.realpath(proj_root):
        return f"id:{env_wt}"
    if os.path.isdir(proj_root):
        return f"path:{proj_root}"
    return "active"


def _build_launch_cmd(eng, env_prefix, title, prompt, acct="", profile="chatgpt"):
    """Build engine-accurate CLI launch command across agy, codex, and claude (fixes B5)."""
    if eng == "codex":
        ch = acct or os.environ.get("CODEX_HOME", "")
        return (
            f"{env_prefix}"
            + (f" CODEX_HOME={shlex.quote(ch)}" if ch else "")
            + f" codex --profile {shlex.quote(profile or 'chatgpt')} --dangerously-bypass-hook-trust {shlex.quote(prompt)}"
        )
    if eng == "claude":
        return (
            f"{env_prefix}"
            + (f" CLAUDE_CONFIG_DIR={shlex.quote(acct)}" if acct else "")
            + f" claude -n {shlex.quote(title)} {shlex.quote(prompt)}"
        )
    return (
        f"{env_prefix}"
        + (f" AGY_CONFIG_DIR={shlex.quote(acct)}" if acct else "")
        + f" agy --dangerously-skip-permissions -i {shlex.quote(prompt)}"
    )


def cmd_spawn_branch(args):
    script_dir = os.path.dirname(os.path.abspath(__file__))
    cd_tmux = os.path.join(script_dir, "cd-tmux.sh")
    try:
        branch_id, eng, acct, profile, ws_mode, ws_name = parse_spawn_args(args, cd_tmux)
    except (ValueError, RuntimeError) as e:
        print(f"spawn-branch: {e}", file=sys.stderr)
        return 2

    branch_id = normalize_branch_id(branch_id)
    if not branch_id:
        print(f"spawn-branch: could not resolve a branch id from {' '.join(args)!r}", file=sys.stderr)
        return 2
    if branch_id == "CD-S01":
        return cmd_spawn_secretary(args)
    if branch_id == "CD-E01":
        return cmd_spawn_explainer(args)

    proj_root = find_project_root()
    cd_dir = find_conductor_dir(proj_root) or os.path.join(proj_root, ".conductor")
    title = stable_title_for(cd_dir, branch_id)

    wt_selector = _select_existing_worktree(proj_root)
    wt_id = (os.environ.get("ORCA_WORKTREE_ID") or "").strip() if wt_selector.startswith("id:") else ""
    wt_path = proj_root
    if ws_mode == "named" and ws_name:
        found = _find_matching_workspace(proj_root, cd_dir, ws_name)
        if found:
            wt_selector, wt_id, wt_path = found
            run_orca(["worktree", "activate", "--worktree", wt_selector, "--json"])
        else:
            try:
                wt_selector, wt_id, wt_path = _create_orca_worktree(
                    proj_root,
                    _safe_worktree_slug(ws_name, branch_id.lower()),
                    display_name=ws_name,
                )
            except RuntimeError as e:
                print(f"spawn-branch: {e}", file=sys.stderr)
                return 1
    elif ws_mode == "new":
        display_name = branch_workspace_display_name(cd_dir, branch_id)
        found = _find_matching_workspace(proj_root, cd_dir, display_name)
        if found:
            wt_selector, wt_id, wt_path = found
            run_orca(["worktree", "activate", "--worktree", wt_selector, "--json"])
        else:
            try:
                wt_selector, wt_id, wt_path = _create_orca_worktree(
                    proj_root,
                    branch_id.lower(),
                    display_name=display_name,
                )
            except RuntimeError as e:
                print(f"spawn-branch: {e}", file=sys.stderr)
                return 1

    prompt = (
        "Greet in the working language of the user: state which branch you are, "
        "summarize your brief in 2-3 sentences, then wait."
    )
    eng = eng if eng in ("agy", "codex", "claude") else "agy"
    launch = _build_launch_cmd(
        eng, f"CD_BRANCH={shlex.quote(branch_id)}", title, prompt, acct=acct, profile=profile or "chatgpt"
    )

    rc, data, _, err = run_orca([
        "terminal", "create",
        "--worktree", wt_selector,
        "--title", title,
        "--focus",
        "--command", launch,
        "--json",
    ])
    if rc != 0 or not isinstance(data, dict) or data.get("ok") is False:
        print(f"spawn-branch: orca terminal create failed: {err or data}", file=sys.stderr)
        return 1

    term = extract_terminal_from_create(data)
    handle = term.get("handle") or ""
    pk = terminal_pane_key(term)
    if handle and not pk:
        for t in orca_terminals():
            if t.get("handle") == handle:
                term = t
                pk = terminal_pane_key(t)
                break
    if os.path.isdir(cd_dir) and (handle or pk):
        real_cd = os.path.realpath(cd_dir)
        store_key = pk or handle
        with locked_pane_store(real_cd) as store:
            panes = store.setdefault("panes", {})
            panes[store_key] = {
                "terminal_handle": handle,
                "pane_key": pk,
                "tab_id": term.get("tabId", ""),
                "worktree_id": term.get("worktreeId", wt_id),
                "worktree_path": term.get("worktreePath", wt_path),
                "branch_id": branch_id,
                "conductor_dir": real_cd,
                "session_id": "",
                "engine": eng,
                "title": title,
                "updated_at": now_iso(),
            }
    print(handle or pk)
    return 0


def _parse_fixed_role_args(args, default_ws_mode="here"):
    """Parse engine and Orca workspace flags for fixed roles (CD-S01, CD-E01)."""
    tokens = _tokenize_spawn_args(args)
    eng = "agy"
    ws_mode = default_ws_mode
    ws_name = ""
    explicit_ws_flag = False
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        if tok in ("--here", "--same-workspace"):
            ws_mode = "here"
            ws_name = ""
            explicit_ws_flag = True
        elif tok in ("--worktree", "--new-workspace"):
            ws_mode = "dedicated"
            ws_name = ""
            explicit_ws_flag = True
        elif tok in ("--workspace", "--ws"):
            if i + 1 >= len(tokens) or not tokens[i + 1].strip() or tokens[i + 1].startswith("--"):
                raise ValueError(f"{tok} requires a workspace name")
            ws_mode = "named"
            ws_name = tokens[i + 1].strip()
            explicit_ws_flag = True
            i += 1
        elif tok.startswith("--workspace="):
            ws_name = tok.split("=", 1)[1].strip()
            if not ws_name:
                raise ValueError("--workspace= requires a non-empty name")
            ws_mode = "named"
            explicit_ws_flag = True
        elif tok.startswith("--ws="):
            ws_name = tok.split("=", 1)[1].strip()
            if not ws_name:
                raise ValueError("--ws= requires a non-empty name")
            ws_mode = "named"
            explicit_ws_flag = True
        elif tok.startswith("--"):
            raise ValueError(f"unrecognized option: {tok}")
        elif tok == "codex":
            eng = "codex"
        elif tok == "claude":
            eng = "claude"
        elif tok in ("agy", "antigravity"):
            eng = "agy"
        i += 1
    return eng, ws_mode, ws_name, explicit_ws_flag


def _fixed_role_workspace_spec(branch_id, cd_dir, proj_root):
    reg = load_registry(cd_dir)
    proj = (reg.get("project") or os.path.basename(proj_root) or "").strip()
    if branch_id == "CD-S01":
        display_name = f"CD-S01 秘书 · {proj}" if proj else "CD-S01 Secretary"
        slug = _safe_worktree_slug(f"cd-s01-{proj}" if proj else "cd-s01", "cd-s01")
        return display_name, slug
    display_name = f"{branch_id} · {proj}" if proj else branch_id
    slug = _safe_worktree_slug(f"{branch_id.lower()}-{proj}" if proj else branch_id.lower(), branch_id.lower())
    return display_name, slug


def _spawn_fixed_role(branch_id, role_env, prompt, args, cmd_label, default_ws_mode="here"):
    try:
        eng, ws_mode, ws_name, explicit_ws_flag = _parse_fixed_role_args(args, default_ws_mode=default_ws_mode)
    except ValueError as e:
        print(f"{cmd_label}: {e}", file=sys.stderr)
        return 2

    term, cmd, _ = find_pane(branch_id)
    allowed = set((os.environ.get("CD_TMUX_AGENT_COMMANDS") or "").split()) or DEFAULT_AGENT_CMDS
    if term and cmd in allowed:
        run_orca(["terminal", "switch", "--terminal", term["handle"], "--json"])
        if explicit_ws_flag:
            print(
                f"{cmd_label}: {branch_id} is already live ({term['handle']}); "
                f"close it first to relocate workspace",
                file=sys.stderr,
            )
        print(f"ALREADY_LIVE|{term['handle']}|{cmd}")
        return 0

    proj_root = find_project_root()
    cd_dir = find_conductor_dir(proj_root)
    wt_selector = _select_existing_worktree(proj_root)
    wt_id = (os.environ.get("ORCA_WORKTREE_ID") or "").strip() if wt_selector.startswith("id:") else ""
    wt_path = proj_root

    if ws_mode in ("dedicated", "named"):
        if ws_mode == "named":
            display_name = ws_name
            slug = _safe_worktree_slug(ws_name, branch_id.lower())
        else:
            display_name, slug = _fixed_role_workspace_spec(branch_id, cd_dir, proj_root)
        found = _find_matching_workspace(proj_root, cd_dir, display_name, slug=slug)
        if found:
            wt_selector, wt_id, wt_path = found
            run_orca(["worktree", "activate", "--worktree", wt_selector, "--json"])
        else:
            try:
                wt_selector, wt_id, wt_path = _create_orca_worktree(
                    proj_root,
                    slug,
                    display_name=display_name,
                )
            except RuntimeError as e:
                print(f"{cmd_label}: {e}", file=sys.stderr)
                return 1

    title = stable_title_for(cd_dir, branch_id)
    launch = _build_launch_cmd(eng, f"CD_ROLE={role_env}", title, prompt)

    rc, data, _, err = run_orca([
        "terminal", "create",
        "--worktree", wt_selector,
        "--title", title,
        "--focus",
        "--command", launch,
        "--json",
    ])
    if rc != 0 or not isinstance(data, dict) or data.get("ok") is False:
        print(f"{cmd_label}: orca terminal create failed: {err or data}", file=sys.stderr)
        return 1

    term = extract_terminal_from_create(data)
    handle = term.get("handle") or ""
    pk = terminal_pane_key(term)
    if handle and not pk:
        for t in orca_terminals():
            if t.get("handle") == handle:
                term = t
                pk = terminal_pane_key(t)
                break
    if cd_dir and (handle or pk):
        with locked_pane_store(cd_dir) as store:
            panes = store.setdefault("panes", {})
            panes[pk or handle] = {
                "terminal_handle": handle,
                "pane_key": pk,
                "tab_id": term.get("tabId", ""),
                "worktree_id": term.get("worktreeId") or wt_id,
                "worktree_path": term.get("worktreePath") or wt_path,
                "branch_id": branch_id,
                "conductor_dir": cd_dir,
                "session_id": "",
                "engine": eng,
                "title": title,
                "updated_at": now_iso(),
            }
    print(f"SPAWNED|{handle or pk}|{eng}")
    return 0


def cmd_spawn_explainer(args):
    return _spawn_fixed_role(
        "CD-E01",
        "explainer",
        "Greet in the working language of the user: state your role and its boundaries, then wait for questions.",
        args,
        "spawn-explainer",
        default_ws_mode="here",
    )


def cmd_spawn_secretary(args):
    return _spawn_fixed_role(
        "CD-S01",
        "secretary",
        "Greet in the working language of the user: introduce yourself as Conductor Secretary (CD-S01), run a quick status check, and stand by for multi-branch coordination.",
        args,
        "spawn-secretary",
        default_ws_mode="dedicated",
    )


# ---------------------------------------------------------------------------
# Item 2 & 6: Orca-native Mailbox Delivery (`deliver`, `notify`, `escalate`)
# ---------------------------------------------------------------------------

def _default_subject(text, fallback="Conductor notify"):
    for line in (text or "").splitlines():
        s = line.strip()
        if s:
            return s[:80]
    return fallback


def _deliver_one(target_spec, body_text=None, body_file=None, msg_type="status", subject="", from_handle="",
                 worktrees=None, terminals=None):
    """Send one message via `orca orchestration send --type <type> --body-file <file> --json`."""
    term, cmd, _ = find_pane(target_spec, worktrees=worktrees, terminals=terminals)
    if not term:
        return 3, "", f"NOT-DELIVERED {target_spec} (rc=3): no live Orca agent/terminal found —— 目标无 live session，消息未送达"

    handle = term["handle"]
    allowed = set((os.environ.get("CD_TMUX_AGENT_COMMANDS") or "").split()) or DEFAULT_AGENT_CMDS
    if cmd not in allowed:
        return 4, handle, (
            f"NOT-DELIVERED {target_spec} (rc=4): terminal {handle} is running {cmd}, "
            f"not a live agent ({', '.join(sorted(allowed))}) —— 分支的 agent 已退出、只剩 shell，消息未送达"
        )

    tmp_path = ""
    try:
        if body_file:
            use_file = body_file
            if not subject:
                try:
                    preview_txt = open(body_file, "r", encoding="utf-8", errors="replace").read(512)
                except OSError:
                    preview_txt = ""
                subject = _default_subject(preview_txt, f"Conductor message -> {target_spec}")
        else:
            fd, tmp_path = tempfile.mkstemp(prefix="cd-orca-msg-", suffix=".txt")
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(body_text or "")
            use_file = tmp_path
            if not subject:
                subject = _default_subject(body_text or "", f"Conductor message -> {target_spec}")

        orca_args = [
            "orchestration", "send",
            "--to", handle,
            "--type", msg_type or "status",
            "--subject", subject,
            "--body-file", use_file,
            "--json",
        ]
        caller = from_handle or (os.environ.get("ORCA_TERMINAL_HANDLE") or "").strip()
        if caller and caller != handle:
            orca_args.extend(["--from", caller])

        rc, data, out, err = run_orca(orca_args)
        if rc != 0 or (isinstance(data, dict) and data.get("ok") is False):
            return 5, handle, f"NOT-DELIVERED {target_spec} (rc=5): orca orchestration send failed for {handle} (cli_rc={rc}): {err or out}"

        msg_id = ""
        if isinstance(data, dict):
            res = data.get("result") or {}
            if isinstance(res, dict):
                msg_id = str(res.get("id") or res.get("messageId") or (res.get("message") or {}).get("id") or "")
        verdict = f"DELIVERED {target_spec} {handle}" + (f" {msg_id}" if msg_id else "")
        return 0, handle, verdict
    finally:
        if tmp_path:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass


def cmd_deliver(args):
    msg_type = "status"
    subject = ""
    from_handle = ""
    body_file = ""
    rest = []
    i = 0
    while i < len(args):
        tok = args[i]
        if tok == "--type" and i + 1 < len(args):
            msg_type = args[i + 1]; i += 2
        elif tok == "--subject" and i + 1 < len(args):
            subject = args[i + 1]; i += 2
        elif tok == "--from" and i + 1 < len(args):
            from_handle = args[i + 1]; i += 2
        elif tok == "--body-file" and i + 1 < len(args):
            body_file = args[i + 1]; i += 2
        else:
            rest.append(tok); i += 1

    if not rest:
        print("deliver: target required (usage: deliver [--type status] [--subject <s>] [--body-file <f>] <CD-NNN|proj/CD-NNN|master|secretary> [text…])", file=sys.stderr)
        return 2
    target_spec = rest[0]
    msg = " ".join(rest[1:])
    if not body_file and not msg:
        print("deliver: message or --body-file required", file=sys.stderr)
        return 2

    rc, _, line = _deliver_one(
        target_spec,
        body_text=None if body_file else msg,
        body_file=body_file or None,
        msg_type=msg_type,
        subject=subject,
        from_handle=from_handle,
    )
    if rc == 0:
        print(line)
    else:
        print(line, file=sys.stderr)
    return rc


def _resolve_self_id(conductor_dir=None):
    """Engine-neutral fail-closed sender identity: returns `(token, wire_label)`."""
    env_b = (os.environ.get("CD_BRANCH") or "").strip()
    if env_b:
        b = normalize_branch_id(env_b)
        return b, b
    if (os.environ.get("CD_ROLE") or "").strip() == "secretary":
        return "CD-S01", "CD-S01 (secretary)"
    if (os.environ.get("CD_ROLE") or "").strip() == "explainer":
        return "CD-E01", "CD-E01 (explainer)"
    cd = conductor_dir or find_conductor_dir()
    sid = resolve_session_id()
    if sid and cd:
        reg = load_registry(cd)
        ms = ((reg.get("master") or {}).get("session_id") or "").strip()
        if ms and sid == ms:
            return "master", "master"
        bnd_path = os.path.join(cd, "bindings", f"{sid}.json")
        if os.path.isfile(bnd_path):
            try:
                bnd = json.load(open(bnd_path, "r", encoding="utf-8"))
                role = bnd.get("role") or ""
                bid = (bnd.get("branch_id") or "").strip()
                if role == "secretary":
                    return "CD-S01", "CD-S01 (secretary)"
                if role in ("branch", "explainer") and bid:
                    return bid, bid
            except (OSError, ValueError):
                pass
    return "unbound", "unbound（未登记会话 —— 非 master 口径，勿当决策依据）"


def _is_under_any_root(path_abs, roots):
    rp = os.path.realpath(path_abs)
    for r in roots:
        rr = os.path.realpath(r)
        if rp == rr or rp.startswith(rr + os.sep):
            return True
    return False


def _resolve_notify_pointers(text, refs=None, paths=None, conductor_dir=None):
    """Tightened size + pointer gate (fixes I2 & I3).

    Returns `(ok, list_of_resolved_pointers)`.
    - Explicit `--ref` / `--path` are validated first and ALL valid ones are returned.
    - Inline path tokens must resolve to existing regular FILES inside a project root
      (never bare directories like `/tmp` or `.conductor`, and never `/usr/...`).
    - Inline commit hashes require word boundaries and a real git commit object.
    - Pointer-less text passes only if `len(text) <= NOTIFY_PLAINTEXT_MAX` (default 800).
    """
    cd = conductor_dir or find_conductor_dir()
    roots = []
    if cd:
        roots.append(os.path.dirname(cd))
        for ent in load_federation(cd):
            if ent["project_root"] not in roots:
                roots.append(ent["project_root"])
    else:
        roots.append(find_project_root())

    found = []

    def add_ptr(p):
        if p and p not in found:
            found.append(p)

    def check_commit(h):
        for r in roots:
            try:
                proc = subprocess.run(
                    ["git", "-C", r, "rev-parse", "--verify", "--quiet", f"{h}^{{commit}}"],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
                )
                if proc.returncode == 0:
                    return True
            except OSError:
                pass
        return False

    def check_file_in_roots(p, allow_external_file=False):
        if os.path.isabs(p):
            if os.path.isfile(p) and (allow_external_file or _is_under_any_root(p, roots)):
                return True
            return False
        for r in roots:
            cand = os.path.join(r, p)
            if os.path.isfile(cand) and _is_under_any_root(cand, roots):
                return True
        return False

    # 1. Explicit --ref and --path flags (carry ALL valid pointers, fixes I3)
    for h in (refs or []):
        h = h.strip()
        if h and check_commit(h):
            add_ptr(f"commit:{h}")
    for p in (paths or []):
        p = p.strip()
        if p and check_file_in_roots(p, allow_external_file=False):
            add_ptr(f"path:{p}")

    # 2. Inline commit pointers (word-bounded hex, real git commit)
    for h in re.findall(r"(?<![0-9a-fA-F])[0-9a-fA-F]{7,40}(?![0-9a-fA-F])", text):
        if check_commit(h):
            add_ptr(f"commit:{h}")
            break

    # 3. Inline file pointers (must be a regular file inside project roots — blocks `/tmp` / `.conductor` bypass)
    if not found:
        for p in re.findall(r"[A-Za-z0-9_./~-]+", text):
            if not re.search(r"[A-Za-z0-9_-]", p):
                continue
            if "/" not in p and "." not in p:
                continue
            if check_file_in_roots(p, allow_external_file=False):
                add_ptr(f"path:{p}")
                break

    if found:
        return True, found

    limit = int(os.environ.get("NOTIFY_PLAINTEXT_MAX", "800"))
    if len(text) <= limit:
        return True, []
    return False, []


def _append_notify_log(conductor_dir, sender, target, pointer, msg):
    cd = conductor_dir or find_conductor_dir()
    if not cd:
        return
    log_path = os.path.join(cd, "notify-log.jsonl")
    entry = {"ts": now_iso(), "from": sender, "to": target, "pointer": pointer, "msg": msg}
    try:
        with open(log_path, "a", encoding="utf-8") as f:
            f.write(json.dumps(entry, ensure_ascii=False) + "\n")
    except OSError:
        pass


def cmd_notify(args):
    """Unified notify + broadcast with pointer/size gate, Orca mailbox delivery, and notify-log."""
    targets = []
    all_active = False
    refs = []
    paths = []
    msg_type = "status"
    subject = ""
    body_file = ""
    is_decision = False
    positional = []

    i = 0
    while i < len(args):
        tok = args[i]
        if tok == "--to" and i + 1 < len(args):
            targets.extend([t.strip() for t in args[i + 1].split(",") if t.strip()]); i += 2
        elif tok == "--all-active":
            all_active = True; i += 1
        elif tok == "--ref" and i + 1 < len(args):
            refs.append(args[i + 1]); i += 2
        elif tok == "--path" and i + 1 < len(args):
            paths.append(args[i + 1]); i += 2
        elif tok == "--type" and i + 1 < len(args):
            msg_type = args[i + 1]; i += 2
        elif tok == "--subject" and i + 1 < len(args):
            subject = args[i + 1]; i += 2
        elif tok == "--body-file" and i + 1 < len(args):
            body_file = args[i + 1]; i += 2
        elif tok == "--decision":
            is_decision = True; i += 1
        else:
            positional.append(tok); i += 1

    if not targets and not all_active and positional:
        first = positional.pop(0)
        targets.extend([t.strip() for t in first.split(",") if t.strip()])

    if body_file:
        try:
            body_raw = open(body_file, "r", encoding="utf-8").read().strip()
        except OSError as e:
            print(f"notify: cannot read --body-file {body_file}: {e}", file=sys.stderr)
            return 2
    else:
        body_raw = " ".join(positional).strip()

    if not body_raw:
        print("notify: message body required", file=sys.stderr)
        return 2

    cd = find_conductor_dir()
    self_tok, self_label = _resolve_self_id(cd)

    if all_active:
        reg = load_registry(cd)
        for bid, b in (reg.get("branches") or {}).items():
            if isinstance(b, dict) and b.get("status") == "active":
                # I12: skip self on --all-active broadcast to prevent self-delivery loop
                if bid == self_tok:
                    continue
                if bid not in targets:
                    targets.append(bid)

    if not targets:
        print("notify: no targets resolved (pass target IDs or --all-active)", file=sys.stderr)
        return 2

    ok_gate, ptrs = _resolve_notify_pointers(body_raw, refs=refs, paths=paths, conductor_dir=cd)
    if not ok_gate:
        print(
            "notify 拒发：消息过长且无指针。把内容落盘 / commit 后指 commit 或 path，别把大段结果粘进对方会话。",
            file=sys.stderr,
        )
        return 2

    ptr_str = ", ".join(ptrs)
    prefix = "[DECISION_NEEDED] " if (is_decision and not body_raw.startswith("[DECISION_NEEDED]")) else ""
    ptr_seg = f" ｜ pointer: {ptr_str}" if ptr_str else ""
    wire_body = f"📣 跨分支知会 from {self_label}：{prefix}{body_raw}{ptr_seg} ｜（通知非指令，自行决定是否/何时读取并行动）"
    use_subj = subject or _default_subject(f"{prefix}{body_raw}", f"Conductor notify from {self_tok}")

    wts = orca_worktrees()
    terms = orca_terminals()

    any_failed = False
    for tgt in targets:
        rc, _, line = _deliver_one(
            tgt, body_text=wire_body, msg_type=msg_type, subject=use_subj,
            worktrees=wts, terminals=terms,
        )
        if rc == 0:
            print(line)
            _append_notify_log(cd, self_tok, tgt, ptr_str, f"{prefix}{body_raw}")
        else:
            print(line, file=sys.stderr)
            any_failed = True
    return 1 if any_failed else 0


def cmd_escalate(args):
    """Item 6: Proactively send `[DECISION_NEEDED]` with live fallback chain (fixes B4 & I13)."""
    explicit_to = ""
    options = ""
    impact = ""
    rest = []
    i = 0
    while i < len(args):
        tok = args[i]
        if tok == "--to" and i + 1 < len(args):
            explicit_to = args[i + 1]; i += 2
        elif tok == "--options" and i + 1 < len(args):
            options = args[i + 1]; i += 2
        elif tok == "--impact" and i + 1 < len(args):
            impact = args[i + 1]; i += 2
        else:
            rest.append(tok); i += 1

    question = " ".join(rest).strip()
    if not question:
        print("escalate: question required (usage: escalate [--to <target>] [--options '<rec>'] [--impact '<scope>'] <question>)", file=sys.stderr)
        return 2

    cd = find_conductor_dir()
    self_tok, self_label = _resolve_self_id(cd)
    fed = load_federation(cd)
    proj_alias = alias_for_conductor(cd, fed)
    origin = f"{proj_alias}/{self_tok}" if (proj_alias and self_tok != "unbound") else self_tok

    lines = [f"[DECISION_NEEDED] from {origin} ({self_label})", f"- 问题: {question}"]
    if options:
        lines.append(f"- 推荐选项: {options}")
    if impact:
        lines.append(f"- 影响面: {impact}")
    body = "\n".join(lines)
    subj = _default_subject(f"[DECISION_NEEDED] {origin}: {question}")

    wts = orca_worktrees()
    terms = orca_terminals()

    if explicit_to:
        candidates = [explicit_to]
    else:
        candidates = []
        if cd:
            candidates.append("CD-S01")
        for ent in fed:
            if ent["conductor_dir"] != cd:
                candidates.append(f"{ent['alias']}/CD-S01")
        if cd:
            candidates.append("CD-MAIN")

    if not candidates:
        print("NOT-DELIVERED escalate (rc=3): not inside a Conductor workspace and no --to given", file=sys.stderr)
        return 3

    last_rc = 3
    last_line = ""
    for cand in candidates:
        rc, _, line = _deliver_one(
            cand, body_text=body, msg_type="escalation", subject=subj,
            worktrees=wts, terminals=terms,
        )
        if rc == 0:
            print(line)
            _append_notify_log(cd, self_tok, cand, "", body)
            return 0
        last_rc, last_line = rc, line

    print(last_line, file=sys.stderr)
    return last_rc


# ---------------------------------------------------------------------------
# Item 7: Multi-branch tab retirement + `--prune-merged` cleanup (fixes B1 & I4)
# ---------------------------------------------------------------------------

def _prune_branch_runtime(cd_dir, branch_id, term=None):
    if not cd_dir:
        return
    with locked_pane_store(cd_dir) as store:
        panes = store.get("panes") or {}
        pk = terminal_pane_key(term) if term else ""
        handle = (term.get("handle") if term else "") or ""
        for k in list(panes.keys()):
            v = panes[k]
            if not isinstance(v, dict):
                continue
            if (
                v.get("branch_id") == branch_id
                or (pk and v.get("pane_key") == pk)
                or (handle and v.get("terminal_handle") == handle)
            ):
                del panes[k]

    reg = load_registry(cd_dir)
    st = ((reg.get("branches") or {}).get(branch_id) or {}).get("status") or ""
    if st in ("merged", "rejected", "archived"):
        bdir = os.path.join(cd_dir, "bindings")
        if os.path.isdir(bdir):
            for fname in os.listdir(bdir):
                if not fname.endswith(".json"):
                    continue
                fpath = os.path.join(bdir, fname)
                try:
                    data = json.load(open(fpath, "r", encoding="utf-8"))
                    if isinstance(data, dict) and data.get("branch_id") == branch_id:
                        os.unlink(fpath)
                except (OSError, ValueError):
                    pass


def _retire_one(branch_id, worktrees=None, terminals=None):
    """Close only the exact branch's Orca terminal (zero PTY `/exit` injection, pane-scoped close)."""
    term, _, cd = find_pane(branch_id, worktrees=worktrees, terminals=terminals)
    mine = cd or find_conductor_dir()
    if not term:
        _prune_branch_runtime(mine, branch_id)
        print(f"no pane for {branch_id} — nothing to retire")
        return 0

    # Extra safety guard (B1): refuse to close if title explicitly belongs to another branch
    title = term.get("title") or ""
    lead = leading_branch_id(title)
    norm_bid = normalize_branch_id(branch_id.rsplit("/", 1)[-1])
    if lead and lead != norm_bid:
        print(f"REFUSED-RETIRE {branch_id}: terminal {term['handle']} title belongs to [{lead}], not [{norm_bid}]", file=sys.stderr)
        return 1

    handle = term["handle"]
    # I4: never inject `/exit` into PTY; close only this terminal leaf (not `--tab`, preserving sibling splits)
    run_orca(["terminal", "close", "--terminal", handle, "--json"])

    _prune_branch_runtime(mine, norm_bid, term=term)
    print(f"RETIRED {branch_id} {handle}")
    return 0


def cmd_retire_branch(args):
    prune_merged = "--prune-merged" in args
    targets = [a for a in args if a != "--prune-merged"]
    if prune_merged:
        cd = find_conductor_dir()
        reg = load_registry(cd)
        for bid, b in (reg.get("branches") or {}).items():
            if isinstance(b, dict) and b.get("status") in ("merged", "rejected", "archived"):
                if bid not in targets:
                    targets.append(bid)
    if not targets:
        if prune_merged:
            print("no merged/archived branches to prune")
            return 0
        print("retire-branch: branch id or --prune-merged required", file=sys.stderr)
        return 2

    wts = orca_worktrees()
    terms = orca_terminals()
    rc = 0
    for bid in targets:
        r = _retire_one(bid, worktrees=wts, terminals=terms)
        if r != 0:
            rc = r
    return rc


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    sub = argv[1]
    rest = argv[2:]
    if sub == "session-id":
        sid = resolve_session_id()
        if sid:
            print(sid)
        return 0
    if sub == "probe-env":
        if os.environ.get("CD_ORCA_DISABLE") == "1":
            print("none")
            return 0
        if os.environ.get("CD_RUNTIME_BACKEND") == "orca":
            print("orca" if find_orca_bin() else "none")
            return 0
        in_orca = bool(
            os.environ.get("ORCA_PANE_KEY")
            or os.environ.get("ORCA_TERMINAL_HANDLE")
            or os.environ.get("TERM_PROGRAM") == "Orca"
        )
        cd = find_conductor_dir()
        owns = env_worktree_owns_conductor(cd) if cd else True
        print("orca" if (in_orca and owns and find_orca_bin()) else "none")
        return 0
    if sub == "federation":
        return cmd_federation(rest)
    if sub == "find-pane":
        return cmd_find_pane(rest)
    if sub == "brand-pane":
        return cmd_brand_pane(rest)
    if sub == "sync-session-pane":
        return cmd_sync_session_pane(rest)
    if sub == "clear-session-pane":
        return cmd_clear_session_pane(rest)
    if sub == "stamp-conductor":
        return cmd_stamp_conductor(rest)
    if sub == "recover-branch":
        return cmd_recover_branch(rest)
    if sub == "focus-branch":
        return cmd_focus_branch(rest)
    if sub == "list-panes":
        return cmd_list_panes(rest)
    if sub == "status":
        return cmd_status(rest)
    if sub == "deliver":
        return cmd_deliver(rest)
    if sub == "notify":
        return cmd_notify(rest)
    if sub == "escalate":
        return cmd_escalate(rest)
    if sub == "spawn-branch":
        return cmd_spawn_branch(rest)
    if sub == "spawn-explainer":
        return cmd_spawn_explainer(rest)
    if sub == "spawn-secretary":
        return cmd_spawn_secretary(rest)
    if sub == "retire-branch":
        return cmd_retire_branch(rest)
    print(f"cd-orca.py: unknown subcommand {sub!r}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
