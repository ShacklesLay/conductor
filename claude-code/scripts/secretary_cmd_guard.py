#!/usr/bin/env python3
"""Read-only command allowlist guard for Conductor SECRETARY (CD-S01) across all engines.

Exits 0 if the shell command is safe (read-only inspection or Conductor status/notify/escalate).
Exits 1 with a short denial reason on stdout if the command may mutate files, git state,
or bypass the secretary hard write-lock.
"""

import hashlib
import os
import re
import shlex
import shutil
import sys


OWN_SCRIPTS_DIR = os.path.realpath(os.path.dirname(os.path.abspath(__file__)))

SAFE_PATH_ENV_VARS = {
    "AGY_CONFIG_DIR",
    "AGY_PERSIST_ROOT",
    "HOME",
    "CLAUDE_CONFIG_DIR",
    "CLAUDE_PLUGIN_ROOT",
    "CODEX_HOME",
}

# Strict allowlist for leading per-command env vars (blocks GIT_CONFIG_COUNT, GIT_EXTERNAL_DIFF,
# PYTHONHOME, PYTHONUSERBASE, LESSOPEN, RIPGREP_CONFIG_PATH, PATH, BASH_ENV, HOME, AGY_CONFIG_DIR, etc.)
SAFE_LEADING_ENV_VARS = {
    "LANG",
    "TZ",
    "NO_COLOR",
    "CLICOLOR",
    "FORCE_COLOR",
    "LC_ALL",
    "LC_CTYPE",
    "LC_COLLATE",
    "LC_MESSAGES",
    "LC_TIME",
    "CD_ORCA_NO_RENAME",
    "CD_RUNTIME_BACKEND",
}

TRUSTED_SKILL_NAME_RE = re.compile(r"^(?:conductor|cd-[a-z0-9-]+)$")
BRACE_VAR_RE = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)(?:(:-|-)([^{}]*))?\}")
SIMPLE_VAR_RE = re.compile(r"\$([A-Za-z_][A-Za-z0-9_]*)")
SHELL_VAR_EXPANSION_RE = re.compile(r"\$(?:[A-Za-z_0-9@*#?!$-]|\{|\()")
UNSAFE_CTRL_RE = re.compile(r"[\x00-\x08\x0b-\x1f\x7f\x85\u2028\u2029]")
TRUSTED_BIN_PREFIXES = ("/usr/bin/", "/bin/", "/usr/local/bin/")

# Strict read-only utilities (never includes `command`, `env`, `xargs`, `sed`, `tee`, `less`, `more`, etc.)
READ_ONLY_CMDS = {
    "cat", "head", "tail", "wc", "ls", "stat", "file",
    "pwd", "echo", "printf", "true", "false", "test", "[",
    "grep", "egrep", "fgrep", "rg", "ag", "awk", "cut", "sort", "uniq", "tr", "jq", "yq",
    "dirname", "basename", "realpath", "readlink", "date", "which",
    "sha256sum", "md5sum",
}

GIT_READ_SUBCMDS = {
    "status", "log", "diff", "show", "branch", "rev-parse", "ls-files", "describe", "tag",
}

ORCA_READ_PAIRS = {
    ("worktree", "ps"), ("worktree", "list"), ("worktree", "show"), ("worktree", "current"),
    ("terminal", "list"), ("terminal", "show"), ("terminal", "read"),
    ("orchestration", "check"), ("orchestration", "send"), ("orchestration", "status"),
    ("orchestration", "task-list"), ("orchestration", "worker-list"),
    ("status",), ("repo", "list"),
}

CD_SCRIPT_SAFE_SUBS = {
    "status", "list-panes", "find-pane", "federation", "self-id", "probe-env",
    "session-id", "notify-check", "notify", "escalate", "deliver",
}

ALLOWED_UNSET_VARS = {
    "http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY",
    "ALL_PROXY", "all_proxy", "no_proxy", "NO_PROXY",
}

LARK_READ_TOP_LEVEL = {"whoami", "doctor", "help", "schema"}

LARK_READ_MGMT_PAIRS = {
    ("skills", "list"), ("skills", "read"),
    ("auth", "status"),
    ("config", "list"),
    ("profile", "list"), ("profile", "show"), ("profile", "current"),
}

LARK_READ_DOMAINS = {
    "docs", "drive", "wiki", "whiteboard", "im", "sheets", "base",
    "task", "calendar", "vc", "minutes", "note", "contact",
    "mail", "markdown", "mindnotes", "slides", "okr", "approval", "attendance",
}

