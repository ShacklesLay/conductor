#!/usr/bin/env bash
# sync-commands.sh — single-source command generator for conductor.
#
# ONE canonical body per command lives in commands-src/. This generator emits,
# for every command, ALL engine artifacts from that single source:
#   • claude slash-command  -> claude-code/commands/<name>.md
#   • codex skill           -> skills/<name>/SKILL.md  (+ agents/openai.yaml)
#   • antigravity skill     -> antigravity/skills/<name>/SKILL.md (when antigravity/ exists)
#
# WHY A GENERATOR (not a runtime shim like the hooks): a hook injects text at
# runtime, so one shared script + a thin per-engine envelope suffices. Commands
# are STATIC files each engine discovers in its own root — so the single source is
# reconciled at BUILD time. Same spirit as branch-context.sh (one SoT, per-engine
# adapters); different mechanism because the delivery is a file, not a hook call.
#
# SOP to change a command:  edit commands-src/<name>.body.md (instructions) and/or
# commands-src/<name>.meta.yaml (metadata + per-engine preamble), then run this.
# NEVER hand-edit the generated files — they carry an AUTO-GENERATED header and are
# overwritten on every run.
#
# Usage:
#   sync-commands.sh           regenerate all engine artifacts from commands-src/
#   sync-commands.sh --check   regenerate to a temp dir and diff vs committed;
#                              exit non-zero if anything is stale (CI / idempotency).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

MODE="write"
[ "${1:-}" = "--check" ] && MODE="check"

command -v python3 >/dev/null 2>&1 || { echo "sync-commands.sh: python3 required" >&2; exit 2; }

REPO_ROOT="$REPO_ROOT" MODE="$MODE" python3 - <<'PY'
import json, os, re, sys, tempfile, difflib
from pathlib import Path

try:
    import yaml
except ImportError:
    sys.exit("sync-commands.sh: PyYAML required (pip install pyyaml)")

REPO = Path(os.environ["REPO_ROOT"])
MODE = os.environ["MODE"]
SRC = REPO / "commands-src"
CLAUDE_CMD = REPO / "claude-code" / "commands"
CODEX_SKILLS = REPO / "skills"
HAS_AGY = (REPO / "antigravity").is_dir()
AGY_SKILLS = REPO / "antigravity" / "skills"

HDR = ("<!-- AUTO-GENERATED from commands-src/{name}.{{body.md,meta.yaml}} by "
       "sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->")

RESIDUAL_TOKEN_RE = re.compile(r"@@[A-Za-z0-9_]+@@")


def dq(s: str) -> str:
    """YAML double-quoted scalar (JSON scalars are valid YAML), non-ASCII kept literal."""
    return json.dumps(s, ensure_ascii=False)


def apply_subst(meta, text, engine):
    """Per-engine token substitution for the ONE genuinely engine-specific bit a
    shared body can carry (e.g. the shared-scripts path: claude resolves it via
    ${CLAUDE_PLUGIN_ROOT}, codex via a $CODEX_HOME skill-local symlink). The LOGIC
    stays single-source; only the resolved path token differs. Fails loud if the text
    uses a token the meta does not map for this engine.

    Applies to the PREAMBLE as well as the body. It did not until 2026-07-30, and the
    failure was silent: cd-merge's Step 0 shipped a literal @@PLUGIN_ROOT@@ in both
    engine artifacts, so its `begin-merge` line could never open the file."""
    for token, mapping in (meta.get("substitutions") or {}).items():
        if token in text:
            if engine not in mapping:
                sys.exit(f"{meta['name']}: text uses {token} but substitutions has "
                         f"no '{engine}' value for it")
            text = text.replace(token, mapping[engine])
    return text


def assert_no_residual_tokens(path, content):
    """No @@TOKEN@@ may survive into a generated artifact. A leftover token is not a
    cosmetic defect: it ships as a path/argument that cannot resolve at runtime, and
    nothing downstream notices. Fail the build instead."""
    leftover = sorted(set(RESIDUAL_TOKEN_RE.findall(content)))
    if leftover:
        sys.exit(f"{path.name}: generated artifact still contains unsubstituted "
                 f"token(s) {', '.join(leftover)} — add them to the meta's "
                 f"`substitutions` (with a value for every engine), or stop using the "
                 f"token there.")


