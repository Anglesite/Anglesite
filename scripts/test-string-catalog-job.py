#!/usr/bin/env python3
"""Tests for the two scripts of the nightly job that collects the app's texts:
scripts/sync-string-catalogs.sh (on the Mac) and scripts/open-string-catalog-pr.py.

Run directly (`python3 scripts/test-string-catalog-job.py`); CI runs it from
scripts/check-localization-catalog.test.sh. Stdlib, git and bash only. No network and no Xcode: a
small program stands in for `xcrun`, and a class for the GitHub API.
"""
import contextlib
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
import unittest.mock
from pathlib import Path

sys.dont_write_bytecode = True  # keep scripts/__pycache__ out of the worktree

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("job", HERE / "open-string-catalog-pr.py")
job = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(job)

MAC, PHONE = job.CATALOGS
GERMAN = {"localizations": {"de": {"stringUnit": {"state": "translated", "value": "Hallo"}}}}
ENGLISH = {"localizations": {"en": {"stringUnit": {"state": "new", "value": "%1$@ of %2$@"}}}}


def catalog(**strings):
    return {"sourceLanguage": "en", "strings": strings, "version": "1.0"}


def write(folder, path, content):
    file = Path(folder) / path
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text(content if isinstance(content, str) else job.xcode_json(content), encoding="utf-8")


def git(folder, *args):
    identity = ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false",
                "-c", "init.defaultBranch=main"]
    return subprocess.run(["git", "-C", folder, *identity, *args], check=True, capture_output=True, text=True).stdout.strip()


class CompareTests(unittest.TestCase):
    def test_new_and_old_texts(self):
        added, removed, wrong = job.compare(catalog(Hello=GERMAN, Old={}, Of=ENGLISH), catalog(Hello=GERMAN, New={}))
        self.assertEqual((added, removed, wrong), (["New"], ["Old", "Of"], []))

    def test_a_stale_text_keeps_its_translations(self):
        stale = {"extractionState": "stale", **GERMAN}
        self.assertEqual(job.compare(catalog(Hello=GERMAN), catalog(Hello=stale)), ([], [], []))

    def test_lost_or_changed_translations_are_wrong(self):
        changed = json.loads(json.dumps(GERMAN).replace("Hallo", "Tag"))
        for after in (catalog(), catalog(Hello={}), catalog(Hello=changed)):
            self.assertEqual(len(job.compare(catalog(Hello=GERMAN), after)[2]), 1, after)


class PutBackTests(unittest.TestCase):
    CODE = """
        // Text("Comment")
        #else
        Text("Only in a release")
        Text("\\(name) of “\\(list.joined(separator: ", "))”, 100%")
        let other = "With \\"quotes\\""
    """

    def test_texts_that_the_code_still_has_come_back_where_they_were(self):
        old = catalog(**{"First": {}, "Only in a release": GERMAN, "Comment": {}, "%@ of “%@”, 100%%": ENGLISH,
                         "Last": {}, 'With "quotes"': {}, "Gone": {}})
        new = catalog(**{"First": {}, "New": {}, "Last": {}})
        with tempfile.TemporaryDirectory() as folder:
            write(folder, "Sources/App/Views/Home.swift", self.CODE)
            job.put_back(old, new, job.app_code(Path(folder, "Sources/App/Localizable.xcstrings")))
        self.assertEqual(list(new["strings"]), [
            "First", "Only in a release", "%@ of “%@”, 100%%", "New", "Last", 'With "quotes"'])
        self.assertEqual(new["strings"]["Only in a release"], GERMAN)

    def test_a_text_is_not_stale_when_the_code_has_it(self):
        stale = {"extractionState": "stale", **GERMAN}
        new = catalog(**{"Only in a release": stale, "Gone": stale})
        job.put_back(catalog(**{"Only in a release": GERMAN, "Gone": GERMAN}), new, self.CODE)
        self.assertEqual(new["strings"], {"Gone": stale, "Only in a release": GERMAN})

    def test_the_first_text_comes_back_first(self):
        new = catalog(Last={})
        job.put_back(catalog(**{"Only in a release": {}, "Last": {}}), new, self.CODE)
        self.assertEqual(list(new["strings"]), ["Only in a release", "Last"])

    def test_the_catalogs_of_the_repository_are_written_as_they_are(self):
        for path in job.CATALOGS:
            text = (HERE.parent / path).read_text(encoding="utf-8")
            self.assertTrue(job.xcode_json(json.loads(text)) == text, path)