LARK_READ_SHORTCUTS = {
    "docs": {
        "+fetch", "+search", "+get-blocks", "+history-list", "+history-revert-status",
    },
    "drive": {
        "+list-comments", "+comment-list", "+list-replies", "+batch-query-comments",
        "+inspect", "+get-meta", "+list", "+search", "+member-list",
        "+permission-get-setting", "+secure-label-list", "+status", "+task_result",
        "+version-history",
    },
    "wiki": {
        "+space-list", "+node-list", "+node-get", "+get-node", "+member-list", "+search",
    },
    "whiteboard": {
        "+export", "+get-nodes",
    },
    "im": {
        "+chat-list", "+chat-members-list", "+chat-messages-list", "+messages-list",
        "+chat-search", "+messages-search", "+search", "+messages-mget",
        "+messages-read-status", "+message-read-users", "+threads-messages-list",
        "+feed-group-list", "+feed-group-list-item", "+feed-group-query-item",
        "+feed-shortcut-list", "+flag-list",
    },
    "sheets": {
        "+cells-get", "+cells-search", "+changeset-get", "+chart-list",
        "+cond-format-list", "+cond-format-result-get", "+csv-get", "+dropdown-get",
        "+filter-list", "+filter-view-list", "+float-image-list", "+formula-verify",
        "+history-list", "+history-revert-status", "+pivot-list", "+revision-get",
        "+sheet-info", "+sparkline-list", "+table-get", "+workbook-info",
    },
    "base": {
        "+app-block-get", "+app-block-get-data", "+app-block-list", "+app-get",
        "+app-page-get", "+app-page-list", "+base-block-list", "+base-get",
        "+button-rule-get", "+dashboard-block-get", "+dashboard-block-get-data",
        "+dashboard-block-list", "+dashboard-get", "+dashboard-list",
        "+dashboard-share-get", "+data-query", "+field-extension-get", "+field-get",
        "+field-list", "+field-search-options", "+form-detail", "+form-get",
        "+form-list", "+form-questions-list", "+form-share-get", "+record-get",
        "+record-history-list", "+record-list", "+record-search", "+role-get",
        "+role-list", "+table-copy-status", "+table-get", "+table-list",
        "+template-categories", "+template-list", "+template-search",
        "+title-resolve", "+url-resolve", "+view-get", "+view-get-card",
        "+view-get-filter", "+view-get-group", "+view-get-sort",
        "+view-get-timebar", "+view-get-visible-fields", "+view-list",
        "+workflow-get", "+workflow-list", "+workspace-entity-list",
    },
    "task": {
        "+get-my-tasks", "+get-related-tasks", "+search", "+tasklist-search",
    },
    "calendar": {
        "+agenda", "+freebusy", "+get", "+list-attendees", "+meeting",
        "+room-find", "+search-event", "+suggestion",
    },
    "vc": {
        "+detail", "+meeting-events", "+meeting-list-active", "+recording", "+search",
    },
    "minutes": {
        "+detail", "+search",
    },
    "note": {
        "+detail",
    },
    "contact": {
        "+get-user", "+search-bot", "+search-user",
    },
    "mail": {
        "+message", "+messages", "+rule-get", "+rule-list", "+signature", "+lint-html",
    },
    "markdown": {
        "+fetch", "+diff",
    },
    "slides": {
        "+xml-get", "+history-list", "+history-revert-status",
    },
    "okr": {
        "+comment-detail", "+comment-get", "+comment-list", "+cycle-detail",
        "+cycle-list", "+progress-get", "+progress-list",
    },
}

LARK_RAW_READ_METHODS = {
    "get", "list", "search", "query", "batch_query", "get_node", "primary",
    "instance_view", "search_event", "share_info", "read_status", "read_users",
    "profile", "accessible_mailboxes", "subscription_status", "revert_status",
}

LARK_OUTPUT_FLAGS = {
    "-o", "--output", "--output-path", "--output-file", "--output-dir",
    "--out", "--save", "--dest", "--target-file",
}

LARK_SAFE_OUTPUT_LIKE_FLAGS = {
    "--output-type", "--output-format",
}

LARK_BLOCKED_WRITE_FLAGS = {
    "--download-resources", "--download",
}

GIT_BRANCH_LIST_FLAGS_NO_VAL = {
    "-a", "--all", "-r", "--remotes", "-v", "-vv", "--verbose", "-l", "--list",
    "--show-current", "--no-color", "--column", "--no-column", "-q", "--quiet",
    "--no-abbrev", "--no-merged", "--merged", "-i", "--ignore-case",
}
GIT_BRANCH_LIST_FLAGS_WITH_VAL = {
    "--format", "--sort", "--contains", "--no-contains", "--merged", "--no-merged",
    "--points-at", "--abbrev", "--color", "--column",
}

GIT_TAG_LIST_FLAGS_NO_VAL = {
    "-l", "--list", "-n", "--no-color", "-i", "--ignore-case", "--no-merged", "--merged",
}
GIT_TAG_LIST_FLAGS_WITH_VAL = {
    "-n", "--format", "--sort", "--contains", "--no-contains", "--merged", "--no-merged",
    "--points-at", "--color", "--column",
}


