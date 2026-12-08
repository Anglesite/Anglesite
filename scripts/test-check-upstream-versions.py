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

    def test_reasons_and_title_for_a_newer_release(self):
        r = cuv.compare("libgit2", "v1.9.7", "v1.9.8")
        self.assertEqual(r["reasons"], ["upstream v1.9.8 is newer than the pinned v1.9.7"])
        self.assertEqual(cuv.issue_title(r), "Upstream: libgit2 v1.9.8 is available (pinned v1.9.7)")

    def test_webrtc_one_milestone_behind_chrome_is_within_limits(self):
        r = cuv.apply_chrome_lag(cuv.compare("libwebrtc", "158.0.0", "158.0.0"), 159)
        self.assertFalse(r["behind"])
        self.assertEqual(r["milestones_behind_chrome"], 1)

    def test_webrtc_two_milestones_behind_chrome_needs_action_without_a_newer_build(self):
        r = cuv.apply_chrome_lag(cuv.compare("libwebrtc", "158.0.0", "158.0.0"), 160)
        self.assertTrue(r["behind"])
        self.assertIn("trails Chrome stable M160 by 2 milestones (limit 1)", r["reasons"][0])
        self.assertEqual(cuv.issue_title(r), "Upstream: libwebrtc is 2 milestones behind Chrome stable (pinned 158.0.0)")

    def test_webrtc_newer_build_and_chrome_lag_both_reported(self):
        r = cuv.apply_chrome_lag(cuv.compare("libwebrtc", "157.0.0", "158.0.0"), 160)
        self.assertEqual(len(r["reasons"]), 2)
        self.assertEqual(cuv.issue_title(r), "Upstream: libwebrtc 158.0.0 is available (pinned 157.0.0)")

    def test_unknown_chrome_milestone_changes_nothing(self):
        r = cuv.apply_chrome_lag(cuv.compare("libwebrtc", "158.0.0", "158.0.0"), None)
        self.assertFalse(r["behind"])
        self.assertNotIn("milestones_behind_chrome", r)

    def test_chrome_milestone(self):
        self.assertEqual(cuv.chrome_milestone_from_dash(b'[{"channel":"Stable","milestone":159}]'), 159)
        self.assertIsNone(cuv.chrome_milestone_from_dash(b"[]"))

    def test_report_marks_behind_and_errors(self):
        out = cuv.report([dict(cuv.compare("libgit2", "v1.9.7", "v1.9.8"), releases="u")], ["libwebrtc: boom"])
        self.assertIn("**needs update**", out)
        self.assertIn("- libgit2: upstream v1.9.8 is newer", out)
        self.assertIn("Lookup failed: libwebrtc: boom", out)


class AdvisoryTests(unittest.TestCase):
    def test_advisory_fixed_by_latest_makes_a_security_update(self):
        r = cuv.apply_advisories(cuv.compare("libgit2", "v1.9.7", "v1.9.8"), ["CVE-2", "CVE-1"], [])
        self.assertTrue(r["behind"] and r["security"])
        self.assertEqual(r["advisories_fixed"], ["CVE-1", "CVE-2"])
        self.assertTrue(r["reasons"][0].startswith("v1.9.8 fixes CVE-1, CVE-2 (OSV)"))
        self.assertEqual(cuv.issue_title(r), "Upstream: libgit2 v1.9.8 fixes 2 security advisories (pinned v1.9.7)")

    def test_one_advisory_title_is_singular(self):
        r = cuv.apply_advisories(cuv.compare("libgit2", "v1.9.7", "v1.9.8"), ["CVE-1"], [])
        self.assertEqual(cuv.issue_title(r), "Upstream: libgit2 v1.9.8 fixes 1 security advisory (pinned v1.9.7)")

    def test_advisory_with_no_fix_is_reported_but_needs_no_update(self):
        r = cuv.apply_advisories(cuv.compare("libgit2", "v1.9.7", "v1.9.7"), ["CVE-1"], ["CVE-1"])
        self.assertFalse(r["behind"] or r["security"])
        self.assertEqual(r["advisories_unfixed"], ["CVE-1"])
        out = cuv.report([dict(r, releases="u")], [])
        self.assertIn("no release fixes them yet", out)
        self.assertIn("within limits", out)

    def test_newer_release_without_advisories_is_not_security(self):
        r = cuv.apply_advisories(cuv.compare("libgit2", "v1.9.7", "v1.9.8"), [], [])
        self.assertTrue(r["behind"])
        self.assertFalse(r["security"])
        self.assertEqual(cuv.issue_title(r), "Upstream: libgit2 v1.9.8 is available (pinned v1.9.7)")
        self.assertIn("OSV lists no advisory against libgit2 v1.9.7.", cuv.report([dict(r, releases="u")], []))