def render_claude(name, meta, body):
    body = apply_subst(meta, body, "claude")
    fm = ["---", f"description: {dq(meta['description'])}"]
    hint = meta.get("argument_hint", "")
    if hint:
        fm.append(f"argument-hint: {dq(hint)}")
    tools = meta.get("allowed_tools")
    if tools is not None:
        fm.append("allowed-tools: " + json.dumps(tools, ensure_ascii=False))
    fm.append("---")
    parts = ["\n".join(fm), "", HDR.format(name=name), ""]
    pre = apply_subst(meta, (meta.get("claude_preamble") or ""), "claude").rstrip("\n")
    if pre:
        parts += [pre, ""]
    parts.append(body.rstrip("\n") + "\n")
    return "\n".join(parts)


def render_codex_skill(name, meta, body):
    body = apply_subst(meta, body, "codex")
    fm = ["---", f"name: {name}", f"description: {dq(meta['description'])}", "---"]
    parts = ["\n".join(fm), "", HDR.format(name=name), ""]
    pre = apply_subst(meta, (meta.get("codex_preamble") or ""), "codex").rstrip("\n")
    if pre:
        parts += [pre, ""]
    parts.append(body.rstrip("\n") + "\n")
    return "\n".join(parts)


def render_agy_skill(name, meta, body):
    body = apply_subst(meta, body, "agy")
    fm = ["---", f"name: {name}", f"description: {dq(meta['description'])}", "---"]
    parts = ["\n".join(fm), "", HDR.format(name=name), ""]
    raw_pre = meta.get("agy_preamble")
    if raw_pre is None:
        raw_pre = meta.get("codex_preamble") or ""
        raw_pre = raw_pre.replace("${CODEX_HOME:-$HOME/.codex}", "${AGY_CONFIG_DIR:-$HOME/.gemini/config}")
        raw_pre = raw_pre.replace("$CODEX_HOME", "${AGY_CONFIG_DIR:-$HOME/.gemini/config}")
    pre = apply_subst(meta, raw_pre, "agy").rstrip("\n")
    if pre:
        parts += [pre, ""]
    parts.append(body.rstrip("\n") + "\n")
    return "\n".join(parts)


def render_openai_yaml(meta):
    iface = meta.get("interface")
    if not iface:
        return None
    # Master-only commands set codex_implicit: false so they are NOT injected into
    # every codex session's context (no branch-catalog clutter); they stay invokable
    # explicitly via $cd-<x>. Branch-facing commands default to implicit invocation.
    doc = {"interface": {k: iface[k] for k in
                         ("display_name", "short_description", "default_prompt")
                         if k in iface},
           "policy": {"allow_implicit_invocation": bool(meta.get("codex_implicit", True))}}
    return yaml.safe_dump(doc, allow_unicode=True, sort_keys=False,
                          default_flow_style=False, width=10 ** 9)


def targets():
    """Yield (path, content) for every artifact that should exist."""
    for meta_path in sorted(SRC.glob("*.meta.yaml")):
        name = meta_path.name[: -len(".meta.yaml")]
        meta = yaml.safe_load(meta_path.read_text()) or {}
        body = (SRC / f"{name}.body.md").read_text()
        pairs = [
            (CLAUDE_CMD / f"{name}.md", render_claude(name, meta, body)),
            (CODEX_SKILLS / name / "SKILL.md", render_codex_skill(name, meta, body)),
        ]
        if HAS_AGY:
            pairs.append((AGY_SKILLS / name / "SKILL.md", render_agy_skill(name, meta, body)))
        for path, content in pairs:
            assert_no_residual_tokens(path, content)
            yield path, content
        oy = render_openai_yaml(meta)
        if oy is not None:
            yield CODEX_SKILLS / name / "agents" / "openai.yaml", oy


def main():
    drift = []
    wrote = []
    for path, content in targets():
        old = path.read_text() if path.exists() else None
        if old == content:
            continue
        if MODE == "check":
            drift.append((path, old, content))
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content)
            wrote.append(path)

    if MODE == "check":
        if drift:
            for path, old, new in drift:
                rel = path.relative_to(REPO)
                print(f"STALE: {rel}")
                diff = difflib.unified_diff(
                    (old or "").splitlines(True), new.splitlines(True),
                    fromfile=f"committed/{rel}", tofile=f"generated/{rel}")
                sys.stdout.writelines(diff)
            sys.exit(f"\nsync-commands.sh --check: {len(drift)} artifact(s) stale. "
                     f"Run sync-commands.sh and commit.")
        print("sync-commands.sh --check: all engine artifacts up to date.")
    else:
        if wrote:
            for p in wrote:
                print(f"wrote {p.relative_to(REPO)}")
        else:
            print("sync-commands.sh: already up to date (no changes).")


main()
PY
