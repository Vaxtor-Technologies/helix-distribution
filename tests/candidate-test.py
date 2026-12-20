#!/usr/bin/env python3
"""Verify that the stable channel cannot bypass candidate certification."""

import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "release_build"))
import candidate


class PromotionTests(unittest.TestCase):
    tag = "v0.0.10"
    previous = "v0.0.9"
    commit = "a" * 40
    workflow_run = {"id": 42, "run_attempt": 2, "event": "push", "conclusion": "success",
                    "head_branch": tag, "head_sha": commit}

    def setUp(self):
        hashes = {name: "b" * 64 for name in candidate.assets(self.tag)}
        self.proof = {"tag": self.tag, "previous": self.previous, "commit": self.commit,
                      "run": 42, "gitlab_pipeline": 123, "e2e_revision": "c" * 40, "assets": hashes}
        self.release = {"assets": [{"name": name, "digest": f"sha256:{digest}", "state": "uploaded"}
                                   for name, digest in hashes.items()]}

    def certify(self, *, run=None, current=None, artifact=True):
        def command(*args):
            if args[1] == "api":
                return json.dumps([{"workflow_runs": [run or self.workflow_run]}])
            self.assertEqual(args[:4], ("gh", "run", "download", "42"))
            self.assertEqual(args[-3:-1], ("release-certification-2", "--dir"))
            if artifact:
                (Path(args[-1]) / "release-certification.json").write_text(json.dumps(self.proof))

        with patch.object(candidate, "revision", return_value=self.commit), \
                patch.object(candidate, "stable_version", return_value=current or self.previous), \
                patch.object(candidate, "command", side_effect=command):
            candidate.certify_promotion("org/distribution", self.tag, self.release,
                                        "https://example.test/stable.json")

    def test_exact_published_bytes_can_advance_stable(self):
        self.certify()
        self.certify(current=self.tag)  # A retry cannot move stable backwards.

    def test_editing_release_does_not_replace_certification(self):
        with self.assertRaises(ValueError):
            self.certify(artifact=False)
        with self.assertRaises(ValueError):
            self.certify(run=dict(self.workflow_run, conclusion="failure"))
        with self.assertRaises(ValueError):
            self.certify(run=dict(self.workflow_run, head_branch="v0.0.11"))

    def test_replaced_asset_or_changed_baseline_blocks(self):
        with self.assertRaises(ValueError):
            self.certify(current="v0.0.8")
        self.release["assets"][0]["digest"] = "sha256:" + "d" * 64
        with self.assertRaises(ValueError):
            self.certify()


class RestorePrereleaseTests(unittest.TestCase):
    repo = "org/distribution"
    tag = "v0.0.10"
    release_id = "42"
    edited_at = "2026-12-18T12:00:00Z"
    channel = "https://example.test/stable.json"

    def setUp(self):
        self.release = {"id": 42, "tag_name": self.tag, "draft": False,
                        "prerelease": False, "updated_at": self.edited_at}
        self.writes = []

    def restore(self, *, current="v0.0.9", read_error=None):
        def command(*args):
            if args[2] == "--method":
                self.writes.append(args)
                return ""
            self.assertEqual(args, ("gh", "api", f"repos/{self.repo}/releases/{self.release_id}"))
            return json.dumps(self.release)

        with patch.object(candidate, "command", side_effect=command), \
                patch.object(candidate, "stable_version", return_value=current, side_effect=read_error):
            candidate.restore_prerelease(self.repo, self.tag, self.release_id, self.edited_at, self.channel)

    def test_only_the_rejected_release_is_marked_prerelease(self):
        self.restore()
        self.assertEqual(self.writes, [
            ("gh", "api", "--method", "PATCH", f"repos/{self.repo}/releases/42",
             "-F", "prerelease=true", "-f", "make_latest=false", "--silent")
        ])

    def test_stable_at_or_beyond_the_candidate_is_left_alone(self):
        for current in (self.tag, "v0.0.11"):
            with self.subTest(current=current), self.assertRaises(ValueError):
                self.restore(current=current)
        self.assertEqual(self.writes, [])

    def test_unknown_channel_or_later_release_edit_does_not_write(self):
        with self.assertRaises(ValueError):
            self.restore(read_error=ValueError("Unknown stable version"))
        self.release["updated_at"] = "2026-12-18T12:01:00Z"
        with self.assertRaises(ValueError):
            self.restore()
        self.assertEqual(self.writes, [])

    def test_already_prerelease_is_a_no_op(self):
        self.release["prerelease"] = True
        self.restore()
        self.assertEqual(self.writes, [])


if __name__ == "__main__":
    unittest.main()
