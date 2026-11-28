#!/usr/bin/env python3
"""Reopened branches preserve prior immutable merge archives, including on retry."""
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location(
    "registry", Path(__file__).resolve().parents[1] / "claude-code/scripts/registry.py")
registry = importlib.util.module_from_spec(spec)
spec.loader.exec_module(registry)


class ReopenedMergeTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.cd = Path(self.temp.name) / ".conductor"
        self.branch = "CD-007"
        self.work = self.cd / "branches" / self.branch
        self.work.mkdir(parents=True)
        self.state = self.cd / "registry.json"
        self.state.write_text(json.dumps({
            "master": {"current_wave": 1}, "waves": [],
            "branches": {self.branch: {"title": "test", "status": "report_ready",
                                      "execution_wave": 1, "depends_on": []}}}))
        self.record = self.work / "merge-record.md"
        self.original = self.cd / "snapshots/merges/CD-007.md"
        self.prepare("first")
        self.assertEqual(self.finish(), 0)
        self.original_bytes = self.original.read_bytes()

    def prepare(self, label):
        self.report = f"# Completion report\n{label}\n".encode()
        (self.work / "completion-report.md").write_bytes(self.report)
        self.digest = hashlib.sha256(self.report).hexdigest()
        self.assertEqual(registry.begin_merge(str(self.cd), self.branch), 0)
        self.assertEqual(registry.approve_merge(str(self.cd), self.branch, self.digest), 0)
        self.record.write_text(
            f"# Merge Record: {self.branch}\n"
            f"- completion_report: .conductor/branches/{self.branch}/completion-report.md\n"
            f"- completion_report_sha256: {self.digest}\n- verifier: APPROVE\n"
            "## Summary\nDone.\n## Proposed Global Decisions\n- none\n"
            "## Candidate invariant dispositions\n- none\n## Snapshot delta\n- none\n")

    def finish(self):
        return registry.finalize_merge(str(self.cd), self.branch, str(self.record))

    def reopen(self, history=True):
        reg = json.loads(self.state.read_text())
        branch = reg["branches"][self.branch]
        previous = self.cd / branch.get("merge_archive_path", "snapshots/merges/CD-007.md")
        branch["status"] = "report_ready"
        if history:
            branch.setdefault("reopen_history", []).append({
                "previous_status": "merged",
                "sha256": {"immutable_merge_archive": hashlib.sha256(previous.read_bytes()).hexdigest()}})
        self.state.write_text(json.dumps(reg))

    def assert_pending(self):
        self.assertEqual(json.loads(self.state.read_text())["branches"][self.branch]["status"],
                         "merge_pending")
        self.assertEqual((self.cd / ".merge-lock").read_text().strip(), self.branch)
        self.assertEqual(self.original.read_bytes(), self.original_bytes)

    def test_second_and_third_round_keep_every_previous_archive_and_allow_exact_replay(self):
        archives = {self.original: self.original_bytes}
        for label in ("second", "third"):
            self.reopen()
            self.prepare(label)
            self.assertEqual(self.finish(), 0)
            path = self.cd / "snapshots/merges/CD-007" / f"{self.digest}.md"
            self.assertEqual(path.read_bytes(), self.record.read_bytes())
            branch = json.loads(self.state.read_text())["branches"][self.branch]
            self.assertEqual(self.cd / branch["merge_archive_path"], path)
            self.assertEqual(self.finish(), 0)
            for previous, data in archives.items():
                self.assertEqual(previous.read_bytes(), data)
            archives[path] = path.read_bytes()
        self.record.write_text(self.record.read_text() + "\nchanged\n")
        self.assertEqual(self.finish(), 1)
        for previous, data in archives.items():
            self.assertEqual(previous.read_bytes(), data)

    def test_archive_then_registry_failure_is_retryable(self):
        self.reopen()
        self.prepare("second")
        with patch.object(registry, "write_atomic", side_effect=OSError("injected")):
            self.assertEqual(self.finish(), 1)
        self.assert_pending()
        path = self.cd / "snapshots/merges/CD-007" / f"{self.digest}.md"
        self.assertEqual(path.read_bytes(), self.record.read_bytes())
        self.assertEqual(self.finish(), 0)

    def test_collision_without_reopen_evidence_stays_blocked(self):
        self.reopen(history=False)
        self.prepare("unauthorized replacement")
        self.assertEqual(self.finish(), 1)
        self.assert_pending()

    def test_mismatched_previous_archive_evidence_stays_blocked(self):
        self.reopen()
        reg = json.loads(self.state.read_text())
        reg["branches"][self.branch]["reopen_history"][-1]["sha256"]["immutable_merge_archive"] = "0" * 64
        self.state.write_text(json.dumps(reg))
        self.prepare("second")
        self.assertEqual(self.finish(), 1)
        self.assert_pending()

    def test_cannot_replace_existing_new_round_archive(self):
        self.reopen()
        self.prepare("second")
        path = self.cd / "snapshots/merges/CD-007" / f"{self.digest}.md"
        path.parent.mkdir(parents=True)
        path.write_bytes(b"prior different content")
        self.assertEqual(self.finish(), 1)
        self.assertEqual(path.read_bytes(), b"prior different content")
        self.assert_pending()

    def test_invalid_archive_path_or_reopen_digests_stays_blocked(self):
        for field, value in (("merge_archive_path", "../outside.md"),
                             ("bad_digests", ["not-a-dictionary"])):
            with self.subTest(field=field):
                self.reopen()
                reg = json.loads(self.state.read_text())
                branch = reg["branches"][self.branch]
                if field == "bad_digests":
                    branch["reopen_history"][-1]["sha256"] = value
                else:
                    branch[field] = value
                self.state.write_text(json.dumps(reg))
                self.prepare("second")
                self.assertEqual(self.finish(), 1)
                self.assert_pending()
                # Restore the fixture before checking the other invalid field.
                registry.abort_merge(str(self.cd), self.branch)
                reg = json.loads(self.state.read_text())
                reg["branches"][self.branch].update(
                    status="merged", merge_archive_path="snapshots/merges/CD-007.md",
                    reopen_history=[])
                self.state.write_text(json.dumps(reg))

    def test_missing_previous_archive_cannot_start_new_history(self):
        self.reopen()
        self.prepare("second")
        self.original.rename(self.original.with_suffix(".saved"))
        self.assertEqual(self.finish(), 1)
        self.assertFalse(self.original.exists())
        self.assertEqual(json.loads(self.state.read_text())["branches"][self.branch]["status"],
                         "merge_pending")


if __name__ == "__main__":
    unittest.main()
