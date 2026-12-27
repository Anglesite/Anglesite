#!/usr/bin/env python3
"""Unit tests for scripts/merge-dependabot-prs.py.

Run directly (`python3 scripts/test-merge-dependabot-prs.py`); CI runs it beside the other script
tests. Stdlib only, no network. The script's filename has hyphens, so it is loaded by path.
"""
import importlib.util
import sys

sys.dont_write_bytecode = True  # keep scripts/__pycache__ out of the worktree
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("mdp", HERE / "merge-dependabot-prs.py")
mdp = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(mdp)

NOW = datetime(2026, 12, 28, 8, 23, tzinfo=timezone.utc)


def message(*kinds):
    return "Bump\n\n---\nupdated-dependencies:\n" + "".join(
        f'- dependency-name: "@scope/p{i}"\n  dependency-version: 1.2.3\n'
        + (f"  update-type: version-update:semver-{kind}\n" if kind else "")
        for i, kind in enumerate(kinds)) + "...\n"


def commit(author="dependabot[bot]", verified=True, text=None, files=(), hours=5):
    return {"author": author, "verified": verified, "message": text or message("patch", "minor"),
            "files": list(files), "date": (NOW - timedelta(hours=hours)).isoformat()}


def check(name="CI required checks", conclusion="success", status="completed", at="2026-12-28T04:00:00Z"):
    return {"name": name, "status": status, "conclusion": conclusion, "started_at": at}


MANIFEST_COMMIT = commit("github-actions[bot]", False, "build(deps): regenerate", [
    "Resources/Attributions/website-template.json", "scripts/attributions-overrides.json"])


class AssessTests(unittest.TestCase):
    def assess(self, commits=None, files=("JS/x/package-lock.json",), checks=None, majors=False, **pr):
        facts = {"number": 1, "title": "Bump the x group", "draft": False, "labels": [],
                 "mergeable": True, **pr}
        return mdp.assess(facts, commits or [commit()], files, [check()] if checks is None else checks, NOW, majors)

    def expect(self, verdict, words, **case):
        got = self.assess(**case)
        self.assertEqual(got[0], verdict, got)
        self.assertIn(words, got[1])

    def test_merges_a_small_update_with_passed_checks(self):
        self.expect("merge", "ready")
        self.expect("merge", "ready", commits=[commit(), MANIFEST_COMMIT])

    def test_only_dependabots_own_commits(self):
        self.expect("person", "not from Dependabot", commits=[commit(), commit("someone")])
        self.expect("person", "not from Dependabot", commits=[commit(verified=False)])
        self.expect("person", "not from Dependabot", commits=[commit(None)])
        for path in ("Package.swift", "scripts/attributions-overrides.json.sh", "Resources/Attributions/../x.json"):
            self.expect("person", "not from Dependabot",
                        commits=[commit(), commit("github-actions[bot]", False, files=[path])])

    def test_a_major_version_waits_for_the_owner(self):
        major = [commit(text=message("patch", "major"))]
        self.expect("person", "major", commits=major)
        self.expect("merge", "ready", commits=major, majors=True)

    def test_an_update_without_a_size_goes_by_the_title(self):
        security = [commit(text=message(None))]
        self.expect("merge", "ready", commits=security, title="Bump a from 2.18.1 to 2.19.0 in /x")
        self.expect("person", "major", commits=security, title="Bump a from 2.18.1 to 3.0.0 in /x")
        self.expect("person", "how large", commits=security, title="Bump a and b")
        self.expect("person", "how large", commits=[commit(text=message("patch", None))],
                    title="Bump a from 2.18.1 to 2.19.0")

    def test_a_workflow_change_waits_for_a_person(self):
        self.expect("person", "workflow file", files=[".github/workflows/ci.yml"])

    def test_draft_and_label_hold_a_pr(self):
        self.expect("person", "draft", draft=True)
        self.expect("person", "label", labels=["🚫 Blocked"])

    def test_a_conflict(self):
        self.expect("wait", "conflict", mergeable=False)
        self.expect("person", "@dependabot recreate", mergeable=False, commits=[commit(), MANIFEST_COMMIT])
        self.expect("wait", "has not said", mergeable=None)

    def test_the_newest_result_of_the_required_check_decides(self):
        old_red = check(conclusion="failure", at="2026-12-28T01:00:00Z")
        self.expect("merge", "ready", checks=[check(), old_red])
        self.expect("person", "failed", checks=[old_red])
        self.expect("person", "failed", checks=[check(conclusion="cancelled")])
        self.expect("wait", "not complete", checks=[old_red, check(conclusion=None, status="in_progress")])
        self.expect("wait", "not complete", checks=[])
        self.expect("wait", "not complete", checks=[check("Windows")])

    def test_a_new_code_scan_finding_stops_the_merge(self):
        self.expect("person", "code scan", checks=[check(), check("CodeQL", "failure")])
        self.expect("merge", "ready", checks=[check(), check("CodeQL", "neutral")])

    def test_a_long_wait_needs_a_person(self):
        self.expect("person", "more than 2 days", checks=[], commits=[commit(hours=49)])


class IssueTests(unittest.TestCase):
    NONE = [("Dependabot alerts", "https://example.com/a", 0), ("Code scanning", "https://example.com/b", 0)]

    def test_no_issue_when_nothing_is_left(self):
        self.assertIsNone(mdp.issue_body("o/r", [], self.NONE, None))

    def test_lists_prs_reports_and_a_red_main(self):
        self.assertIn("- #7: it is a draft.", mdp.issue_body("o/r", [(7, "it is a draft")], self.NONE, None))
        self.assertNotIn("example.com", mdp.issue_body("o/r", [(7, "it is a draft")], self.NONE, None))
        reports = [("Dependabot alerts", "https://example.com/a", 3), ("Code scanning", "https://example.com/b", None)]
        body = mdp.issue_body("o/r", [], reports, None)
        self.assertIn("(https://example.com/a): 3", body)
        self.assertIn("(https://example.com/b): could not be read", body)
        self.assertIn("https://run", mdp.issue_body("o/r", [], self.NONE, "https://run"))


if __name__ == "__main__":
    unittest.main()