def _strip_leading_env(tokens):
    i = 0
    while i < len(tokens) and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", tokens[i]):
        var_name = tokens[i].split("=", 1)[0]
        if var_name not in SAFE_LEADING_ENV_VARS:
            return None, f"leading env override `{var_name}=` is blocked for secretary"
        i += 1
    if i > 0 and i == len(tokens):
        return None, "bare shell variable assignment is blocked for secretary"
    return tokens[i:], ""


def _file_sha256(path):
    try:
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(65536), b""):
                h.update(chunk)
        return h.hexdigest()
    except OSError:
        return ""


def _expand_safe_script_path(path_arg):
    """Expand only allowlisted Conductor/config env vars and leading ~ without invoking a shell."""
    if not path_arg:
        return ""
    s = str(path_arg)
    home = os.environ.get("HOME") or os.path.expanduser("~")
    if s == "~":
        s = home
    elif s.startswith("~/"):
        s = os.path.join(home, s[2:])

    def _lookup(var):
        if var == "HOME":
            return home
        return os.environ.get(var, "")

    for _ in range(4):
        changed = False

        def _repl_brace(m):
            nonlocal changed
            var, op, default = m.group(1), m.group(2), m.group(3)
            if var not in SAFE_PATH_ENV_VARS:
                raise ValueError(var)
            changed = True
            val = _lookup(var)
            if op == ":-":
                return val if val else (default or "")
            if op == "-":
                return val if (var == "HOME" or var in os.environ) else (default or "")
            return val

        def _repl_simple(m):
            nonlocal changed
            var = m.group(1)
            if var not in SAFE_PATH_ENV_VARS:
                raise ValueError(var)
            changed = True
            return _lookup(var)

        try:
            s2 = BRACE_VAR_RE.sub(_repl_brace, s)
            s2 = SIMPLE_VAR_RE.sub(_repl_simple, s2)
        except ValueError:
            return ""
        s = s2
        if not changed:
            break

    if any(ch in s for ch in ("$", "{", "}")):
        return ""
    return s


def _trusted_installed_skill_roots():
    home = os.environ.get("HOME") or os.path.expanduser("~")
    config_roots = [
        os.environ.get("AGY_CONFIG_DIR") or "",
        os.path.join(home, ".gemini", "config"),
        os.environ.get("CODEX_HOME") or "",
        os.path.join(home, ".codex"),
        os.environ.get("CLAUDE_CONFIG_DIR") or "",
        os.path.join(home, ".claude"),
    ]
    persist = (os.environ.get("AGY_PERSIST_ROOT") or "").strip()
    if persist:
        config_roots.append(os.path.join(persist, ".gemini", "config"))

    skills_roots = set()
    for root in config_roots:
        root = (root or "").strip()
        if root:
            skills_roots.add(os.path.realpath(os.path.join(root, "skills")))

    plugin_root = (os.environ.get("CLAUDE_PLUGIN_ROOT") or "").strip()
    plugin_scripts_dir = os.path.realpath(os.path.join(plugin_root, "scripts")) if plugin_root else ""
    return skills_roots, plugin_scripts_dir


def _is_trusted_installed_scripts_dir(real_dir):
    skills_roots, plugin_scripts_dir = _trusted_installed_skill_roots()
    if plugin_scripts_dir and real_dir == plugin_scripts_dir:
        return True
    if os.path.basename(real_dir) != "scripts":
        return False
    skill_dir = os.path.dirname(real_dir)
    skill_name = os.path.basename(skill_dir)
    if not TRUSTED_SKILL_NAME_RE.match(skill_name):
        return False
    parent_skills_dir = os.path.realpath(os.path.dirname(skill_dir))
    return parent_skills_dir in skills_roots


def _is_canonical_conductor_script(path_arg, expected_name):
    expanded = _expand_safe_script_path(path_arg)
    if not expanded or os.path.basename(expanded) != expected_name:
        return False

    canonical_path = os.path.join(OWN_SCRIPTS_DIR, expected_name)
    real_path = os.path.realpath(expanded)
    real_dir = os.path.realpath(os.path.dirname(expanded))

    # 1. Canonical repo scripts dir or symlinked skill/scripts -> OWN_SCRIPTS_DIR
    if real_path == canonical_path and real_dir == OWN_SCRIPTS_DIR:
        return True

    # 2. Installed copy under a trusted skill scripts dir with exact SHA-256 parity
    if not os.path.isfile(real_path) or not _is_trusted_installed_scripts_dir(real_dir):
        return False
    expected_sha = _file_sha256(canonical_path)
    if not expected_sha or _file_sha256(real_path) != expected_sha:
        return False
    if expected_name == "cd-tmux.sh":
        # cd-tmux.sh delegates to sibling helpers via $(dirname "$0"); verify all of them
        for sibling in ("cd-orca.py", "session-pane.py"):
            expected_sib = _file_sha256(os.path.join(OWN_SCRIPTS_DIR, sibling))
            actual_sib = _file_sha256(os.path.join(real_dir, sibling))
            if expected_sib and actual_sib != expected_sib:
                return False
    return True


