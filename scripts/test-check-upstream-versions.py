#!/usr/bin/env python3
"""Unit tests for scripts/check-upstream-versions.py (#2383).

Run directly (`python3 scripts/test-check-upstream-versions.py`); CI runs it beside the other
script tests. Stdlib only, no network. The script's filename has hyphens, so it is loaded by path.
"""
import importlib.util
import sys

sys.dont_write_bytecode = True  # keep scripts/__pycache__ out of the worktree
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("cuv", HERE / "check-upstream-versions.py")
cuv = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cuv)

LS_REMOTE = """\
aaa\trefs/tags/v1.9.6
bbb\trefs/tags/v1.9.7
ccc\trefs/tags/v1.10.0-rc1
ddd\trefs/tags/v1.9.10
eee\trefs/tags/v1.9.10^{}
fff\trefs/tags/libgit2-0.99
"""


class TagTests(unittest.TestCase):
    def test_peeled_sha_wins_for_annotated_tags(self):
        tags = cuv.parse_ls_remote_tags(LS_REMOTE)
        self.assertEqual(tags["v1.9.10"], "eee")
        self.assertEqual(tags["v1.9.7"], "bbb")

    def test_latest_is_the_highest_stable_tag_numerically(self):
        tags = cuv.parse_ls_remote_tags(LS_REMOTE)
        self.assertEqual(cuv.latest_stable_tag(tags), "v1.9.10")  # not 1.9.7 (string order), not the rc
        self.assertEqual(cuv.latest_stable_tag({"157.0.0": "a", "158.0.0": "b", "99.0.0": "c"}), "158.0.0")
        self.assertIsNone(cuv.latest_stable_tag({"nightly": "a"}))

    def test_tag_for_commit(self):
        tags = cuv.parse_ls_remote_tags(LS_REMOTE)
        self.assertEqual(cuv.tag_for_commit(tags, "bbb"), "v1.9.7")
        self.assertEqual(cuv.tag_for_commit(tags, "eee"), "v1.9.10")
        self.assertIsNone(cuv.tag_for_commit(tags, "zzz"))


class PinTests(unittest.TestCase):
    def test_pinned_revision_matches_location_forms(self):
        resolved = {"pins": [
            {"location": "https://github.com/Anglesite/SwiftGit2.git", "state": {"revision": "r1"}},
            {"location": "https://github.com/stasel/WebRTC", "state": {"revision": "r2", "version": "158.0.0"}},
        ]}
        self.assertEqual(cuv.pinned_revision(resolved, "github.com/Anglesite/SwiftGit2"), "r1")
        self.assertEqual(cuv.pinned_revision(resolved, "github.com/stasel/WebRTC"), "r2")
        self.assertIsNone(cuv.pinned_revision(resolved, "github.com/x/y"))


class CompareTests(unittest.TestCase):
    def test_behind_only_when_latest_is_newer(self):
        self.assertTrue(cuv.compare("libgit2", "v1.9.7", "v1.9.8")["behind"])
        self.assertFalse(cuv.compare("libgit2", "v1.9.7", "v1.9.7")["behind"])
        self.assertTrue(cuv.compare("libwebrtc", "158.0.0", "159.0.0")["behind"])
        self.assertFalse(cuv.compare("libwebrtc", "158.0.0", None)["behind"])

    def test_chrome_milestone(self):
        self.assertEqual(cuv.chrome_milestone_from_dash(b'[{"channel":"Stable","milestone":159}]'), 159)
        self.assertIsNone(cuv.chrome_milestone_from_dash(b"[]"))

    def test_report_marks_behind_and_errors(self):
        out = cuv.report([dict(cuv.compare("libgit2", "v1.9.7", "v1.9.8"), releases="u")], ["libwebrtc: boom"])
        self.assertIn("**behind**", out)
        self.assertIn("Lookup failed: libwebrtc: boom", out)


if __name__ == "__main__":
    unittest.main()
