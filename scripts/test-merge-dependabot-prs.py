#!/usr/bin/env python3
"""Unit tests for scripts/merge-dependabot-prs.py.

Run directly (`python3 scripts/test-merge-dependabot-prs.py`); CI runs it beside the other script
tests. Stdlib only, no network. The script's filename has hyphens, so it is loaded by path.
"""
import contextlib
import importlib.util
import io
import sys

sys.dont_write_bytecode = True  # keep scripts/__pycache__ out of the worktree
import unittest
import unittest.mock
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


def check(name="CI required checks", conclusion="success", status="completed", at="2026-12-28T04:00:00Z", head=True):
    return {"name": name, "status": status, "conclusion": conclusion, "started_at": at, "head": head,
            "html_url": "https://checks"}


SCAN = check("CodeQL", "neutral")


MANIFEST_COMMIT = commit("github-actions[bot]", False, "build(deps): regenerate", [
    "Resources/Attributions/website-template.json", "scripts/attributions-overrides.json"])


class AssessTests(unittest.TestCase):
    def assess(self, commits=None, files=("JS/x/package-lock.json",), checks=None, majors=False, **pr):
        facts = {"number": 1, "title": "Bump the x group", "draft": False, "labels": [],
                 "mergeable": True, **pr}
        return mdp.assess(facts, commits or [commit()], files, [check(), SCAN] if checks is None else checks, NOW, majors)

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
        self.expect("merge", "ready", checks=[check(), old_red, SCAN])
        self.expect("person", "failed", checks=[old_red])
        self.expect("person", "failed", checks=[check(conclusion="cancelled")])
        self.expect("wait", "not complete", checks=[old_red, check(conclusion=None, status="in_progress"), SCAN])
        self.expect("wait", "not complete", checks=[])
        self.expect("wait", "not complete", checks=[check("Windows")])

    def test_the_code_scan_must_be_complete_and_clean(self):
        self.expect("wait", "not complete", checks=[check()])
        self.expect("wait", "not complete", checks=[check(), check("CodeQL", None, "in_progress")])
        for conclusion in ("failure", "cancelled", "action_required"):
            self.expect("person", "code scan", checks=[check(), check("CodeQL", conclusion)])
        self.expect("merge", "ready", checks=[check(), check("CodeQL", "success")])

    def test_a_red_check_that_is_not_required_needs_a_person(self):
        windows = "Windows (portable SwiftPM targets)"
        self.expect("person", windows, checks=[check(), SCAN, check(windows, "failure")])
        self.expect("wait", "not complete", checks=[check(), SCAN, check(windows, None, "in_progress")])
        self.expect("merge", "ready", checks=[check(), SCAN, check(mdp.IGNORED_CHECK, "failure")])

    def test_checks_of_dependabots_commit_count_after_regenerated_manifests(self):
        early = "2026-12-28T01:00:00Z"
        scan = check("CodeQL", "neutral", at=early, head=False)
        commits = [commit(), MANIFEST_COMMIT]
        self.expect("merge", "ready", commits=commits, checks=[
            check(), check("build-test"), scan, check(conclusion="failure", at=early, head=False),
            check("build-test", "failure", at=early, head=False)])
        self.expect("person", "Windows", commits=commits,
                    checks=[check(), scan, check("Windows", "failure", at=early, head=False)])
        # Windows runs again after the manifests, which its tests read: the later result counts.
        self.expect("merge", "ready", commits=commits,
                    checks=[check(), scan, check("Windows", "failure", at=early, head=False), check("Windows")])
        # The required check counts on the newest commit only.
        self.expect("wait", "not complete", commits=commits, checks=[scan, check(head=False)])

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