def _effective_cwd():
    override = (os.environ.get("CD_GUARD_CWD") or "").strip()
    if override and os.path.isdir(override):
        return os.path.abspath(override)
    return os.path.abspath(os.getcwd())


def _find_nearest_conductor_dir():
    d = _effective_cwd()
    while True:
        cand = os.path.join(d, ".conductor")
        if os.path.isdir(cand):
            return os.path.realpath(cand)
        parent = os.path.dirname(d)
        if parent == d:
            return ""
        d = parent


def _is_safe_secretary_output_path(path_arg):
    """Allow local output files ONLY inside .conductor/branches/CD-S01/ or /tmp/ (never other project files)."""
    if not path_arg or path_arg == "-" or any(ch in path_arg for ch in ("$", "{", "}")):
        return False
    base_cwd = _effective_cwd()
    abs_target = path_arg if os.path.isabs(path_arg) else os.path.join(base_cwd, path_arg)
    real_target = os.path.realpath(os.path.abspath(abs_target))
    cd_dir = _find_nearest_conductor_dir()
    if cd_dir:
        sec_root = os.path.realpath(os.path.join(cd_dir, "branches", "CD-S01"))
        if real_target != sec_root and real_target.startswith(sec_root + os.sep):
            return True
        proj_root = os.path.realpath(os.path.dirname(cd_dir))
        if real_target == proj_root or real_target.startswith(proj_root + os.sep):
            return False
    tmp_root = os.path.realpath("/tmp")
    return real_target != tmp_root and real_target.startswith(tmp_root + os.sep)


def _check_lark_output_flags(flag_args, require_output=False, require_output_flag=None, block_api_exfil=False):
    """Ensure any file-output flag targets .conductor/branches/CD-S01/ or /tmp/."""
    seen_output = False
    seen_required_flag = False
    seen_overwrite = False
    i = 0
    while i < len(flag_args):
        tok = flag_args[i]
        if SHELL_VAR_EXPANSION_RE.search(tok):
            return False, f"shell variable expansion in lark-cli arg `{tok}` is blocked for secretary"
        if tok == "--overwrite":
            seen_overwrite = True
            i += 1
            continue
        if tok in LARK_BLOCKED_WRITE_FLAGS or any(tok.startswith(f + "=") for f in LARK_BLOCKED_WRITE_FLAGS):
            return False, f"lark-cli local-download flag `{tok}` is blocked for secretary"
        if block_api_exfil:
            if tok in ("--data", "--file") or tok.startswith(("--data=", "--file=")):
                return False, f"lark-cli api flag `{tok}` is blocked for secretary"
            if tok == "--params" and i + 1 < len(flag_args) and flag_args[i + 1].startswith("@"):
                return False, "lark-cli api `--params @file` is blocked for secretary"
            if tok.startswith("--params=@"):
                return False, "lark-cli api `--params=@file` is blocked for secretary"

        out_val = None
        matched_flag = None
        if tok in LARK_OUTPUT_FLAGS:
            if i + 1 >= len(flag_args):
                return False, f"lark-cli flag `{tok}` requires a safe output path"
            matched_flag = tok
            out_val = flag_args[i + 1]
            i += 2
        else:
            for f in LARK_OUTPUT_FLAGS:
                if f.startswith("--") and tok.startswith(f + "="):
                    matched_flag = f
                    out_val = tok.split("=", 1)[1]
                    break
                if f == "-o" and tok.startswith("-o") and len(tok) > 2:
                    matched_flag = "-o"
                    out_val = tok[2:]
                    break
            if matched_flag is not None:
                i += 1
            else:
                # Defensive catch-all for any future output/download/save/export-dir flags
                flag_name = tok.split("=", 1)[0] if tok.startswith("--") else ""
                if (
                    flag_name
                    and flag_name not in LARK_SAFE_OUTPUT_LIKE_FLAGS
                    and re.search(r"(?:output|save|download|dest|export-dir)", flag_name)
                ):
                    if "=" in tok:
                        out_val = tok.split("=", 1)[1]
                        matched_flag = flag_name
                        i += 1
                    elif i + 1 < len(flag_args) and not flag_args[i + 1].startswith("-"):
                        out_val = flag_args[i + 1]
                        matched_flag = flag_name
                        i += 2
                    else:
                        return False, f"lark-cli output/download flag `{flag_name}` is blocked for secretary"
                else:
                    i += 1
                    continue

        seen_output = True
        if require_output_flag and matched_flag == require_output_flag:
            seen_required_flag = True
        if not _is_safe_secretary_output_path(out_val):
            return False, (
                f"lark-cli output path `{out_val}` is blocked for secretary "
                f"(must be inside .conductor/branches/CD-S01/ or /tmp/)"
            )
    if require_output and not seen_output:
        return False, "lark-cli command requires an explicit safe output path inside .conductor/branches/CD-S01/ or /tmp/"
    if require_output_flag and not seen_required_flag:
        return False, f"lark-cli command requires `{require_output_flag}` inside .conductor/branches/CD-S01/ or /tmp/"
    if seen_overwrite and not seen_output:
        return False, "lark-cli --overwrite without an explicit safe --output path is blocked for secretary"
    return True, ""


