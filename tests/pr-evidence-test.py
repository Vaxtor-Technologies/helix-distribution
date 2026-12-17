#!/usr/bin/env python3
"""Check that the tag gate rejects missing or mismatched PR results."""

import importlib.util
import json
from pathlib import Path
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("evidence", Path(__file__).with_name("pr-evidence.py"))
evidence = importlib.util.module_from_spec(spec)
spec.loader.exec_module(evidence)


class ReleaseGateTests(unittest.TestCase):
    repo = "org/distribution"
    pr = {"number": 7, "merged_at": "2026-01-01", "merge_commit_sha": "merged",
          "head": {"sha": "pr-head"}, "base": {"ref": "main", "repo": {"full_name": repo}}}
    successful_run = {"id": 42, "run_attempt": 2, "event": "pull_request",
                      "conclusion": "success", "head_sha": "pr-head"}

    def verify_with(self, report, *, expired=False, run=None):
        def command(*args):
            if args[:2] == ("git", "rev-parse"):
                return "tree" if args[-1] == "HEAD^{tree}" else "merged"
            self.assertEqual(args[:4], ("gh", "run", "download", "42"))
            self.assertEqual(args[-3:-1], ("helix-pr-evidence-2", "--dir"))
            (Path(args[-1]) / "pr-evidence.json").write_text(json.dumps(report))

        pages = [[[self.pr]], [{"workflow_runs": [run or self.successful_run]}],
                 [{"artifacts": [{"name": "helix-pr-evidence-2", "expired": expired}]}]]
        with patch.object(evidence, "command", side_effect=command), \
                patch.object(evidence.subprocess, "run"), patch.object(evidence, "api", side_effect=pages):
            evidence.verify(self.repo, "main")

    def test_merge_tree_can_reuse_pr_results(self):
        self.verify_with(evidence.report(self.repo, 7, "pr-head", "tree", 42, 2))

    def test_changed_tree_fails(self):
        with self.assertRaises(ValueError):
            self.verify_with(evidence.report(self.repo, 7, "pr-head", "different-tree", 42, 2))

    def test_incomplete_or_expired_report_fails(self):
        report = evidence.report(self.repo, 7, "pr-head", "tree", 42, 2)
        with self.assertRaises(ValueError):
            self.verify_with(dict(report, groups={"package": "passed"}))
        with self.assertRaises(ValueError):
            self.verify_with(report, expired=True)

    def test_failed_or_non_pr_run_fails(self):
        report = evidence.report(self.repo, 7, "pr-head", "tree", 42, 2)
        for run in (dict(self.successful_run, conclusion="failure"), dict(self.successful_run, event="push")):
            with self.subTest(run=run), self.assertRaises(ValueError):
                self.verify_with(report, run=run)


if __name__ == "__main__":
    unittest.main()
