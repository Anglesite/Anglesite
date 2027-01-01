#!/usr/bin/env python3
"""Tests for publish-check.py, with a stand-in for the app and a small web server for the live site.

Run directly: `python3 scripts/test-publish-check.py`. Needs git. Standard library only. No test
opens the app, reaches Cloudflare or leaves this computer.
"""
import contextlib
import importlib.util
import io
import json
import os
import plistlib
import re
import subprocess
import tarfile
import tempfile
import threading
import unittest.mock
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("publish_check", HERE / "publish-check.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)
mock = unittest.mock

ACTOR = {"id": "https://owner.example/users/site", "preferredUsername": "owner", "name": "Test"}


class FakeApp(check.App):
    """Does what the app does for the script: it builds the site's git history, never the files
    that aren't in it, and puts the result on the web server."""

    def __init__(self, site, server, faults=(), features=False, busy=0):
        super().__init__("/Applications/Anglesite.app", site.package, pause=0)
        self.repo, self.server, self.faults, self.features, self.busy = site, server, faults, features, busy
        self.publishes = 0
        self.pages, self.old_pages, self.asked = {}, {}, set()
        if features:
            (site.config / "settings.plist").write_bytes(plistlib.dumps(
                {"activeWorkerIDs": ["webmention", "activitypub"], "lastDeployedWorkerIDs": ["micropub"]}))
            site.write(check.CONFIG, site.text(check.CONFIG) + "ATPROTO_DID=did:plc:abc\nATPROTO_SITE_ID=key\n")
            site.save([check.CONFIG], "sign in to Bluesky")

    def open(self):
        pass

    def tell(self, command, *arguments):
        if command.startswith("add page"):
            name, route = arguments
            self.repo.write(f"src/pages/{route}.astro", f"<h1>{name}</h1>")
            if "the app doesn't save" not in self.faults:
                self.repo.save([f"src/pages/{route}.astro"], "the app adds a page")
            return True, f"Added a page at /{route} on Test."
        if "allowing unattended" not in command:
            if "no permission needed" in self.faults:
                return True, f"Published to {self.server}."
            return False, "execution error: Deploying Test from AppleScript requires `with allowing unattended`. (-10000)"
        if self.busy:
            self.busy -= 1
            return True, check.TRY_AGAIN[self.busy % 3]
        self.publishes += 1
        if "Cloudflare refuses" in self.faults or "Cloudflare refuses later" in self.faults and self.publishes > 1:
            return True, "Cloudflare didn't accept this publish. Your site online is unchanged, and your edits are saved."
        pages = self.build()
        allowed = json.loads(self.committed(check.PROFILE) or "{}").get("email")
        text = pages.get("/publish-check-contact/", "")
        phone = check.PHONE_LINK in pages.get("/publish-check/", "")
        if (check.EMAIL in text and allowed != check.EMAIL or phone) and "nothing stops" not in self.faults:
            return True, f"{check.BLOCKED} 1 issue to fix first. Open the site in Anglesite to see them."
        if "stale" not in self.faults or self.publishes == 1:
            self.old_pages, self.pages, self.asked = self.pages, pages, set()
        return True, f"Published to {self.server}."

    def committed(self, path, binary=False):
        content = self.history.get(path)
        return content if binary or content is None else content.decode()

    def read_history(self):
        archive = subprocess.run(["git", "-C", str(self.repo.source), "archive", "HEAD"], capture_output=True, check=True)
        with tarfile.open(fileobj=io.BytesIO(archive.stdout)) as tar:
            self.history = {file.name: tar.extractfile(file).read() for file in tar if file.isfile()}

    def build(self):
        self.read_history()
        settings = json.loads(self.committed(check.SETTINGS) or "{}")
        language = check.config_value(self.committed(check.CONFIG), "LANG") or "en"
        links = "".join(f'<link rel="me" href="{link["value"]}">' for link in settings.get("fediverse", {}).get("links", []))
        if self.features:
            links += '<link rel="webmention" href="/webmention">'
        styles = '<link rel="stylesheet" href="/look.css">'
        pages = {"/": f'<html lang="{language}">{links}{styles}</html>', "/look.css": self.committed(check.STYLES)}
        for name in ["publish-check", "publish-check-contact", "publish-check-app", "photos"]:
            page = self.committed(f"src/pages/{name}.astro")
            if page:
                pages[f"/{name}/"] = page + styles
        picture = self.committed(check.PICTURE, binary=True)
        if picture:
            pages["/images/publish-check.png"] = picture
            if "no webp" not in self.faults:
                pages["/images/publish-check.png.webp"] = b"RIFF"
                pages["/publish-check/"] += '<source srcset="/images/publish-check.png.webp">'
        if self.committed(check.OPML):
            pages["/.well-known/following.opml"] = self.committed(check.OPML)
        event, item = self.committed(check.EVENT), self.committed(check.ITEM)
        if event:
            hidden = "draft: true" in event and "drafts are live" not in self.faults
            pages["/events/"] = "" if hidden else event
            if not hidden:
                pages["/events/publish-check/"] = event
        if item:
            straight = settings.get("typography") is False
            pages["/items/"] = item
            pages["/items/publish-check/"] = item if straight else item.replace('"hello"', "“hello”")
        return pages

    def answer(self, method, path):
        """(status, headers, body) of the live site."""
        if "slow rollout" in self.faults and path not in self.asked:
            # The first request for each address still reaches a place with the version before.
            self.asked.add(path)
            return self.answer_from(self.old_pages, method, path)
        return self.answer_from(self.pages, method, path)

    def answer_from(self, pages, method, path):
        kinds = {".webp": "image/webp", ".opml": "text/x-opml; charset=utf-8", ".png": "image/png"}
        if path in pages:
            kind = kinds.get(os.path.splitext(path)[1], "text/html")
            return 200, {"Content-Type": kind, "Access-Control-Allow-Origin": "*"}, pages[path]
        if "features are gone" in self.faults and path != "/users/site":
            return 404, {}, "Not found"
        if "features are gone" in self.faults:
            return 503, {}, "ActivityPub is not configured"
        if self.features:
            if path == "/webmention" and method == "POST":
                return 503 if "no queue" in self.faults else 400, {}, ""
            if path == "/contacts/feed":
                return 403, {"Link": '<https://x/contacts/oauth-authorization-server>; rel="indieauth-metadata"'}, "Sign in required"
            if path == "/users/site":
                return 200, {}, json.dumps(ACTOR)
            if path == "/.well-known/webfinger":
                return 200, {}, json.dumps({"links": [{"rel": "self", "href": ACTOR["id"]}]})
            if path == "/.well-known/ai-catalog.json":
                return 200, {}, json.dumps({"entries": [{}]})
            if path == "/.well-known/site.standard.publication":
                return 200, {}, "at://did:plc:abc/site.standard.publication/key\n"
        return 404, {}, "Not found"


class PublishCheckTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.package = Path(folder.name) / "Test Site.anglesite"
        source = self.package / "Source"
        for path, text in {
            "src/layouts/BaseLayout.astro": "", "src/pages/index.astro": "", check.STYLES: "body {}\n",
            check.CONFIG: "ANGLESITE_VERSION=1.0.0\nLANG=en\nPAGE_SETS=blog\n",
            check.SETTINGS: '{"version": 1, "fediverse": {"links": [{"name": "A", "value": "https://a.example"}]}}',
        }.items():
            (source / path).parent.mkdir(parents=True, exist_ok=True)
            (source / path).write_text(text)
        (self.package / "Config").mkdir()
        (self.package / "Config" / check.TEST_SITE_FILE).touch()
        self.site = check.Site(self.package)
        self.site.git("init", "-q")
        self.site.git("add", "-A")
        self.site.git("commit", "-q", "-m", "start")
        self.files = self.snapshot()

        test = self

        class Handler(BaseHTTPRequestHandler):
            wbufsize = -1  # one write for each answer, or each one waits 40 ms for the network

            def reply(self):
                self.rfile.read(int(self.headers.get("Content-Length") or 0))
                status, headers, body = test.app.answer(self.command, self.path.split("?")[0])
                body = body if isinstance(body, bytes) else body.encode()
                self.send_response(status)
                for name, value in {**headers, "Content-Length": str(len(body))}.items():
                    self.send_header(name, value)
                self.end_headers()
                self.wfile.write(body)

            do_GET = do_POST = reply

            def log_message(self, *_):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, args=(0.01,), daemon=True).start()
        self.address = f"http://127.0.0.1:{server.server_port}"

    def snapshot(self):
        source = self.package / "Source"
        return {str(f.relative_to(source)): f.read_bytes() for f in source.rglob("*")
                if f.is_file() and ".git" not in f.relative_to(source).parts}

    def run_check(self, *faults, workers_dev=None, record=None, wait=0, **options):
        self.app = FakeApp(self.site, self.address, faults, **options)
        self.report = check.Report()
        output = io.StringIO()
        with contextlib.redirect_stdout(output), mock.patch.object(check, "fetch_record", return_value=record):
            check.PublishCheck(
                self.app, self.site, self.report, workers_dev, live_options={"wait": wait, "pause": 0}).run()
        self.output = output.getvalue()
        return self.report.failed

    def run_main(self, *faults):
        """The command's exit status and what it prints for errors."""
        self.app = FakeApp(self.site, self.address, faults)
        errors = io.StringIO()
        real = check.PublishCheck
        with mock.patch.object(check, "PublishCheck", side_effect=lambda app, site, report, dev: real(
                self.app, self.site, report, dev, live_options={"wait": 0, "pause": 0})):
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(errors):
                status = check.main([str(self.package), "--app", str(self.package)])
        return status, errors.getvalue()

    def assert_site_is_as_it_was(self):
        self.assertEqual(self.snapshot(), self.files)
        self.assertEqual(self.site.git("status", "--porcelain").stdout, "")
        self.assertFalse(self.site.backup.exists())

    def test_a_good_site_passes_and_is_as_it_was(self):
        self.assertEqual(self.run_check(), [])
        self.assertEqual(self.app.publishes, 6)
        self.assert_site_is_as_it_was()

    def test_features_that_are_off_are_skipped(self):
        self.run_check()
        self.assertIn("skip  What the live site answers for private posts", self.output)
        self.assertEqual(self.report.skipped, 4)

    def test_features_that_are_on_are_checked(self):
        self.assertEqual(self.run_check(features=True, workers_dev=self.address, record={"basicTheme": {"a": 1}}), [])
        self.assertEqual(self.report.skipped, 0)

    def test_a_feature_that_a_publish_breaks_fails_and_is_not_skipped(self):
        failed = self.run_check("features are gone", features=True)
        for name in ["The webmention address answers", "The private feed asks a visitor to sign in",
                     "The Fediverse account has a handle and a name", "The site names its Bluesky record"]:
            self.assertIn(name, failed)

    def test_bluesky_is_off_when_the_owner_turned_its_records_off(self):
        self.site.write(check.CONFIG, "ATPROTO_DID=did:plc:abc\nATPROTO_SITE_ID=key\n")
        self.assertIn(check.BLUESKY, self.site.features())
        (self.site.config / "settings.plist").write_bytes(plistlib.dumps({"publishToAtmosphere": False}))
        self.assertNotIn(check.BLUESKY, self.site.features())

    def test_a_slow_rollout_is_not_a_failure(self):
        self.assertEqual(self.run_check("slow rollout", wait=5), [])

    def test_each_fault_fails_its_check(self):
        for fault, options, expected in [
            ("no permission needed", {}, ["A script can't publish without `allowing unattended`"]),
            ("no webp", {}, ["The page offers the picture as WebP"]),
            ("drafts are live", {}, ["A draft event isn't live"]),
            ("the app doesn't save", {}, ["The app adds a page and saves it", "The page that the app added is live"]),
            ("nothing stops", {}, ["An email address that isn't yours stops a publish",
                                   "A phone number that nobody allowed stops a publish"]),
            # The last one, because the site keeps its features.
            ("no queue", {"features": True, "record": {"basicTheme": {"a": 1}}}, ["The webmention address answers"]),
        ]:
            with self.subTest(fault):
                self.assertEqual(self.run_check(fault, **options), expected)
                self.assertFalse(any((self.site.source / path).exists() for path in check.OWN_FILES))

    def test_a_publish_that_changes_nothing_online_fails(self):
        failed = self.run_check("stale")
        self.assertIn("A changed text replaces the old one", failed)
        self.assertIn("What you take out isn't live any more", failed)

    def test_a_record_without_colors_fails(self):
        self.assertEqual(self.run_check(features=True, record={}), ["The Bluesky record has the site's colors"])

    def test_a_refused_publish_stops_the_run_and_the_site_is_as_it_was(self):
        with self.assertRaisesRegex(check.CannotRun, "Cloudflare didn't accept"):
            self.run_check("Cloudflare refuses")
        self.assert_site_is_as_it_was()

    def test_a_run_that_stops_says_what_can_still_be_online(self):
        status, errors = self.run_main("Cloudflare refuses later")
        self.assertEqual(status, 2)
        self.assertIn("Publish the site once to take it off", errors)
        self.assert_site_is_as_it_was()

    def test_a_run_that_published_nothing_does_not_say_so(self):
        status, errors = self.run_main("Cloudflare refuses")
        self.assertEqual(status, 2)
        self.assertNotIn("Publish the site once", errors)

    def test_it_waits_while_the_app_is_busy(self):
        self.assertEqual(self.run_check(busy=3), [])

    def test_a_site_that_is_not_marked_for_tests_is_not_touched(self):
        (self.package / "Config" / check.TEST_SITE_FILE).unlink()
        with self.assertRaisesRegex(check.CannotRun, "only for tests"):
            self.run_check()
        self.assertEqual(self.snapshot(), self.files)
        self.assertEqual(self.app.publishes, 0)

    def test_the_owners_own_pages_and_lists_stay(self):
        for path in [check.PHOTOS_PAGE, check.OPML]:
            self.site.write(path, "mine")
        self.site.save([check.PHOTOS_PAGE, check.OPML], "mine")
        self.files = self.snapshot()
        self.assertEqual(self.run_check(), [])
        self.assertEqual(self.report.skipped, 6)
        self.assert_site_is_as_it_was()

    def test_what_the_app_writes_during_a_run_stays(self):
        self.site.remember()
        self.site.write(check.CONFIG, "ANGLESITE_VERSION=1.0.0\nLANG=de\nPAGE_SETS=blog,events\nSITE_URL=https://x.example\n")
        self.site.edit_json(check.SETTINGS, lambda s: s.update(typography=False, new=1))
        self.site.put_back()
        self.assertEqual(self.site.text(check.CONFIG),
                         "ANGLESITE_VERSION=1.0.0\nLANG=en\nPAGE_SETS=blog,events\nSITE_URL=https://x.example\n")
        settings = json.loads(self.site.text(check.SETTINGS))
        self.assertEqual((settings["new"], "typography" in settings), (1, False))

    def test_clean_up_after_a_stopped_run(self):
        self.site.remember()
        self.site.write(check.PAGE, check.astro_page("Publish check", ""))
        self.site.edit_json(check.PROFILE, lambda p: p.update(email=check.EMAIL))
        self.site.save([check.PAGE, check.PROFILE], "stopped here")
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(check.main([str(self.package), "--clean-up"]), 0)
        self.assert_site_is_as_it_was()

    def test_other_work_in_the_site_is_not_committed(self):
        self.site.write("src/pages/index.astro", "not finished")
        self.run_check()
        self.assertEqual(self.site.git("status", "--porcelain").stdout.split(), ["M", "src/pages/index.astro"])

    def test_the_picture_is_a_png(self):
        self.assertTrue(check.png(4, 4).startswith(b"\x89PNG\r\n\x1a\n"))


