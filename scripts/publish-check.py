#!/usr/bin/env python3
"""Publishes a test site from the installed Anglesite app several times and reads the live site.

Usage: scripts/publish-check.py <package> [--app <path>] [--workers-dev <address>] [--clean-up]

<package> is the .anglesite package of a site that is only for tests. The script adds pages and
entries to it, saves them in the site's own git history, publishes with the app's AppleScript
command (`deploy site`), reads the live site, and then takes everything out and publishes again.
It takes six publishes, and prints one line for each check: ok, FAIL, or skip with the reason.

docs/qa/publish-check.md has the setup and the list of the checks. It needs a Mac with the app, a
test site that was published once from the app, and nobody who uses that site at the same time.
Standard library only.

Exit status: 0 when nothing failed, 1 when a check failed, 2 when the script could not run.
"""
import argparse
import html
import json
import os
import plistlib
import random
import re
import struct
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib
from pathlib import Path

# A site without this file is never touched, so that a wrong path can't change a real site.
TEST_SITE_FILE = "publish-check-test-site"
# What the script changed in files that the site already had. Written before the first change, so
# that --clean-up can put them back after a run that was stopped.
BACKUP_FILE = "publish-check-backup.json"

# In each text file that the script writes, so that it only ever deletes its own.
MARKER = "publish-check: this file is from scripts/publish-check.py"
EMAIL = "publish-check@example.com"
PHONE_LINK = "https://example.com/408.555.1234"
MAP_LINK = "https://maps.apple.com/?ll=37.3268981241,-121.9552356"
ME_LINK = "https://example.com/publish-check"

PAGE = "src/pages/publish-check.astro"
CONTACT_PAGE = "src/pages/publish-check-contact.astro"
APP_PAGE = "src/pages/publish-check-app.astro"
PHOTOS_PAGE = "src/pages/photos.astro"
EVENT = "src/content/events/publish-check.md"
ITEM = "src/content/items/publish-check.md"
PICTURE = "public/images/publish-check.png"
OPML = "public/.well-known/following.opml"
OWN_FILES = [PAGE, CONTACT_PAGE, APP_PAGE, PHOTOS_PAGE, EVENT, ITEM, PICTURE, OPML]

CONFIG = ".site-config"
SETTINGS = "anglesite.json"
PROFILE = "src/data/profile.json"
STYLES = "src/styles/global.css"
SHARED_FILES = [CONFIG, SETTINGS, PROFILE, STYLES]

# The app's names for the features (WorkerComposition). Bluesky has no Worker, so its name is ours.
WEBMENTION, PRIVATE_POSTS, FEDIVERSE, BLUESKY = "webmention", "micropub", "activitypub", "bluesky"

ACTIVITY = {"Accept": "application/activity+json"}

# Sentences of the app (SiteOperations and DeployModel.NotReady) after which the same command works
# later. test-publish-check.py compares them with the app's source.
TRY_AGAIN = [
    "isn't open. Open it in Anglesite",
    "Anglesite is already working on this site",
    "The site's preview isn't running yet",
]
BLOCKED = "Publishing stopped: Anglesite's safety check found"
OPT_IN = "requires `with allowing unattended`"


class CannotRun(Exception):
    """The setup is not right, or the app did not do its part. The checks say nothing then."""


# ---- The app ---------------------------------------------------------------------------------