def _check_lark_cli(args):
    # Skip safe global flags before the command (e.g. --profile <name>)
    i = 0
    while i < len(args) and args[i].startswith("-"):
        tok = args[i]
        if tok in ("-h", "--help", "-v", "--version"):
            return True, ""
        if tok == "--profile":
            i += 2
            continue
        if tok.startswith("--profile="):
            i += 1
            continue
        return False, f"lark-cli global flag `{tok}` is blocked for secretary"

    rest = args[i:]
    if not rest:
        return True, ""

    cmd1 = rest[0]
    if cmd1 in LARK_READ_TOP_LEVEL:
        return _check_lark_output_flags(rest[1:])

    if cmd1 == "api":
        method = rest[1].upper() if len(rest) > 1 else ""
        if method == "GET":
            return _check_lark_output_flags(rest[2:], block_api_exfil=True)
        if method in ("-H", "--HELP"):
            return True, ""
        return False, f"lark-cli api method `{method}` is blocked for secretary (read-only GET only)"

    sub = rest[1] if len(rest) > 1 else ""
    if sub in ("-h", "--help") and len(rest) == 2:
        return True, ""

    if (cmd1, sub) in LARK_READ_MGMT_PAIRS:
        return _check_lark_output_flags(rest[2:])

    if cmd1 not in LARK_READ_DOMAINS:
        return False, f"lark-cli domain `{cmd1}` is blocked for secretary"

    if not sub:
        return False, f"lark-cli `{cmd1}` requires a read-only subcommand"

    if len(rest) == 3 and rest[2] in ("-h", "--help"):
        return True, ""

    # 1. Domain +shortcut allowlist
    if sub.startswith("+"):
        allowed_subs = LARK_READ_SHORTCUTS.get(cmd1, set())
        if sub not in allowed_subs:
            return False, f"lark-cli `{cmd1} {sub}` is blocked for secretary (not in read-only allowlist)"
        tail = rest[2:]
        require_out = False
        require_out_flag = None
        if cmd1 == "whiteboard" and sub == "+export":
            for idx, a in enumerate(tail):
                if a == "--output-type=preview" or (a == "--output-type" and idx + 1 < len(tail) and tail[idx + 1] == "preview"):
                    require_out = True
        elif cmd1 == "minutes" and sub == "+detail":
            # `--transcript` writes ./minutes/<token>/ by default unless --output-dir is explicitly confined
            for a in tail:
                if a == "--transcript" or (a.startswith("--transcript=") and a.split("=", 1)[1].lower() not in ("false", "0")):
                    require_out_flag = "--output-dir"
        return _check_lark_output_flags(tail, require_output=require_out, require_output_flag=require_out_flag)

    # 2. Direct domain read-only subcommand (`lark-cli docs get --doc ...`, `lark-cli docs list ...`)
    if sub in ("get", "list") and (len(rest) == 2 or rest[2].startswith("-")):
        return _check_lark_output_flags(rest[2:])

    # 3. Raw typed API resource: `lark-cli <domain> <resource> <method> [flags]`
    if len(rest) >= 3 and not sub.startswith("-"):
        method = rest[2]
        if method in LARK_RAW_READ_METHODS:
            return _check_lark_output_flags(rest[3:])
        return False, f"lark-cli raw method `{cmd1} {sub} {method}` is blocked for secretary"

    return False, f"lark-cli `{cmd1} {sub}` is blocked for secretary"


def _resolve_trusted_cmd(raw_cmd_token):
    """Reject arbitrary executable paths (e.g. ./cat, /tmp/x/git) masquerading as allowlisted tools."""
    if "/" not in raw_cmd_token:
        return raw_cmd_token, ""
    base = os.path.basename(raw_cmd_token)
    if not base:
        return "", f"invalid command path `{raw_cmd_token}`"
    real = os.path.realpath(raw_cmd_token)
    if any(real.startswith(pfx) for pfx in TRUSTED_BIN_PREFIXES):
        return base, ""
    which_path = shutil.which(base)
    if which_path and os.path.realpath(which_path) == real:
        return base, ""
    return "", f"untrusted executable path `{raw_cmd_token}` is blocked for secretary"