class FakeGitHub:
    """Answers `api` and `pages`, and keeps the calls that change something."""

    def __init__(self, conclusion="success", open_pr=False, labels=()):
        self.conclusion, self.open_pr, self.labels, self.writes = conclusion, open_pr, labels, []

    def api(self, path, *args):
        if args:
            self.writes.append((path.split("/", 3)[-1], args))
        pr = {"number": 7, "html_url": "https://pr/7", "draft": False, "labels": [{"name": n} for n in self.labels]}
        return ([pr] if self.open_pr else []) if "pulls?" in path else pr

    def pages(self, path, key=None):
        return [{"name": job.github.REQUIRED_CHECK, "status": "completed", "conclusion": self.conclusion,
                 "started_at": "2027-01-02T00:00:00Z", "html_url": "https://run"}]

    def paths(self):
        return [path for path, _ in self.writes]


class PullRequestTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.origin, self.repo, self.out = (str(Path(folder.name, name)) for name in ("origin", "repo", "out"))
        git(folder.name, "init", "-q", self.origin)
        git(self.origin, "config", "uploadpack.allowAnySHA1InWant", "true")
        write(self.origin, MAC, catalog(Hello=GERMAN))
        write(self.origin, PHONE, catalog())
        git(self.origin, "add", ".")
        git(self.origin, "commit", "-qm", "base")
        self.built = git(self.origin, "rev-parse", "HEAD")
        for path in job.CATALOGS:
            write(self.out, path, (Path(self.origin) / path).read_text(encoding="utf-8"))
        write(self.out, "commit", self.built + "\n")

    def run_job(self, hub):
        git(".", "clone", "-q", "--depth=1", "file://" + self.origin, self.repo)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(self.repo)
        printed = io.StringIO()
        with unittest.mock.patch.object(job.github, "api", hub.api), \
                unittest.mock.patch.object(job.github, "pages", hub.pages), contextlib.redirect_stdout(printed):
            try:
                job.main("o/r", Path(self.out))
            except SystemExit as stop:
                return printed.getvalue() + str(stop)
        return printed.getvalue()

    def test_nothing_new(self):
        hub = FakeGitHub()
        self.assertIn("have all texts already", self.run_job(hub))
        self.assertEqual(hub.writes, [])

    def test_a_new_comment_alone_is_not_a_pull_request(self):
        write(self.out, MAC, catalog(Hello={"comment": "A greeting.", **GERMAN}))
        hub = FakeGitHub()
        self.assertIn("have all texts already", self.run_job(hub))
        self.assertEqual(hub.writes, [])

    def test_new_texts_are_merged_when_ci_passes(self):
        write(self.out, MAC, catalog(Hello=GERMAN, **{"Say `hi` ```": {}}))
        hub = FakeGitHub()
        self.assertIn("1 new texts", self.run_job(hub))
        head = git(self.origin, "rev-parse", job.BRANCH)
        self.assertEqual(git(self.origin, "diff", "--name-only", "main", job.BRANCH), MAC)
        self.assertEqual(hub.paths(), ["pulls", "actions/workflows/ci.yml/dispatches", f"statuses/{head}",
                                       "pulls/7/merge", "actions/workflows/ci.yml/dispatches"])
        body = next(a for a in hub.writes[0][1] if a.startswith("body="))
        self.assertIn('- "Say \'hi\' \'\'\'"', body)
        self.assertIn(f"sha={head}", hub.writes[3][1])
        self.assertIn(f"inputs[base]={self.built}", hub.writes[4][1])

    def test_the_open_pull_request_is_used_again(self):
        write(self.out, MAC, catalog(Hello=GERMAN, New={}))
        hub = FakeGitHub(open_pr=True)
        self.run_job(hub)
        self.assertEqual(hub.paths()[0], "pulls/7")

    def test_a_refused_pull_request_says_where_the_texts_are(self):
        write(self.out, MAC, catalog(Hello=GERMAN, New={}))
        hub = FakeGitHub()
        hub.api = unittest.mock.Mock(side_effect=[[], job.github.APIError("GitHub Actions is not permitted.")])
        self.assertIn("The texts are on the branch automation/string-catalogs", self.run_job(hub))

    def test_a_failed_ci_run_is_not_merged(self):
        write(self.out, MAC, catalog(Hello=GERMAN, New={}))
        hub = FakeGitHub(conclusion="failure")
        self.assertIn("CI did not pass (failure): https://run", self.run_job(hub))
        self.assertEqual(hub.paths(), ["pulls", "actions/workflows/ci.yml/dispatches"])

    def test_a_held_pull_request_is_not_merged(self):
        write(self.out, MAC, catalog(Hello=GERMAN, New={}))
        hub = FakeGitHub(labels=[job.github.HOLD_LABEL])
        self.assertIn("a person holds", self.run_job(hub))
        self.assertNotIn("pulls/7/merge", hub.paths())

    def test_a_lost_translation_stops_it(self):
        write(self.out, MAC, catalog(New={}))
        hub = FakeGitHub()
        self.assertIn("changed translations", self.run_job(hub))
        self.assertEqual(hub.writes, [])

    def test_a_catalog_that_changed_on_main_waits_for_the_next_night(self):
        write(self.out, MAC, catalog(Hello=GERMAN, New={}))
        write(self.origin, PHONE, catalog(Hello=GERMAN))
        git(self.origin, "commit", "-qam", "a translation")
        hub = FakeGitHub()
        self.assertIn("The next night collects", self.run_job(hub))
        self.assertEqual(hub.writes, [])

    def test_other_changes_on_main_do_not_matter(self):
        write(self.out, MAC, catalog(Hello=GERMAN, New={}))
        write(self.origin, "README.md", "hi\n")
        git(self.origin, "add", ".")
        git(self.origin, "commit", "-qm", "other")
        self.assertIn("Merged.", self.run_job(FakeGitHub()))

    def test_waiting_for_ci_ends(self):
        clock = iter(range(0, 10 * job.WAIT, job.WAIT // 3))
        with unittest.mock.patch.object(job.github, "pages", lambda *_: []), self.assertRaises(SystemExit) as stop:
            job.wait_for_ci("o/r", "abc", now=lambda: next(clock), sleep=lambda _: None)
        self.assertIn("not complete", str(stop.exception))


class SyncTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        write(self.folder, "bin/xcrun", '#!/bin/sh\nprintf "%s\\n" "$@" > "$3.args"\nprintf "{}" > "$3"\n')
        (self.folder / "bin/xcrun").chmod(0o755)

    def sync(self):
        env = {**os.environ, "PATH": f"{self.folder / 'bin'}:{os.environ['PATH']}"}
        return subprocess.run([HERE / "sync-string-catalogs.sh", self.folder / "dd", self.folder / "out"],
                              env=env, capture_output=True, text=True)

    def test_each_app_gets_the_texts_of_its_own_files(self):
        build = "dd/Build/Intermediates.noindex/Anglesite.build/"
        for file in ("Debug/Anglesite.build/Objects-normal/arm64/A.stringsdata",
                     "Debug/Anglesite.build/Objects-normal/x86_64/A.stringsdata",
                     "Debug/AnglesiteRemote.build/Objects-normal/arm64/R.stringsdata",
                     "Debug-iphonesimulator/AnglesiteMobile.build/Objects-normal/arm64/M.stringsdata"):
            write(self.folder, build + file, "{}")
        done = self.sync()
        self.assertEqual(done.returncode, 0, done.stderr)
        for path, file in ((MAC, "/Anglesite.build/Objects-normal/arm64/A.stringsdata"),
                           (PHONE, "/AnglesiteMobile.build/Objects-normal/arm64/M.stringsdata")):
            args = (self.folder / "out" / (path + ".args")).read_text(encoding="utf-8").split("\n")[:-1]
            self.assertEqual(args[:2] + args[3:4], ["xcstringstool", "sync", "--stringsdata"])
            self.assertEqual(len(args), 5, args)
            self.assertTrue(args[4].endswith(file), args)
            self.assertEqual((self.folder / "out" / path).read_text(encoding="utf-8"), "{}\n")
        self.assertRegex((self.folder / "out/commit").read_text(encoding="utf-8"), r"^[0-9a-f]{40}\n$")

    def test_a_build_without_texts_is_an_error(self):
        write(self.folder, "dd/Build/Intermediates.noindex/Anglesite.build/nothing", "")
        done = self.sync()
        self.assertEqual(done.returncode, 1)
        self.assertIn("no .stringsdata files of Anglesite", done.stderr)


if __name__ == "__main__":
    unittest.main()