class App:
    """The installed app, through its AppleScript commands."""

    def __init__(self, path, site, timeout=1800, pause=20):
        self.path, self.site, self.timeout, self.pause = str(path), str(site), timeout, pause

    def tell(self, command, *arguments):
        """Runs one command. (True, its answer) or (False, its error)."""
        # The commands' names are only known inside a `tell` with the app's own path in it. The site
        # and other text go in as arguments, so they need no quoting.
        app = self.path.replace("\\", "\\\\").replace('"', '\\"')
        script = (
            f'on run argv\ntell application "{app}"\nwith timeout of {self.timeout} seconds\n'
            f"set theAnswer to {command}\nend timeout\nend tell\nreturn theAnswer\nend run"
        )
        done = subprocess.run(
            ["osascript", "-", self.site, *arguments], input=script, capture_output=True, text=True)
        return done.returncode == 0, (done.stdout if done.returncode == 0 else done.stderr).strip()

    def open(self):
        # As a double-click in the Finder does it, so it also works for a site the app doesn't know.
        done = subprocess.run(["open", "-a", self.path, self.site], capture_output=True, text=True)
        if done.returncode:
            raise CannotRun(f"The app didn't open the site: {done.stderr.strip()}")
        # The app has just started, or it learns about this site only now.
        for _ in range(12):
            known, answer = self.tell("site status (item 1 of argv)")
            if known:
                return
            time.sleep(self.pause / 4)
        raise CannotRun(f"The app doesn't answer for this site: {answer}")

    def add_page(self, name, route):
        return self.tell("add page (item 1 of argv) name (item 2 of argv) route (item 3 of argv)", name, route)

    def publish_without_permission(self):
        return self.tell("deploy site (item 1 of argv)")

    def publish(self):
        """The app's answer to one publish, after it is ready for it."""
        until = time.monotonic() + self.timeout
        while True:
            _, answer = self.tell("deploy site (item 1 of argv) with allowing unattended")
            if not any(sentence in answer for sentence in TRY_AGAIN):
                return answer
            if time.monotonic() > until:
                raise CannotRun(f"The app wasn't ready to publish in {self.timeout // 60} minutes: {answer}")
            time.sleep(self.pause)


# ---- The site's files ------------------------------------------------------------------------


