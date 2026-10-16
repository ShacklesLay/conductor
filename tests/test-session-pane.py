#!/usr/bin/env python3
"""Regression cases for daemon inheritance, terminal views, and wrapper liveness."""
import importlib.util
import os
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "session_pane", Path(__file__).resolve().parents[1] / "claude-code/scripts/session-pane.py")
pane = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pane)

SID = "01a14483-a3af-74f1-93e0-95fdb332bf9e"
OTHER = "01a13d96-02e1-7371-ac88-1a4ac2b8c428"


class SessionPaneTest(unittest.TestCase):
    def resolve(self, rows, ancestors=None):
        with patch.object(pane, "tmux", return_value=rows), patch.object(
            pane, "process", side_effect=lambda pid: (ancestors or {}).get(pid)
        ), patch.dict(os.environ, {"TMUX_PANE": "%68"}):
            return pane.resolve(SID)

    def test_detached_server_does_not_own_launcher_pane(self):
        self.assertEqual(self.resolve("%68|123|||CD-199"), "")

    def test_session_title_finds_actual_ui_despite_server_env(self):
        self.assertEqual(self.resolve(
            f"%68|123||CD-199\n%91|456||Task | streaming | {SID[:29]}..."), "%91")

    def test_metadata_handles_titles_without_session_id(self):
        self.assertEqual(self.resolve(f"%91|456|{SID}|CD-205"), "%91")

    def test_reused_pane_title_overrides_stale_metadata(self):
        self.assertEqual(self.resolve(f"%68|123|{SID}|Task | streaming | {OTHER}"), "")

    def test_duplicate_views_are_ambiguous(self):
        self.assertEqual(self.resolve(f"%1|123|{SID}|one\n%2|456|{SID}|two"), "")

    def test_direct_cli_uses_process_ancestry(self):
        self.assertEqual(self.resolve("%91|456||plain", {
            os.getpid(): {"parent": 456}, 456: {"parent": 1}}), "%91")

    def test_attached_app_server_does_not_own_its_launch_pane_for_threads(self):
        with patch.object(Path, "read_bytes", return_value=b"codex\0app-server\0"):
            self.assertEqual(self.resolve("%68|456||CD-199", {
                os.getpid(): {"parent": 123},
                123: {"parent": 456, "command": "codex"},
                456: {"parent": 1}}), "")

    def test_task_text_is_not_session_identity(self):
        self.assertEqual(self.resolve(f"%91|456||Discuss {SID} and CD-199"), "")

    def agent(self, foreground, commands):
        infos = {
            1: dict(parent=0, group=1, tty=10, foreground=foreground, command="bash"),
            2: dict(parent=1, group=2, tty=10, foreground=2, command="python3"),
            3: dict(parent=2, group=3, tty=11, foreground=3, command=commands),
        }
        with patch.object(pane, "tmux", return_value="1"), patch.object(
            pane, "process", side_effect=lambda pid: infos.get(pid)
        ), patch.object(Path, "iterdir", return_value=[Path(str(p)) for p in infos]):
            return pane.is_agent("%91", {"codex", "claude", "node"})

    def test_foreground_clipboard_wrapper_with_codex_is_agent(self):
        self.assertTrue(self.agent(2, "codex"))

    def test_ordinary_python_worker_is_not_agent(self):
        self.assertFalse(self.agent(2, "python3"))

    def test_background_codex_does_not_make_shell_a_recipient(self):
        self.assertFalse(self.agent(1, "codex"))

    def test_browser_node_helper_is_not_an_agent(self):
        with patch.object(Path, "read_bytes", return_value=b"node\0/code-server/out/server-cli.js\0"):
            self.assertFalse(self.agent(2, "node"))

    def test_node_agent_entrypoint_under_wrapper_is_recognized(self):
        with patch.object(Path, "read_bytes", return_value=b"node\0/bin/claude\0"):
            self.assertTrue(self.agent(2, "node"))

    def test_hook_stamps_bound_session_view_and_leaves_server_alone(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cd = root / ".conductor"
            (cd / "bindings").mkdir(parents=True)
            (cd / "branches/CD-205").mkdir(parents=True)
            (cd / "branches/CD-205/brief.md").write_text("Correct branch context")
            (cd / "registry.json").write_text(json.dumps({
                "master": {"session_id": "master"},
                "branches": {"CD-205": {"status": "active"}}}))
            (cd / "bindings" / f"{SID}.json").write_text(json.dumps({
                "role": "branch", "branch_id": "CD-205", "session_id": SID}))
            (root / "tmux").write_text(
                "#!/usr/bin/env python3\nimport os,sys,json\n"
                "args=sys.argv[1:]\n"
                "with open(os.environ['MOCK_LOG'],'a') as f: f.write(json.dumps(args)+'\\n')\n"
                "if args[0]=='list-panes': print(os.environ['MOCK_PANES'])\n"
                "elif args[0]=='show-options':\n"
                " print('CD-199' if '@cd_branch' in args else '')\n")
            (root / "tmux").chmod(0o755)
            env = dict(os.environ, TMUX="fake", TMUX_PANE="%68", CD_BRANCH="", CD_ROLE="",
                       PATH=str(root) + os.pathsep + os.environ["PATH"],
                       MOCK_LOG=str(root / "calls"),
                       MOCK_PANES=f"%68|999||CD-199\n%91|998||Task | streaming | {SID}")
            hook = Path(__file__).resolve().parents[1] / "codex/session-start.sh"
            result = subprocess.run(["bash", str(hook)], cwd=root, env=env,
                                    input=json.dumps({"session_id": SID, "cwd": str(root),
                                                      "source": "startup"}),
                                    text=True, capture_output=True, check=True)
            self.assertIn("Correct branch context", result.stdout)
            calls = [json.loads(line) for line in (root / "calls").read_text().splitlines()]
            writes = [args for args in calls if args[0] in {"set", "set-option", "select-pane"}]
            self.assertTrue(writes)
            self.assertTrue(all("%91" in args for args in writes), writes)

            # A fresh thread in that same UI gets no branch identity and clears
            # only its own stale terminal stamp, never the server's pane.
            (cd / "bindings" / f"{SID}.json").unlink()
            (root / "calls").write_text("")
            result = subprocess.run(["bash", str(hook)], cwd=root, env=env,
                                    input=json.dumps({"session_id": SID, "cwd": str(root),
                                                      "source": "startup"}),
                                    text=True, capture_output=True, check=True)
            self.assertEqual(result.stdout, "")
            self.assertFalse((cd / "bindings" / f"{SID}.json").exists())
            calls = [json.loads(line) for line in (root / "calls").read_text().splitlines()]
            clears = [args for args in calls if args[0] == "set-option"]
            self.assertEqual(len(clears), 4)
            self.assertTrue(all("%91" in args for args in clears), clears)


if __name__ == "__main__":
    unittest.main()