class NightTests(unittest.TestCase):
    """main() against a GitHub that only records what it is asked to do."""

    def night(self, broken=(), runs=None, refuse=False, count=2, manifests=False, result="success",
              auto_merged=False):
        repo = {"id": 1}
        prs = {n: {"number": n, "title": "Bump", "draft": False, "labels": [], "mergeable": True,
                   "user": {"login": "dependabot[bot]"}, "head": {"sha": f"head{n}", "repo": repo},
                   "base": {"repo": repo}} for n in range(1, count + 1)}
        runs = runs or [{"event": "push", "status": "completed", "conclusion": "success",
                         "head_sha": "tip", "html_url": "https://run"}]
        writes = []

        def api(path, *args):
            path = path.removeprefix("repos/o/r/")
            if args:
                writes.append((path, args))
                if auto_merged and path.startswith("statuses/"):
                    prs[1]["merged"] = True
                if refuse and path.endswith("/merge"):
                    raise mdp.APIError("A conversation must be resolved.")
                return {}
            path = path.split("?")[0]
            number = int(path.split("/")[1]) if path.startswith("pulls/") else None
            if number in broken:
                raise mdp.APIError("Server Error")
            if path == "commits/main":
                return {"sha": "tip"}
            if path.endswith("/runs"):
                return {"workflow_runs": runs}
            if path == "pulls":
                return list(prs.values())
            if path.endswith("/commits"):
                def made(sha, author):
                    return {"sha": sha, "author": {"login": author}, "commit": {
                        "verification": {"verified": author == "dependabot[bot]"}, "message": message("patch"),
                        "committer": {"date": datetime.now(timezone.utc).isoformat()}}}
                if manifests:
                    return [made(f"own{number}", "dependabot[bot]"), made(f"head{number}", "github-actions[bot]")]
                return [made(f"head{number}", "dependabot[bot]")]
            if path.startswith("commits/head") and manifests and not path.endswith("/check-runs"):
                return {"files": [{"filename": "Resources/Attributions/website-template.json"}]}
            if path.endswith("/files"):
                return [{"filename": "package-lock.json"}]
            if path.endswith("/check-runs"):
                return {"check_runs": [check(conclusion=result if "head" in path else "failure"), SCAN]}
            if path in ("dependabot/alerts", "code-scanning/alerts", "issues"):
                return []
            return prs[number] if number else {}

        with unittest.mock.patch.object(mdp, "api", api), unittest.mock.patch.object(sys, "argv", ["x", "o/r"]), \
                contextlib.redirect_stdout(io.StringIO()):
            try:
                mdp.main()
                code = 0
            except SystemExit as stop:
                code = stop.code
        return code, writes

    def paths(self, writes):
        return [path for path, _ in writes]

    def dispatched_base(self, writes):
        return [args[-1] for path, args in writes if path.endswith("/dispatches")]

    def test_merges_all_and_starts_one_ci_run(self):
        code, writes = self.night()
        self.assertEqual(self.paths(writes), ["pulls/1/merge", "pulls/2/merge", "actions/workflows/ci.yml/dispatches"])
        self.assertIn("sha=head1", writes[0][1])
        self.assertEqual((code, self.dispatched_base(writes)), (0, ["inputs[base]=tip"]))

    def test_an_unreadable_pr_stops_neither_the_others_nor_ci(self):
        code, writes = self.night(broken=[2], count=3)
        self.assertEqual(self.paths(writes), [
            "pulls/1/merge", "pulls/3/merge", "actions/workflows/ci.yml/dispatches", "issues"])
        self.assertEqual(code, 1)

    def test_a_refused_merge_is_listed(self):
        _, writes = self.night(refuse=True, count=1)
        self.assertEqual(self.paths(writes), ["pulls/1/merge", "issues"])
        self.assertIn("A conversation must be resolved", str(writes[1]))

    def test_reports_ci_after_regenerated_manifests_and_then_merges(self):
        code, writes = self.night(count=1, manifests=True)
        self.assertEqual(self.paths(writes), [
            "statuses/head1", "pulls/1/merge", "actions/workflows/ci.yml/dispatches"])
        self.assertIn("context=CI required checks", writes[0][1])
        self.assertIn("state=success", writes[0][1])
        self.assertIn("target_url=https://checks", writes[0][1])
        self.assertEqual(code, 0)

    def test_reports_nothing_that_did_not_pass(self):
        for result in ("failure", "cancelled", "action_required"):
            self.assertEqual(self.paths(self.night(count=1, manifests=True, result=result)[1]), ["issues"])
        red = {"event": "push", "status": "completed", "conclusion": "failure", "head_sha": "tip", "html_url": "https://red"}
        self.assertEqual(self.paths(self.night(runs=[red], count=1, manifests=True)[1]), ["issues"])

    def test_a_pr_that_auto_merge_took_first_is_not_listed(self):
        _, writes = self.night(refuse=True, auto_merged=True, count=1, manifests=True)
        self.assertEqual(self.paths(writes), ["statuses/head1", "pulls/1/merge"])
        _, writes = self.night(refuse=True, count=1, manifests=True)
        self.assertEqual(self.paths(writes), ["statuses/head1", "pulls/1/merge", "issues"])

    def test_main_is_compared_with_its_last_green_run(self):
        run = {"event": "push", "status": "completed", "html_url": "https://run"}
        runs = [{**run, "conclusion": "cancelled", "head_sha": "tip"},
                {**run, "conclusion": "success", "head_sha": "green"}]
        self.assertEqual(self.dispatched_base(self.night(runs=runs)[1]), ["inputs[base]=green"])
        # Also with nothing to merge: an earlier night could not start CI for the tip.
        self.assertEqual(self.dispatched_base(self.night(runs=runs, count=0)[1]), ["inputs[base]=green"])
        self.assertEqual(self.night(count=0)[1], [])

    def test_a_red_main_stops_the_merges_but_a_forks_main_does_not(self):
        red = {"event": "push", "status": "completed", "conclusion": "failure", "head_sha": "tip", "html_url": "https://red"}
        green = {**red, "conclusion": "success", "html_url": "https://run"}
        _, writes = self.night(runs=[red])
        self.assertEqual(self.paths(writes), ["issues"])
        self.assertIn("https://red", str(writes))
        self.assertIn("pulls/1/merge", self.paths(self.night(runs=[{**red, "event": "pull_request"}, green])[1]))
        self.assertEqual(self.paths(self.night(runs=[{**green, "event": "pull_request"}, red])[1]), ["issues"])


if __name__ == "__main__":
    unittest.main()