def _is_long_flag_prefix(tok, blocked_long_names):
    """Catch GNU getopt_long unambiguous prefix abbreviations (e.g. --out=, --compress=, --s=, --comp)."""
    if not tok.startswith("--"):
        return False
    name = tok.split("=", 1)[0]
    if len(name) < 3:
        return False
    return any(b.startswith(name) for b in blocked_long_names)


def _is_safe_git_c_dir(path_arg):
    """Block `git -C` targeting secretary-writable dirs (.conductor/* or /tmp/*) to prevent .git/config code exec."""
    if not path_arg:
        return False
    base_cwd = _effective_cwd()
    abs_target = path_arg if os.path.isabs(path_arg) else os.path.join(base_cwd, path_arg)
    real_target = os.path.realpath(os.path.abspath(abs_target))
    cd_dir = _find_nearest_conductor_dir()
    if cd_dir:
        if real_target == cd_dir or real_target.startswith(cd_dir + os.sep):
            return False
        proj_root = os.path.realpath(os.path.dirname(cd_dir))
        if real_target == proj_root:
            return True
    tmp_root = os.path.realpath("/tmp")
    if real_target == tmp_root or real_target.startswith(tmp_root + os.sep):
        return False
    if "/.conductor/" in real_target or real_target.endswith("/.conductor"):
        return False
    return True


def _check_awk(args):
    """Strict allowlist for awk: only -F <sep> and -v k=v flags, and safe inline program text."""
    i = 0
    while i < len(args) and args[i].startswith("-") and args[i] != "-":
        a = args[i]
        if a == "--":
            i += 1
            break
        if a == "-F":
            if i + 1 >= len(args):
                return False, "awk -F requires a separator"
            if SHELL_VAR_EXPANSION_RE.search(args[i + 1]):
                return False, "shell variable expansion in awk -F is blocked for secretary"
            i += 2
            continue
        if a.startswith("-F") and len(a) > 2:
            if SHELL_VAR_EXPANSION_RE.search(a[2:]):
                return False, "shell variable expansion in awk -F is blocked for secretary"
            i += 1
            continue
        if a == "-v":
            if i + 1 >= len(args):
                return False, "awk -v requires an assignment"
            if SHELL_VAR_EXPANSION_RE.search(args[i + 1]):
                return False, "shell variable expansion in awk -v is blocked for secretary"
            i += 2
            continue
        if a.startswith("-v") and len(a) > 2:
            if SHELL_VAR_EXPANSION_RE.search(a[2:]):
                return False, "shell variable expansion in awk -v is blocked for secretary"
            i += 1
            continue
        return False, f"awk flag `{a}` is blocked for secretary"

    rest = args[i:]
    if not rest:
        return False, "awk without an inline program is blocked for secretary"
    prog = rest[0]
    if any(x in prog for x in ("system(", "getline", ">", "|", "@")):
        return False, "mutating or directive awk expression is blocked for secretary"
    for operand in rest[1:]:
        if SHELL_VAR_EXPANSION_RE.search(operand):
            return False, "shell variable expansion in awk file operand is blocked for secretary"
    return True, ""


def _check_git_list_only(sub, rest, no_val_flags, with_val_flags):
    """Allow only read-only listing forms of `git branch` / `git tag` (block branch/tag creation & edits)."""
    has_list_flag = False
    i = 0
    while i < len(rest):
        a = rest[i]
        if a == "--":
            i += 1
            if not has_list_flag and i < len(rest):
                return False, f"mutating `git {sub}` positional target is blocked for secretary"
            break
        if a.startswith("-"):
            if sub == "tag" and re.match(r"^-n\d+$", a):
                has_list_flag = True
                i += 1
                continue
            flag_name = a.split("=", 1)[0]
            if flag_name in ("-l", "--list"):
                has_list_flag = True
                i += 1
                continue
            if "=" in a:
                if flag_name in with_val_flags:
                    i += 1
                    continue
                return False, f"git {sub} flag `{a}` is blocked for secretary"
            if a in with_val_flags:
                i += 2
                continue
            if a in no_val_flags:
                i += 1
                continue
            return False, f"git {sub} flag `{a}` is blocked for secretary"
        # Positional arg: only safe as a pattern when -l/--list was explicitly specified
        if not has_list_flag:
            return False, f"mutating `git {sub} {a}` is blocked for secretary (use --list to filter)"
        i += 1
    return True, ""


