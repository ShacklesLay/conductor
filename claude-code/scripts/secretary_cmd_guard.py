#!/usr/bin/env python3
"""Read-only command allowlist guard for Conductor SECRETARY (CD-S01) across all engines.

Exits 0 if the shell command is safe (read-only inspection or Conductor status/notify/escalate).
Exits 1 with a short denial reason on stdout if the command may mutate files, git state,
or bypass the secretary hard write-lock.
"""

import os
import re
import shlex
import sys


OWN_SCRIPTS_DIR = os.path.realpath(os.path.dirname(os.path.abspath(__file__)))

# Strict read-only utilities (never includes `command`, `env`, `xargs`, `sed`, `tee`, etc.)
READ_ONLY_CMDS = {
    "cat", "head", "tail", "less", "more", "wc", "ls", "stat", "file",
    "pwd", "echo", "printf", "true", "false", "test", "[",
    "grep", "egrep", "fgrep", "rg", "ag", "awk", "cut", "sort", "uniq", "tr", "jq", "yq",
    "dirname", "basename", "realpath", "readlink", "date", "which",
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


def _strip_leading_env(tokens):
    i = 0
    while i < len(tokens) and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", tokens[i]):
        i += 1
    return tokens[i:]


def _is_canonical_conductor_script(path_arg, expected_name):
    if not path_arg:
        return False
    real = os.path.realpath(path_arg)
    return real == os.path.join(OWN_SCRIPTS_DIR, expected_name)


def _check_segment(seg):
    seg = seg.strip()
    if not seg:
        return True, ""

    # Block redirections (except harmless 2>/dev/null, >/dev/null, 2>&1), process substitution,
    # command substitution, and background `&`
    cleaned = re.sub(r"(?:[12]&?>|2>)\s*/dev/null", "", seg)
    cleaned = re.sub(r"2>&1", "", cleaned)
    for bad in (">", "<<", "<(", ">(", "`", "$(", "&"):
        if bad in cleaned:
            return False, f"shell operator `{bad}` is blocked for secretary"

    try:
        tokens = shlex.split(cleaned)
    except ValueError:
        return False, "unparseable shell quoting is blocked for secretary"

    tokens = _strip_leading_env(tokens)
    if not tokens:
        return True, ""

    cmd = os.path.basename(tokens[0])
    args = tokens[1:]

    # 1. Canonical Conductor helper scripts ONLY (realpath must match installed claude-code/scripts/)
    if cmd in ("bash", "sh") and args:
        script_path = args[0]
        sub = args[1] if len(args) > 1 else ""
        if _is_canonical_conductor_script(script_path, "cd-tmux.sh") and sub in CD_SCRIPT_SAFE_SUBS:
            return True, ""
        return False, f"shell script invocation `{tokens[0]} {script_path}` is blocked for secretary"

    if cmd in ("python", "python3") and args:
        script_path = args[0]
        sub = args[1] if len(args) > 1 else ""
        if _is_canonical_conductor_script(script_path, "cd-orca.py") and sub in CD_SCRIPT_SAFE_SUBS:
            return True, ""
        return False, f"python execution `{cmd} {script_path}` is blocked for secretary"

    # 2. Orca CLI read/mailbox commands
    if cmd in ("orca", "orca-ide", "orca-dev"):
        sub1 = args[0] if len(args) > 0 else ""
        sub2 = args[1] if len(args) > 1 else ""
        if (sub1, sub2) in ORCA_READ_PAIRS or (sub1,) in ORCA_READ_PAIRS:
            return True, ""
        return False, f"orca subcommand `{sub1} {sub2}` is blocked for secretary"

    # 3. Git read-only commands (reject config injection / output / ext-diff / textconv)
    if cmd == "git":
        idx = 0
        while idx < len(args) and args[idx].startswith("-"):
            tok = args[idx]
            if tok in ("-c", "--config-env", "--exec-path") or tok.startswith(("--config-env=", "--exec-path=", "-c")):
                return False, f"git option `{tok}` is blocked for secretary"
            if tok in ("-C", "--git-dir", "--work-tree"):
                idx += 2
            else:
                idx += 1
        sub = args[idx] if idx < len(args) else ""
        rest = args[idx + 1:]
        if sub in GIT_READ_SUBCMDS:
            for a in rest:
                if a in ("--output", "--ext-diff", "--textconv") or a.startswith("--output="):
                    return False, f"git flag `{a}` is blocked for secretary"
            if sub == "branch" and any(f in rest for f in ("-d", "-D", "-m", "-M", "-c", "-C", "--delete", "--move", "--copy")):
                return False, "mutating git branch flag is blocked for secretary"
            if sub == "tag" and any(f in rest for f in ("-d", "-a", "-s", "-f", "--delete")):
                return False, "mutating git tag flag is blocked for secretary"
            return True, ""
        return False, f"git subcommand `{sub}` is blocked for secretary"

    # 4. Find (block -delete / -exec* / -ok* / -fprint* / -fls)
    if cmd == "find":
        for a in args:
            if a in ("-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls"):
                return False, f"mutating find action `{a}` is blocked for secretary"
        return True, ""

    # 5. Standard read-only utilities with per-tool dangerous-flag checks
    if cmd in READ_ONLY_CMDS:
        if cmd == "rg":
            for a in args:
                if a in ("--pre", "--pre-glob") or a.startswith(("--pre=", "--pre-glob=")):
                    return False, f"rg preprocessor flag `{a}` is blocked for secretary"
        elif cmd == "sort":
            for a in args:
                if a == "-o" or a.startswith("-o") or a == "--output" or a.startswith("--output="):
                    return False, f"sort output flag `{a}` is blocked for secretary"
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
                if a in ("-i", "--inplace") or (a.startswith("-") and not a.startswith("--") and "i" in a[1:]):
                    return False, f"yq in-place flag `{a}` is blocked for secretary"
        elif cmd == "awk":
            joined = " ".join(args)
            if any(x in joined for x in ("system(", "getline", ">", "|")):
                return False, "mutating awk expression is blocked for secretary"
        return True, ""

    return False, f"command `{cmd}` is not in the secretary read-only allowlist"


def validate_command(raw_cmd):
    text = (raw_cmd or "").strip()
    if not text:
        return True, ""
    if "\n" in text:
        segments = []
        for line in text.splitlines():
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
