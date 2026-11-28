#!/usr/bin/env python3
"""Resolve a session's terminal without trusting a daemon's inherited TMUX_PANE."""

import os
from pathlib import Path
import re
import subprocess
import sys


def tmux(*args):
    try:
        return subprocess.check_output(["tmux", *args], text=True, stderr=subprocess.DEVNULL).strip()
    except (OSError, subprocess.CalledProcessError):
        return ""


def process(pid):
    try:
        path = Path("/proc") / str(pid)
        fields = (path / "stat").read_text().rsplit(")", 1)[1].split()
        return {
            "parent": int(fields[1]), "group": int(fields[2]),
            "tty": int(fields[4]), "foreground": int(fields[5]),
            "command": (path / "comm").read_text().strip(),
        }
    except (OSError, ValueError, IndexError):
        return None


def title_session(title):
    # Codex titles end in " | <uuid>" (possibly shortened with an ellipsis).
    # This matches a session ID, never the human task title or a branch name.
    suffix = title.rsplit(" | ", 1)[-1]
    match = re.fullmatch(r"([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{5,12})(?:\.\.\.|…)?", suffix)
    return match.group(1) if match else ""


def resolve(session_id):
    rows = []
    for row in tmux("list-panes", "-a", "-F", "#{pane_id}|#{pane_pid}|#{@cd_session}|#{pane_title}").splitlines():
        fields = row.split("|", 3)
        if len(fields) == 4:
            rows.append(fields)
    matches = []
    if session_id:
        for pane, _, stamped, title in rows:
            displayed = title_session(title)
            if displayed:
                if session_id.startswith(displayed):
                    matches.append(pane)
            elif stamped == session_id:
                matches.append(pane)
        if len(matches) == 1:
            return matches[0]
        if matches:
            return ""  # Multiple terminals display this session; do not pick one arbitrarily.

    # A direct CLI owns its terminal through the process tree. A detached app-server
    # does not: its TMUX_PANE describes the server launcher, not the requesting UI.
    ancestors = set()
    pid = os.getpid()
    while pid > 1 and pid not in ancestors:
        ancestors.add(pid)
        info = process(pid)
        if not info:
            break
        # A server can remain attached to its launch terminal as well. Its
        # descendants still do not own that terminal on behalf of every thread.
        if info.get("command") == "magpie":
            return ""
        if info.get("command") == "codex":
            try:
                args = (Path("/proc") / str(pid) / "cmdline").read_bytes().split(b"\0")
            except OSError:
                return ""
            if b"app-server" in args or b"app-server-daemon" in args:
                return ""
        pid = info["parent"]
    owned = [pane for pane, pid, _, _ in rows if pid.isdigit() and int(pid) in ancestors]
    return owned[0] if len(owned) == 1 else ""


def is_agent(pane, allowed):
    pid = tmux("display-message", "-p", "-t", pane, "#{pane_pid}")
    if not pid.isdigit():
        return False
    root = process(int(pid))
    if not root or root["foreground"] <= 0:
        return False
    processes = {}
    for path in Path("/proc").iterdir():
        if path.name.isdigit():
            info = process(int(path.name))
            if info:
                processes[int(path.name)] = info
    descendants = {int(pid)}
    while True:
        more = {p for p, info in processes.items() if info["parent"] in descendants}
        if more <= descendants:
            break
        descendants |= more
    # Inspect only the foreground launcher and its children. Background agents in
    # an otherwise ordinary shell or Python worker must not make it a recipient.
    foreground = {p for p in descendants if p in processes and
                  processes[p]["group"] == root["foreground"] and
                  processes[p]["tty"] == root["tty"] and
                  processes[p]["command"] not in {"bash", "sh", "zsh", "fish", "dash", "ksh"}}
    while True:
        more = {p for p, info in processes.items() if info["parent"] in foreground}
        if more <= foreground:
            break
        foreground |= more
    for pid in foreground:
        command = processes[pid]["command"]
        if command not in allowed:
            continue
        if command != "node":
            return True
        # Browser helpers are also Node processes (magpie web -> xdg-open ->
        # code-server). Only an actual agent entry point makes a wrapper live.
        try:
            args = (Path("/proc") / str(pid) / "cmdline").read_bytes().decode().split("\0")
        except (OSError, UnicodeError):
            continue
        if len(args) > 1 and (Path(args[1]).name in {"claude", "codex"} or
                              "/@anthropic-ai/claude-code/" in args[1]):
            return True
    return False


if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] == "is-agent":
        sys.exit(0 if is_agent(sys.argv[2], set(sys.argv[3:])) else 1)
    print(resolve(sys.argv[1] if len(sys.argv) > 1 else ""))