def _check_segment(seg):
    seg = seg.strip()
    if not seg:
        return True, ""

    # Block redirections (except harmless 2>/dev/null, >/dev/null, 2>&1 at word boundary),
    # process substitution, command substitution, and background `&`
    cleaned = re.sub(r"(?:[12]&?>|2>)\s*/dev/null(?=\s|$)", "", seg)
    cleaned = re.sub(r"2>&1(?=\s|$)", "", cleaned)
    for bad in (">", "<<", "<(", ">(", "`", "$(", "&"):
        if bad in cleaned:
            return False, f"shell operator `{bad}` is blocked for secretary"

    try:
        tokens = shlex.split(cleaned)
    except ValueError:
        return False, "unparseable shell quoting is blocked for secretary"

    tokens, env_err = _strip_leading_env(tokens)
    if env_err:
        return False, env_err
    if not tokens:
        return True, ""

    cmd, path_err = _resolve_trusted_cmd(tokens[0])
    if path_err:
        return False, path_err
    args = tokens[1:]

    # 1. Canonical Conductor helper scripts ONLY (OWN_SCRIPTS_DIR or verified installed copy)
    if cmd in ("bash", "sh") and args:
        script_path = args[0]
        sub = args[1] if len(args) > 1 else ""
        if _is_canonical_conductor_script(script_path, "cd-tmux.sh") and sub in CD_SCRIPT_SAFE_SUBS:
            if any(SHELL_VAR_EXPANSION_RE.search(a) for a in args[1:]):
                return False, "shell variable expansion in cd-tmux.sh arguments is blocked for secretary"
            if sub == "status" and any(a in ("--unlock", "--lock") for a in args[2:]):
                return False, "mutating status flag (`--unlock`/`--lock`) is blocked for secretary"
            return True, ""
        return False, f"shell script invocation `{tokens[0]} {script_path}` is blocked for secretary"

    if cmd in ("python", "python3") and args:
        script_path = args[0]
        sub = args[1] if len(args) > 1 else ""
        if _is_canonical_conductor_script(script_path, "cd-orca.py") and sub in CD_SCRIPT_SAFE_SUBS:
            if any(SHELL_VAR_EXPANSION_RE.search(a) for a in args[1:]):
                return False, "shell variable expansion in cd-orca.py arguments is blocked for secretary"
            if sub == "status" and any(a in ("--unlock", "--lock") for a in args[2:]):
                return False, "mutating status flag (`--unlock`/`--lock`) is blocked for secretary"
            return True, ""
        return False, f"python execution `{cmd} {script_path}` is blocked for secretary"

    # 2. Orca CLI read/mailbox commands
    if cmd in ("orca", "orca-ide", "orca-dev"):
        if any(SHELL_VAR_EXPANSION_RE.search(a) for a in args):
            return False, "shell variable expansion in orca arguments is blocked for secretary"
        sub1 = args[0] if len(args) > 0 else ""
        sub2 = args[1] if len(args) > 1 else ""
        if (sub1, sub2) in ORCA_READ_PAIRS or (sub1,) in ORCA_READ_PAIRS:
            return True, ""
        return False, f"orca subcommand `{sub1} {sub2}` is blocked for secretary"

    # 2b. Lark/Feishu CLI read-only inspection (strict allowlist; all writes blocked)
    if cmd == "lark-cli":
        return _check_lark_cli(args)

    # 2c. Proxy env unset required before Feishu/Lark API calls
    if cmd == "unset":
        if args and all(a in ALLOWED_UNSET_VARS for a in args):
            return True, ""
        return False, "unset is only allowed for proxy env vars (*_proxy/*_PROXY) for secretary"

    # 3. Git read-only commands (reject config injection / output / ext-diff / textconv / var indirection)
    if cmd == "git":
        if not _is_safe_git_c_dir(_effective_cwd()):
            return False, "git execution inside a secretary-writable working directory is blocked for secretary"
        if any(SHELL_VAR_EXPANSION_RE.search(a) for a in args):
            return False, "shell variable expansion in git arguments is blocked for secretary"
        idx = 0
        while idx < len(args) and args[idx].startswith("-"):
            tok = args[idx]
            if (
                tok in ("-c", "--config-env", "--exec-path", "--git-dir", "--work-tree")
                or tok.startswith(("-c", "--config-env=", "--exec-path=", "--git-dir=", "--work-tree="))
                or _is_long_flag_prefix(tok, ("--config-env", "--exec-path", "--git-dir", "--work-tree"))
            ):
                return False, f"git option `{tok}` is blocked for secretary"
            if tok == "-C":
                if idx + 1 >= len(args) or not _is_safe_git_c_dir(args[idx + 1]):
                    return False, "git -C target is blocked for secretary"
                idx += 2
            elif tok.startswith("-C") and len(tok) > 2:
                if not _is_safe_git_c_dir(tok[2:]):
                    return False, "git -C target is blocked for secretary"
                idx += 1
            else:
                idx += 1
        sub = args[idx] if idx < len(args) else ""
        rest = args[idx + 1:]
        if sub in GIT_READ_SUBCMDS:
            for a in rest:
                if a in ("--output", "--ext-diff", "--textconv") or a.startswith("--output="):
                    return False, f"git flag `{a}` is blocked for secretary"
            if sub == "branch":
                return _check_git_list_only("branch", rest, GIT_BRANCH_LIST_FLAGS_NO_VAL, GIT_BRANCH_LIST_FLAGS_WITH_VAL)
            if sub == "tag":
                return _check_git_list_only("tag", rest, GIT_TAG_LIST_FLAGS_NO_VAL, GIT_TAG_LIST_FLAGS_WITH_VAL)
            return True, ""
        return False, f"git subcommand `{sub}` is blocked for secretary"

    # 4. Find (block -delete / -exec* / -ok* / -fprint* / -fls / var indirection)
    if cmd == "find":
        for a in args:
            if SHELL_VAR_EXPANSION_RE.search(a):
                return False, "shell variable expansion in find arguments is blocked for secretary"
            if a in ("-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls"):
                return False, f"mutating find action `{a}` is blocked for secretary"
        return True, ""

    # 5. Standard read-only utilities with per-tool dangerous-flag checks
    if cmd in READ_ONLY_CMDS:
        if cmd != "awk" and any(SHELL_VAR_EXPANSION_RE.search(a) for a in args):
            return False, f"shell variable expansion in `{cmd}` arguments is blocked for secretary"
        if cmd == "printf":
            for a in args:
                if a == "-v" or (a.startswith("-") and not a.startswith("--") and "v" in a[1:]):
                    return False, f"printf variable-assignment flag `{a}` is blocked for secretary"
        elif cmd == "rg":
            for a in args:
                if _is_long_flag_prefix(a, ("--pre", "--pre-glob")):
                    return False, f"rg preprocessor flag `{a}` is blocked for secretary"
        elif cmd == "sort":
            for a in args:
                if (
                    (a.startswith("-") and not a.startswith("--") and "o" in a[1:])
                    or _is_long_flag_prefix(a, ("--output", "--compress-program"))
                ):
                    return False, f"sort flag `{a}` is blocked for secretary"
        elif cmd == "uniq":
            # uniq [OPTION]... [INPUT [OUTPUT]]: >=2 positional args writes to OUTPUT
            positionals = []
            skip = False
            for a in args:
                if skip:
                    skip = False
                    continue
                if a in ("-f", "-s", "-w", "--skip-fields", "--skip-chars", "--check-chars"):
                    skip = True
                    continue
                if not a.startswith("-") or a == "-":
                    positionals.append(a)
            if len(positionals) >= 2:
                return False, "uniq with an output file argument is blocked for secretary"
        elif cmd == "yq":
            for a in args:
                if (
                    _is_long_flag_prefix(a, ("--inplace", "--split-exp", "--split-exp-file"))
                    or (a.startswith("-") and not a.startswith("--") and ("i" in a[1:] or "s" in a[1:]))
                ):
                    return False, f"yq write flag `{a}` is blocked for secretary"
        elif cmd == "date":
            for a in args:
                if (
                    _is_long_flag_prefix(a, ("--set",))
                    or (a.startswith("-") and not a.startswith("--") and "s" in a[1:])
                ):
                    return False, f"date set flag `{a}` is blocked for secretary"
        elif cmd == "file":
            for a in args:
                if (
                    _is_long_flag_prefix(a, ("--compile",))
                    or (a.startswith("-") and not a.startswith("--") and "C" in a[1:])
                ):
                    return False, f"file compile flag `{a}` is blocked for secretary"
        elif cmd == "awk":
            return _check_awk(args)
        return True, ""

    return False, f"command `{cmd}` is not in the secretary read-only allowlist"


def validate_command(raw_cmd):
    text = (raw_cmd or "").strip()
    if not text:
        return True, ""
    if UNSAFE_CTRL_RE.search(text):
        return False, "control characters in shell command are blocked for secretary"
    if "\n" in text:
        segments = []
        for line in text.split("\n"):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            segments.extend(re.split(r"\s*(?:&&|\|\||;|\|)\s*", line))
    else:
        segments = re.split(r"\s*(?:&&|\|\||;|\|)\s*", text)

    for seg in segments:
        ok, reason = _check_segment(seg)
        if not ok:
            return False, reason
    return True, ""


def main(argv):
    cmd = argv[1] if len(argv) > 1 else sys.stdin.read()
    ok, reason = validate_command(cmd)
    if ok:
        return 0
    print(f"Secretary (CD-S01) shell write-lock: {reason}. Secretary is read-only across project files and master records.")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