def png(width=480, height=320):
    """A picture with soft colors and a little noise: much smaller as WebP, so it gets a copy."""
    noise = random.Random(1)
    rows = b"".join(
        b"\0" + bytes(
            value for x in range(width)
            for value in (x * 200 // width + noise.randrange(6), y * 200 // height + noise.randrange(6), 120))
        for y in range(height))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def astro_page(title, body):
    return (
        f'---\n// {MARKER}\nimport BaseLayout from "../layouts/BaseLayout.astro";\n---\n\n'
        f'<BaseLayout title="{title}" description="A page of the publish check.">\n  <h1>{title}</h1>\n{body}\n</BaseLayout>\n')


def with_config_value(text, key, value):
    """`.site-config` with `key` set to `value`, or without it when `value` is None."""
    line = "" if value is None else f"{key}={value}\n"
    text, changed = re.subn(rf"^{re.escape(key)}=.*(?:\n|\Z)", lambda _: line, text, count=1, flags=re.M)
    if changed or value is None:
        return text
    return text + ("" if not text or text.endswith("\n") else "\n") + line


def config_value(text, key):
    found = re.search(rf"^{re.escape(key)}=(.+)$", text or "", re.M)
    return found[1].strip() if found else None


class Site:
    """The test site's files and its git history. A publish takes what is in the history."""

    def __init__(self, package):
        self.package = Path(package).expanduser().resolve()
        self.source, self.config = self.package / "Source", self.package / "Config"
        self.backup = self.config / BACKUP_FILE
        self.before = {}

    def check_setup(self):
        if not (self.source / "src/layouts/BaseLayout.astro").is_file() or not self.config.is_dir():
            raise CannotRun(f"{self.package} isn't a site that Anglesite made.")
        if not (self.config / TEST_SITE_FILE).exists():
            raise CannotRun(
                "This script changes the site and publishes it. If this site is only for tests, say so with:\n"
                f'  touch "{self.config / TEST_SITE_FILE}"')
        if self.git("rev-parse", "HEAD").returncode:
            raise CannotRun(f"{self.source} has no git history, so there is nothing to publish.")
        if self.text(SETTINGS) is not None:
            json.loads(self.text(SETTINGS))

    def text(self, path):
        file = self.source / path
        return file.read_text(encoding="utf-8") if file.is_file() else None

    def write(self, path, content):
        file = self.source / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(content if isinstance(content, bytes) else content.encode("utf-8"))

    def git(self, *arguments):
        # Without the owner's own hooks and signing: nobody is there to answer them.
        return subprocess.run(
            ["git", "-C", str(self.source), "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
             "-c", "user.name=Publish check", "-c", f"user.email={EMAIL}", *arguments],
            capture_output=True, text=True, env={**os.environ, "GIT_LITERAL_PATHSPECS": "1"})

    def save(self, paths, message):
        """Commits only `paths`. The app can have the history open, so a locked index gets more tries."""
        for _ in range(10):
            saved = self.git("ls-files", "-z", "--", *paths).stdout.split("\0")
            known = [path for path in paths if path in saved or (self.source / path).exists()]
            if not known:
                return
            done = self.git("add", "-A", "--", *known)
            if done.returncode == 0:
                if self.git("diff", "--cached", "--quiet", "--", *known).returncode == 0:
                    return
                done = self.git("commit", "-q", "-m", f"publish check: {message}", "--", *known)
                if done.returncode == 0:
                    return
            if "index.lock" not in done.stderr:
                break
            time.sleep(1)
        raise CannotRun(f"Couldn't save the test content in the site's history: {done.stderr.strip()}")

    def is_saved(self, path):
        """Whether the site's history has `path` now."""
        return self.git("cat-file", "-e", f"HEAD:{path}").returncode == 0

    def features(self):
        """The features that the site has on, by its settings and not by what the live site answers.
        A feature that a publish breaks can answer the same as one that is off."""
        file = self.config / "settings.plist"
        settings = plistlib.loads(file.read_bytes()) if file.is_file() else {}
        on = {*settings.get("activeWorkerIDs", []), *settings.get("lastDeployedWorkerIDs", [])}
        config = self.text(CONFIG)
        if (config_value(config, "ATPROTO_DID") and config_value(config, "ATPROTO_SITE_ID")
                and settings.get("publishToAtmosphere") is not False):
            on.add(BLUESKY)
        return on

    # ---- Putting the site back

    def remember(self):
        self.before = {path: self.text(path) for path in SHARED_FILES}
        self.backup.write_text(json.dumps(self.before), encoding="utf-8")

    def put_back(self):
        """Takes out all that the script wrote. Safe to repeat, and to run after a stopped run."""
        if self.backup.is_file():
            self.before = json.loads(self.backup.read_text(encoding="utf-8"))
            self.put_back_shared()
        for path in OWN_FILES:
            if self.is_own(path):
                (self.source / path).unlink()
        self.save(OWN_FILES + (SHARED_FILES if self.before else []), "take the test content out")
        self.backup.unlink(missing_ok=True)

    def is_own(self, path):
        file = self.source / path
        if not file.is_file():
            return False
        return path in (PICTURE, APP_PAGE) or MARKER in file.read_text(encoding="utf-8", errors="replace")

    def put_back_shared(self):
        # The app writes to these files too, for example the site's address after a publish. So only
        # the script's own values go back, not the whole file.
        config = self.text(CONFIG)
        if config is not None:
            self.write(CONFIG, with_config_value(config, "LANG", config_value(self.before[CONFIG], "LANG")))
        styles = self.text(STYLES)
        if styles is not None:
            self.write(STYLES, re.sub(r"\n/\* publish-check \*/[^\n]*\n", "", styles))
        self.put_back_keys(SETTINGS, ["typography", "fediverse"])
        self.put_back_keys(PROFILE, ["email"])

    def put_back_keys(self, path, keys):
        now, before = self.text(path), self.before[path]
        if now is None:
            return
        now, old = json.loads(now), json.loads(before or "{}")
        for key in keys:
            if key in old:
                now[key] = old[key]
            else:
                now.pop(key, None)
        if before is not None and now == old:
            self.write(path, before)  # with the spaces and the order that it had
        elif before is None and not now:
            (self.source / path).unlink()
        else:
            self.write_json(path, now)

    def write_json(self, path, value):
        self.write(path, json.dumps(value, indent=2, ensure_ascii=False) + "\n")

    def edit_json(self, path, change):
        value = json.loads(self.text(path) or "{}")
        change(value)
        self.write_json(path, value)


# ---- The live site ---------------------------------------------------------------------------


class Response:
    def __init__(self, status, headers, body):
        self.status, self.headers, self.body = status, headers, body

    @property
    def text(self):
        return self.body.decode("utf-8", errors="replace")

    def json(self):
        try:
            return json.loads(self.body)
        except ValueError:
            return None

    def header(self, name):
        return self.headers.get(name) or ""


def fetch(address, headers=None, data=None):
    """One request. An error status is an answer too. Status 0 means no answer at all."""
    request = urllib.request.Request(
        address, data=data, headers={"User-Agent": "publish-check", "Cache-Control": "no-cache", **(headers or {})})
    try:
        with urllib.request.urlopen(request, timeout=30) as answer:
            return Response(answer.status, answer.headers, answer.read())
    except urllib.error.HTTPError as error:
        return Response(error.code, error.headers, error.read())
    except (OSError, ValueError) as error:
        return Response(0, {}, str(error).encode())


class Report:
    def __init__(self):
        self.failed, self.passed, self.skipped = [], 0, 0

    def ok(self, name):
        self.passed += 1
        print(f"ok    {name}", flush=True)

    def fail(self, name, why):
        self.failed.append(name)
        print(f"FAIL  {name}\n      {why}", flush=True)

    def skip(self, name, why):
        self.skipped += 1
        print(f"skip  {name} ({why})", flush=True)

    def check(self, name, passed, why):
        self.ok(name) if passed else self.fail(name, why)


def has(answer, *parts):
    return answer.status == 200 and all(part in answer.text for part in parts)


class Live:
    def __init__(self, address, wait=90, pause=3):
        self.address, self.wait, self.pause = address.rstrip("/"), wait, pause

    def shows(self, path, *parts):
        """The answer of `path` once it has all `parts` in its text, or the last one."""
        return self.until(path, lambda answer: has(answer, *parts))

    def get(self, path, **options):
        return fetch(self.address + path, **options)

    def until(self, path, good, **options):
        """The answer of `path` once it is `good`, or the last one: a publish takes some seconds to
        show at every place, and two requests can reach different places."""
        end = time.monotonic() + self.wait
        while True:
            answer = self.get(path, **options)
            if good(answer) or time.monotonic() > end:
                return answer
            time.sleep(self.pause)


# ---- The checks ------------------------------------------------------------------------------


class PublishCheck:
    def __init__(self, app, site, report, workers_dev=None, live_options=None):
        self.app, self.site, self.report, self.workers_dev = app, site, report, workers_dev
        self.live_options = live_options or {}
        self.live = None  # set by the first publish that succeeds
        self.finished = False
        self.on = set()
        self.run_id = "pc-%08x" % random.getrandbits(32)
        self.color = "#a1b2%02x" % random.randrange(0xC4, 0xF0)
        self.adds_photos = self.adds_opml = False

    def run(self):
        self.site.check_setup()
        self.site.put_back()  # what a stopped run left
        self.on = self.site.features()
        self.site.remember()
        try:
            self.app.open()
            self.permission()
            self.first_publish()
            self.second_publish()
            self.personal_data()
        finally:
            self.site.put_back()
        self.last_publish()
        self.finished = True

    def advice(self):
        """What the person has to do after a run that stopped."""
        if self.live is None or self.finished:
            return ""
        return ("The test content is out of the site's files, but it can still be on the live site. "
                "Publish the site once to take it off.")

    def publish(self, what):
        print(f"\n== Publish: {what}", flush=True)
        answer = self.app.publish()
        found = re.search(r"Published to (https?://\S+?)\.?$", answer)
        if not found:
            raise CannotRun(f"This publish had to succeed, but the app said: {answer}")
        self.live = Live(found[1], **self.live_options)

    def permission(self):
        worked, answer = self.app.publish_without_permission()
        self.report.check(
            "A script can't publish without `allowing unattended`", not worked and OPT_IN in answer,
            f"The app said: {answer}")

    # ---- Publish 1: new content

    def first_publish(self):
        site, run = self.site, self.run_id
        made, answer = self.app.add_page(f"Publish check {run}", "publish-check-app")
        # In the history, and before the script saves anything: the app says "Added" also when its
        # own save fails. For the same reason, the script never saves this page itself.
        self.report.check(
            "The app adds a page and saves it", made and site.is_saved(APP_PAGE),
            f"The page isn't in the site's history. The app said: {answer}")
        site.write(PICTURE, png())
        site.write(PAGE, astro_page("Publish check", "\n".join([
            f'  <p id="publish-check-text">First text {run}</p>',
            '  <img src="/images/publish-check.png" alt="Soft colors" width="480" height="320" />',
            f'  <p><a href="{MAP_LINK}">A map</a></p>',
            f'  <p><a href="mailto:{EMAIL}">{EMAIL}</a></p>',
        ])))
        # An event is a draft first. It is far in the future, so that no publish sends it to followers
        # (OutboxBackfillPlan leaves such entries out). An item is public at once, and never sent.
        site.write(EVENT, f'---\n# {MARKER}\nname: "Event {run}"\nstart: 2099-01-01T18:00:00.000Z\n'
                          'location: "Main Street"\ndraft: true\n---\n\nThis is a test event.\n')
        site.write(ITEM, f'---\n# {MARKER}\nname: "Soup {run}"\nprice: "$6"\nsection: "Starters"\n---\n\n'
                         'The cook said "hello" to everyone.\n')
        self.adds_photos = not list((site.source / "src/pages").glob("photos*"))
        if self.adds_photos:
            site.write(PHOTOS_PAGE, astro_page("Photos", f"  <p>My own page {run}</p>"))
        self.adds_opml = site.text(OPML) is None
        if self.adds_opml:
            site.write(OPML, f'<?xml version="1.0" encoding="UTF-8"?>\n<!-- {MARKER} -->\n<opml version="2.0"><head>'
                             "<title>Following</title></head><body></body></opml>\n")
        site.write(STYLES, (site.text(STYLES) or "")
                   + f"\n/* publish-check */ :root {{ --publish-check-color: {self.color}; }}\n")
        site.save([path for path in OWN_FILES if path != APP_PAGE] + [STYLES], "add the test content")

        self.publish("new content")
        check = self.report.check
        page = self.live.shows("/publish-check/", f"First text {run}")
        if f"First text {run}" not in page.text:
            raise CannotRun(f"The app said that it published to {self.live.address}, but the new page isn't there "
                            f"(status {page.status}).")
        self.report.ok("A page from the site's history is live")
        check("The page that the app added is live",
              has(self.live.shows("/publish-check-app/", f"Publish check {run}"), f"Publish check {run}"),
              "/publish-check-app/ doesn't have its title")
        self.report.ok("A map link and a mailto link don't stop a publish")
        check("A changed color is live", self.has_color(self.live.until("/publish-check/", self.has_color)),
              f"No stylesheet of the page has {self.color}")
        picture = self.live.until("/images/publish-check.png", lambda answer: answer.status == 200)
        check("The picture is live", picture.status == 200 and picture.body == (site.source / PICTURE).read_bytes(),
              f"status {picture.status}, {len(picture.body)} bytes")
        copy = self.live.until("/images/publish-check.png.webp", lambda answer: answer.status == 200)
        check("The page offers the picture as WebP",
              "/images/publish-check.png.webp" in page.text and copy.status == 200
              and copy.header("Content-Type").startswith("image/webp"),
              f"the WebP copy: status {copy.status}, type {copy.header('Content-Type')!r}")
        check("A draft event isn't live", self.live.get("/events/publish-check/").status == 404
              and f"Event {run}" not in self.live.get("/events/").text, "/events/ has it")
        item = [f"Soup {run}", "Starters", "$6"]
        check("An item is in the list, with its section and price", has(self.live.shows("/items/", *item), *item),
              "/items/ doesn't have all three")
        self.typography(on=True)
        if self.adds_photos:
            photos = self.live.shows("/photos/", f"My own page {run}")
            check("Your own page at /photos/ is live", f"My own page {run}" in photos.text, f"status {photos.status}")
        else:
            self.report.skip("Your own page at /photos/ is live", "this site has a page there already")
        self.opml()
        self.features()

    def has_color(self, page):
        if self.color in page.text:
            return True
        sheets = re.findall(r'<link[^>]+href="([^"]+\.css)"', page.text)
        return any(self.color in fetch(urllib.parse.urljoin(self.live.address + "/", sheet)).text for sheet in sheets)

    def typography(self, on):
        setting = json.loads(self.site.before[SETTINGS] or "{}").get("typography")
        is_off = setting is False or isinstance(setting, dict) and setting.get("enabled") is False
        name = "Straight quotes become curly" if on else "Typography off leaves the quotes straight"
        if on and is_off:
            self.report.skip(name, "typography is off on this site")
            return

        def is_right(answer):
            text = html.unescape(answer.text.split("<main", 1)[-1])  # not the metadata in the page's head
            return "The cook said" in text and ('said "hello" to' in text) is not on

        self.report.check(name, is_right(self.live.until("/items/publish-check/", is_right)),
                          "/items/publish-check/ has the other form")

    def opml(self):
        name = "The list of feeds has the right type, for every site to read"
        if not self.adds_opml:
            self.report.skip(name, "this site has a list of its own")
            return
        answer = self.live.until("/.well-known/following.opml", lambda answer: answer.status == 200)
        self.report.check(
            name, answer.status == 200 and answer.header("Content-Type").replace(" ", "") == "text/x-opml;charset=utf-8"
            and answer.header("Access-Control-Allow-Origin") == "*",
            f"status {answer.status}, type {answer.header('Content-Type')!r}, "
            f"origin {answer.header('Access-Control-Allow-Origin')!r}")

    # ---- What the site's features answer. Each is skipped on a site that has it off in its settings.

    def features(self):
        for feature, name, check in [
            (WEBMENTION, "webmentions", self.webmention), (PRIVATE_POSTS, "private posts", self.private_feed),
            (FEDIVERSE, "Fediverse", self.fediverse), (BLUESKY, "Bluesky", self.bluesky),
        ]:
            if feature in self.on:
                check()
            else:
                self.report.skip(f"What the live site answers for {name}", "off in this site's settings")

    def webmention(self):
        link = re.compile(r'<link[^>]+rel="webmention"')
        home = self.live.until("/", lambda answer: link.search(answer.text))
        self.report.check(
            "The page has the webmention address", bool(link.search(home.text)), "the home page has no link for it")
        # Without a source, so nothing is stored.
        answer = self.live.until("/webmention", lambda answer: answer.status in (400, 422), data=b"")
        self.report.check("The webmention address answers", answer.status in (400, 422), f"status {answer.status}")

    def private_feed(self):
        answer = self.live.until("/contacts/feed", lambda answer: answer.status == 403)
        self.report.check(
            "The private feed asks a visitor to sign in",
            answer.status == 403 and "/contacts/oauth-authorization-server" in answer.header("Link")
            and "Sign in required" in answer.text, f"status {answer.status}, Link {answer.header('Link')!r}")

    def fediverse(self):
        answer = self.live.until("/users/site", lambda answer: answer.status == 200, headers=ACTIVITY)
        actor = answer.json() or {}
        handle = actor.get("preferredUsername")
        self.report.check("The Fediverse account has a handle and a name",
                          answer.status == 200 and bool(handle and actor.get("name")),
                          f"status {answer.status}, handle {handle!r}, name {actor.get('name')!r}")
        catalog = self.live.until("/.well-known/ai-catalog.json", lambda answer: answer.status == 200)
        self.report.check("The AI catalog lists the site's services",
                          catalog.status == 200 and bool((catalog.json() or {}).get("entries")), f"status {catalog.status}")
        name = "The workers.dev address gives the same Fediverse account"
        if not self.workers_dev:
            self.report.skip(name, "run with --workers-dev to check it")
            return
        host = urllib.parse.urlsplit(self.live.address).netloc
        other = Live(self.workers_dev, **self.live_options)
        same = (other.until("/users/site", lambda answer: answer.status == 200, headers=ACTIVITY).json() or {}).get("id")
        links = (other.get(f"/.well-known/webfinger?resource=acct:{handle}@{host}").json() or {}).get("links") or []
        self.report.check(name, bool(actor.get("id")) and same == actor["id"]
                          and any(link.get("href") == actor["id"] for link in links), f"it gives {same!r}")

    def bluesky(self):
        record = re.compile(r"at://(did:[^/\s]+)/([^/\s]+)/([^/\s]+)")
        answer = self.live.until("/.well-known/site.standard.publication", lambda answer: answer.status == 200)
        found = record.fullmatch(answer.text.strip()) if answer.status == 200 else None
        self.report.check("The site names its Bluesky record", bool(found), f"status {answer.status}")
        value = fetch_record(*found.groups()) if found else None
        self.report.check("The Bluesky record has the site's colors", bool((value or {}).get("basicTheme")),
                          "the record isn't there, or has no basicTheme")

    # ---- Publish 2: changes

    def second_publish(self):
        site, run = self.site, self.run_id
        site.write(PAGE, site.text(PAGE).replace(f"First text {run}", f"Second text {run}"))
        site.write(EVENT, site.text(EVENT).replace("draft: true", "draft: false"))
        config = site.text(CONFIG) or ""
        language = "fr" if (config_value(config, "LANG") or "en").startswith("de") else "de"
        site.write(CONFIG, with_config_value(config, "LANG", language))

        def change(settings):
            settings["typography"] = False
            links = settings.setdefault("fediverse", {}).setdefault("links", [])
            links.append({"name": "Publish check", "value": ME_LINK})

        site.edit_json(SETTINGS, change)
        site.save([PAGE, EVENT, CONFIG, SETTINGS], "change the test content and three settings")

        self.publish("changes")
        check = self.report.check
        page = self.live.shows("/publish-check/", f"Second text {run}")
        check("A changed text replaces the old one",
              f"Second text {run}" in page.text and f"First text {run}" not in page.text, "the old text is still there")
        event = self.live.shows("/events/publish-check/", f"Event {run}")
        check("The event is live when it isn't a draft", has(event, f"Event {run}"), f"status {event.status}")
        check("The list of events has it", has(self.live.shows("/events/", f"Event {run}"), f"Event {run}"),
              "/events/ doesn't have it")
        in_language = re.compile(rf'<html[^>]*\blang="{language}"')
        home = self.live.until("/", lambda answer: in_language.search(answer.text) and ME_LINK in answer.text).text
        check("A new website language is live", bool(in_language.search(home)), f"the home page isn't in {language!r}")
        self.typography(on=False)
        check("A profile link is in the home page",
              any("me" in re.findall(r'rel="([^"]*)"', tag)[0].split() for tag in re.findall(r"<link[^>]+>", home)
                  if ME_LINK in tag and 'rel="' in tag), "no rel=\"me\" link for it")

    # ---- Publishes 3 to 5: personal data

    def personal_data(self):
        site = self.site
        site.write(CONTACT_PAGE, astro_page("Contact check", f"  <p>Write to {EMAIL} please.</p>"))
        site.save([CONTACT_PAGE], "add an email address")
        self.blocked("An email address that isn't yours stops a publish", "/publish-check-contact/")

        site.edit_json(PROFILE, lambda profile: profile.update(email=EMAIL))
        site.save([PROFILE], "put the address in the site's profile")
        self.publish("the address is in the site's profile")
        page = self.live.until("/publish-check-contact/", lambda answer: answer.status == 200)
        self.report.check("The same address in the site's profile doesn't stop it", EMAIL in page.text,
                          f"status {page.status}")

        site.write(PAGE, site.text(PAGE).replace(MAP_LINK, PHONE_LINK))
        site.save([PAGE], "add a phone number")
        self.blocked("A phone number that nobody allowed stops a publish", "/publish-check/", PHONE_LINK)

    def blocked(self, name, path, text=EMAIL):
        print("\n== Publish: must stop", flush=True)
        answer = self.app.publish()
        live = self.live.get(path).text
        self.report.check(name, BLOCKED in answer and text not in live, f"The app said: {answer}")

    # ---- Publish 6: the site as it was

    def last_publish(self):
        self.publish("the site as it was")
        still = [path for path in ["/publish-check/", "/items/publish-check/", "/events/publish-check/"]
                 if self.live.until(path, lambda answer: answer.status == 404).status != 404]
        self.report.check("What you take out isn't live any more", not still, f"still there: {', '.join(still)}")

        def is_as_it_was(answer):
            return answer.status == 200 and ME_LINK not in answer.text and not self.has_color(answer)

        self.report.check("The settings are as they were", is_as_it_was(self.live.until("/", is_as_it_was)),
                          "the home page still has a test value")


def fetch_record(did, collection, key):
    """A public record from the owner's Bluesky server, or None."""
    if did.startswith("did:web:"):
        document = f"https://{did.removeprefix('did:web:')}/.well-known/did.json"
    else:
        document = f"https://plc.directory/{did}"
    services = (fetch(document).json() or {}).get("service") or []
    server = next((s.get("serviceEndpoint") for s in services if str(s.get("id")).endswith("#atproto_pds")), None)
    if not isinstance(server, str) or not server.startswith("https://"):
        return None
    query = urllib.parse.urlencode({"repo": did, "collection": collection, "rkey": key})
    return (fetch(f"{server.rstrip('/')}/xrpc/com.atproto.repo.getRecord?{query}").json() or {}).get("value")


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("package", help="the .anglesite package of the test site")
    parser.add_argument("--app", default="/Applications/Anglesite.app", help="the app to test (default: %(default)s)")
    parser.add_argument("--workers-dev", metavar="ADDRESS",
                        help="the site's workers.dev address, when it also has a domain of its own")
    parser.add_argument("--clean-up", action="store_true",
                        help="only take out what a stopped run left, without a publish")
    options = parser.parse_args(arguments)
    site, report = Site(options.package), Report()
    check = PublishCheck(App(options.app, site.package), site, report, options.workers_dev)
    try:
        if options.clean_up:
            site.check_setup()
            site.put_back()
            print("The test content is out of the site. Publish the site to take it off the live site too.")
            return 0
        if not Path(options.app).is_dir():
            raise CannotRun(f"There is no app at {options.app}.")
        check.run()
    except (CannotRun, ValueError, OSError) as error:
        print(f"\nThe check stopped: {error}\n{check.advice()}", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        print(f"\nStopped. {check.advice()}", file=sys.stderr)
        return 2
    print(f"\n{report.passed} ok, {len(report.failed)} failed, {report.skipped} skipped")
    return 1 if report.failed else 0


if __name__ == "__main__":
    sys.exit(main())