class WebRTCAdvisoryTests(unittest.TestCase):
    VULNS = [
        {"id": "DEBIAN-CVE-1", "details": "Use after free in WebRTC in Google Chrome prior to 157.0.1.2 allowed..."},
        {"id": "DEBIAN-CVE-2", "details": "Heap buffer overflow in WebRTC in Google Chrome on prior to 159.0.1.2 ..."},
        {"id": "DEBIAN-CVE-3", "details": "Use after free in WebRTC in Google Chrome on Android prior to 160.0.1.2"},
        {"id": "DEBIAN-CVE-4", "details": "Use after free in WebRTC in Google Chrome prior to 158.0.9.9"},
        {"id": "DEBIAN-CVE-5", "details": "Use after free in V8 in Google Chrome prior to 159.0.1.2"},
        {"id": "DEBIAN-CVE-6", "details": "Chromium: CVE-6 Use after free in WebRTC"},
    ]

    def test_fix_milestones_only_for_webrtc_with_a_version(self):
        self.assertEqual(cuv.webrtc_fix_milestones(self.VULNS),
                         {"CVE-1": 157, "CVE-2": 159, "CVE-3": 160, "CVE-4": 158})

    def test_fixes_sorted_by_pinned_and_latest_build(self):
        fixes = cuv.webrtc_fix_milestones(self.VULNS)
        r = cuv.apply_webrtc_advisories(cuv.compare("libwebrtc", "158.0.0", "159.0.0"), fixes)
        self.assertEqual(r["advisories_fixed"], ["CVE-2"])
        self.assertEqual(r["advisories_unfixed"], ["CVE-3"])
        self.assertEqual(r["advisories_same_milestone"], ["CVE-4"])
        self.assertTrue(r["security"])
        self.assertEqual(cuv.issue_title(r), "Upstream: libwebrtc 159.0.0 fixes 1 security advisory (pinned 158.0.0)")

    def test_current_pin_with_newer_chrome_fixes_is_reported_only(self):
        r = cuv.apply_webrtc_advisories(cuv.compare("libwebrtc", "158.0.0", "158.0.0"),
                                        cuv.webrtc_fix_milestones(self.VULNS))
        self.assertFalse(r["behind"] or r["security"])
        self.assertEqual(r["advisories_unfixed"], ["CVE-2", "CVE-3"])
        out = cuv.report([dict(r, releases="u")], [])
        self.assertIn("no release fixes them yet", out)
        self.assertIn("build may lack them", out)


class BranchCoverageTests(unittest.TestCase):
    def same_milestone(self):
        r = cuv.compare("libwebrtc", "158.0.0", "158.0.0")
        r["advisories_fixed"], r["advisories_unfixed"] = [], []
        r["advisories_same_milestone"] = ["CVE-4"]
        r["releases"] = "u"
        return r

    def test_build_after_the_last_branch_commit_covers_the_fixes(self):
        r = cuv.apply_branch_coverage(self.same_milestone(), "branch-heads/8127",
                                      "2026-11-04T10:00:00+00:00", "2026-11-19T00:40:27+01:00")
        self.assertEqual(r["advisories_same_milestone"], [])
        self.assertEqual(r["advisories_same_milestone_covered"], ["CVE-4"])
        out = cuv.report([r], [])
        self.assertIn("has every WebRTC fix of that milestone", out)
        self.assertNotIn("may lack them", out)
        self.assertNotIn("OSV lists no advisory", out)

    def test_build_before_the_last_branch_commit_may_lack_them(self):
        r = cuv.apply_branch_coverage(self.same_milestone(), "branch-heads/8127",
                                      "2026-11-20T10:00:00+00:00", "2026-11-19T00:40:27+01:00")
        self.assertEqual(r["advisories_same_milestone"], ["CVE-4"])
        out = cuv.report([r], [])
        self.assertIn("may lack them", out)
        self.assertIn("is not newer than the last commit on WebRTC branch-heads/8127 (2026-11-20)", out)

    def test_dates_compare_across_time_zones(self):
        r = cuv.apply_branch_coverage(self.same_milestone(), "b",
                                      "2026-11-19T00:00:00+00:00", "2026-11-19T00:40:27+01:00")
        self.assertEqual(r["advisories_same_milestone"], ["CVE-4"])  # 23:40 UTC the day before

    def test_failed_lookup_keeps_the_warning(self):
        r = self.same_milestone()
        r["branch_coverage_error"] = "boom"
        out = cuv.report([r], [])
        self.assertIn("may lack them", out)
        self.assertIn("Could not compare the build with its WebRTC branch: boom", out)

    def test_webrtc_branch_for_milestone(self):
        self.assertEqual(cuv.webrtc_branch_for_milestone(b'[{"mstone": 158, "webrtc_branch": "8127"}]'), "8127")
        self.assertIsNone(cuv.webrtc_branch_for_milestone(b"[]"))


if __name__ == "__main__":
    unittest.main()