class AppCommandTests(unittest.TestCase):
    def test_a_site_name_is_an_argument_and_never_part_of_the_script(self):
        with tempfile.TemporaryDirectory() as folder:
            stub = Path(folder) / "osascript"
            stub.write_text('#!/bin/sh\nprintf "%s|" "$@"\ncat\n')
            stub.chmod(0o755)
            with mock.patch.dict(os.environ, {"PATH": folder + os.pathsep + os.environ["PATH"]}):
                worked, answer = check.App('/A "b".app', 'A "site"; quit').tell("open site (item 1 of argv)")
        self.assertTrue(worked)
        arguments, script = answer.split("on run argv", 1)
        self.assertEqual(arguments, '-|A "site"; quit|')
        self.assertNotIn("quit", script)
        self.assertIn(r'tell application "/A \"b\".app"', script)

    def test_it_waits_until_the_app_knows_the_site(self):
        app = check.App("/Applications/Anglesite.app", "/Test.anglesite", pause=0)
        opened = subprocess.CompletedProcess([], 0, "", "")
        with mock.patch.object(check.subprocess, "run", return_value=opened) as run:
            with mock.patch.object(app, "tell", side_effect=[(False, "Could not find it"), (True, "Test has 4 pages")]) as tell:
                app.open()
            self.assertEqual(run.call_args.args[0], ["open", "-a", "/Applications/Anglesite.app", "/Test.anglesite"])
            self.assertEqual(tell.call_count, 2)
            with mock.patch.object(app, "tell", return_value=(False, "Not authorized to send Apple events")):
                with self.assertRaisesRegex(check.CannotRun, "Not authorized"):
                    app.open()

    def test_the_sentences_are_the_apps_own(self):
        """The script reads the app's answers, so a changed sentence there has to change here."""
        sources = HERE.parent / "Sources"
        text = "\n".join((sources / path).read_text(encoding="utf-8") for path in [
            "AnglesiteApp/DeployModel.swift", "AnglesiteCore/Site/SiteOperations.swift",
            "AnglesiteCore/Platform/AppleScriptCommandService.swift"])
        for sentence in [*check.TRY_AGAIN, check.BLOCKED, check.OPT_IN, "Published to "]:
            self.assertIn(sentence, text)

    def test_the_names_of_the_features_are_the_apps_own(self):
        text = (HERE.parent / "Sources/AnglesiteCore/Cloudflare/WorkerComposition.swift").read_text(encoding="utf-8")
        for name in [check.WEBMENTION, check.PRIVATE_POSTS, check.FEDIVERSE]:
            self.assertIn(f'WorkerID = "{name}"', text)
        store = (HERE.parent / "Sources/AnglesiteCore/Site/SiteConfigStore.swift").read_text(encoding="utf-8")
        for key in ['"settings.plist"', "var activeWorkerIDs:", "var lastDeployedWorkerIDs:", "var publishToAtmosphere:"]:
            self.assertIn(key, store)

    def test_the_commands_are_in_the_apps_dictionary(self):
        dictionary = (HERE.parent / "Resources/Anglesite.sdef").read_text(encoding="utf-8")
        for name in ["deploy site", "add page", "site status"]:
            self.assertRegex(dictionary, rf'<command name="{name}"')
        self.assertTrue(re.search(r'<parameter name="allowing unattended"', dictionary))


if __name__ == "__main__":
    unittest.main()
