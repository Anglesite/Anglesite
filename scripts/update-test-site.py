#!/usr/bin/env python3
"""Brings a test site, made by an earlier Anglesite, to the website template of this checkout.

Usage: update-test-site.py [--dry-run] [--from <commit>] <site>

<site> is a `.anglesite` package, its Source/ folder, or any clone of a site's repository.

Version 1.0 has not shipped, so the app has no code for sites from earlier versions. The maintainer
runs this script on the test sites instead. It is not part of the app, and it goes away with 1.0.

A site's own files (layouts, pages, styles, config) start as copies of the template's. For each one
the script merges what the template changed since then into the site's copy:

  - the site's copy is unchanged: it gets the template's file, or goes if the template has none now;
  - the site's copy has changes: `git merge-file` puts both together;
  - both changed the same lines: the site's copy stays as it is, and the script lists the file;
  - the template has a new file: the site gets it. It gets a new page or entry only in place of an
    unchanged old one that the template no longer has. An old one with nothing in its place stays.

The style file of the site's theme, and the files of its theme pack, get the same merge.

It finds the template that the site started from: the commit of Resources/Template with the most
files equal to the site's. The commit that this script makes in the site names the template
("Anglesite-Template: <commit>"), and the next run starts there. It also names each file that is left
to merge by hand, and the next run lists it again until the site's copy changes. --from names the
template by hand.

package.json gets the same merge, key by key, and package-lock.json goes with it. A site with packages
of its own needs `npm install` after that, which the script says. Nothing is pushed. The site must
have no uncommitted changes, and `git revert` undoes the update.

Exits 0 when everything went in, 1 when files are left to merge by hand, and 2 when it did nothing.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEMPLATE = "Resources/Template"
TRAILER = "Anglesite-Template"
UNMERGED = "Anglesite-Unmerged"
LOOK = "src/styles/look.css"
# Fewer equal files than this is a site that no template made.
FEWEST_EQUAL = 20
# What scripts/scaffold.sh leaves out of every site.
NOT_IN_SITES = re.compile(
    r"(emdash|packs|integrations|looks)/|public/(fonts|images/theme)/"
    r"|scripts/([^/]*\.test\.ts|scaffold\.sh|themes\.(ts|json)|check-pack\.ts|build-packs\.sh)$")
# A new page or entry would show on the site, which is the owner's choice.
SHOWN = re.compile(r"src/content/|src/pages/.*\.(astro|mdx?|html)$")


def stop(message):
    print(f"update-test-site.py: {message}", file=sys.stderr)
    sys.exit(2)


def git(*arguments, cwd=REPO, check=True):
    result = subprocess.run(["git", *arguments], cwd=cwd, capture_output=True)
    if check and result.returncode:
        stop(f"git {arguments[0]} in {cwd}: {result.stderr.decode().strip()}")
    return result.stdout


def entries_of(commit):
    """The template at `commit`: path in the template -> (blob, mode)."""
    entries = {}
    for line in git("ls-tree", "-r", "-z", f"{commit}:{TEMPLATE}").decode().split("\0"):
        if line:
            info, path = line.split("\t", 1)
            mode, _, blob = info.split()
            entries[path] = (blob, mode)
    return entries


def not_in_new_sites(entries):
    """The pages that scaffold.sh leaves out of a new site. The app adds one when a site needs it."""
    patterns = re.findall(r"--exclude='/(src/[^']+)'", contents_of(entries.get("scripts/scaffold.sh")).decode())
    parts = (re.escape(pattern).replace(r"\*", "[^/]*") + ("" if pattern.endswith("/") else "$") for pattern in patterns)
    return re.compile("|".join(parts) or "(?!)")


def place_of(path):
    """The collection of an entry, or a page's path without its extension."""
    return os.path.dirname(path) if path.startswith("src/content/") else os.path.splitext(path)[0]


def contents_of(entry):
    """The contents of a file of the template, nothing for one that isn't there."""
    return git("cat-file", "blob", entry[0]) if entry else b""


def look_of(entries, contents):
    """The path of the theme's style file that has the same name in its first line, or None."""
    name = contents.split(b":")[0]
    return next((path for path in entries if re.match(r"looks/[^/]+\.css$", path)
                 and name.startswith(b"/* ") and contents_of(entries[path]).split(b":")[0] == name), None)


def pack_of(entries, blobs):
    """The theme pack that the site has, from the license that comes with it, or None."""
    return next((path.split("/")[1] for path, entry in entries.items()
                 if re.match(r"packs/[^/]+/LICENSE$", path) and entry[0] == blobs.get("THEME-LICENSE")), None)


def files(entries, emdash, pack=None):
    """The files of a new site from that template: path in the site -> (blob, mode)."""
    site = {path: entry for path, entry in entries.items() if not NOT_IN_SITES.match(path)}
    if emdash:
        # What SiteScaffolder does for an EmDash site: no entries, and the overlay on top.
        site = {path: entry for path, entry in site.items() if not path.startswith("src/content/")}
        if "astro.config.ts" in site:
            site["astro.anglesite.config.ts"] = site.pop("astro.config.ts")
        for path, entry in sorted(entries.items()):
            folder, _, rest = path.partition("/")
            if folder == "emdash" and rest != "README.md" and not rest.startswith("first-pages/"):
                site[rest] = entry
        for path, entry in entries.items():
            if path.startswith("emdash/first-pages/"):
                site[path.replace("emdash/first-pages/", "src/", 1)] = entry
    if pack:
        # What PackApplier does.
        for path, entry in entries.items():
            if path.startswith(f"packs/{pack}/src/"):
                site[path[len(f"packs/{pack}/"):]] = entry
        if f"packs/{pack}/LICENSE" in entries:
            site["THEME-LICENSE"] = entries[f"packs/{pack}/LICENSE"]
    return site


def last_update(site):
    """This script's last commit in the site that no later commit reverted, and its message."""
    def is_undone(commit):
        later = git("log", "--fixed-strings", f"--grep=This reverts commit {commit}", "--format=%H", cwd=site)
        return any(not is_undone(revert) for revert in later.decode().split())

    for commit in git("log", f"--grep=^{TRAILER}: ", "--format=%H", cwd=site).decode().split():
        message = git("log", "-1", "--format=%B", commit, cwd=site).decode()
        # A revert quotes no trailer, so each of these is an update.
        if re.search(rf"^{TRAILER}: \w+$", message, re.M) and not is_undone(commit):
            return commit, message
    return None, ""


def blobs_of(site, commit):
    """The files of the site at `commit`: path -> blob."""
    lines = git("ls-tree", "-r", "-z", commit, cwd=site).decode().split("\0")
    return {line.split("\t", 1)[1]: line.split()[2] for line in lines if line}


def starting_template(blobs, emdash):
    """The commit whose template has the most files equal to the site's, the newest of several."""
    history = git("log", "--reverse", "--first-parent", "--diff-merges=first-parent", "--raw", "--no-abbrev",
                  "--no-renames", "-z", "--format=commit %H", "HEAD", "--", TEMPLATE).decode()
    entries, best, most = {}, None, 0
    for change in history.split("commit ")[1:]:
        fields = change.split("\0")
        commit, fields = fields[0], [field.lstrip("\n") for field in fields[1:] if field.strip()]
        for info, path in zip(fields[::2], fields[1::2]):
            _, mode, _, blob, _ = info.split()
            path = path[len(TEMPLATE) + 1:]
            if int(mode, 8):
                entries[path] = (blob, mode)
            else:
                entries.pop(path, None)
        equal = sum(blobs.get(path) == blob for path, (blob, _) in files(entries, emdash, pack_of(entries, blobs)).items())
        equal += any(path.startswith("looks/") and blob == blobs.get(LOOK) for path, (blob, _) in entries.items())
        if equal >= most:
            best, most = commit, equal
    return best, most


def merged(mine, old, new):
    """The site's text with the template's changes, or None when both changed the same lines."""
    with tempfile.TemporaryDirectory() as folder:
        paths = []
        for name, contents in (("site", mine), ("old", old), ("new", new)):
            paths.append(os.path.join(folder, name))
            with open(paths[-1], "wb") as file:
                file.write(contents)
        result = subprocess.run(["git", "merge-file", "-p", *paths], capture_output=True)
        return result.stdout if result.returncode == 0 else None


def merged_packages(mine, old, new):
    """The same for package.json, by key: (the values, the keys that both changed)."""
    result, both = {}, []
    for key in [*new, *(key for key in mine if key not in new)]:
        values = [side.get(key) for side in (mine, old, new)]
        if all(isinstance(value, dict) for value in values if value is not None) and values[0] and values[2]:
            value, inside = merged_packages(values[0], values[1] or {}, values[2])
            if "ependencies" in key and value.keys() != values[2].keys():
                value = dict(sorted(value.items()))
            both += [f"{key}.{name}" for name in inside]
        elif values[0] == values[1]:
            value = values[2]
        else:
            value = values[0]
            if values[2] not in (values[0], values[1]) and key != "name":
                both.append(key)
        if value is not None:
            result[key] = value
    return result, both


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--dry-run", action="store_true", help="say what would change, and change nothing")
    parser.add_argument("--from", dest="start", metavar="<commit>", help="the template that the site has now")
    parser.add_argument("site")
    options = parser.parse_args()

    site = os.path.abspath(options.site)
    if os.path.isdir(os.path.join(site, "Source")):
        site = os.path.join(site, "Source")
    if not os.path.exists(os.path.join(site, ".site-config")):
        stop(f"{site} is not an Anglesite site: it has no .site-config")
    if os.path.realpath(git("rev-parse", "--show-toplevel", cwd=site).decode().strip()) != os.path.realpath(site):
        stop(f"{site} is not the top folder of a git repository")
    if git("status", "--porcelain", cwd=site).strip():
        stop(f"{site} has uncommitted changes. Commit them first.")

    emdash = os.path.exists(os.path.join(site, "astro.anglesite.config.ts"))
    blobs = blobs_of(site, "HEAD")

    written, removed, by_hand, install = {}, [], {}, False
    target = git("log", "-1", "--format=%H", "HEAD", "--", TEMPLATE).decode().strip()

    # The older name of this setting.
    with open(os.path.join(site, ".site-config"), encoding="utf-8") as file:
        config = file.read()
    if re.search(r"^SITE_DOMAIN=", config, re.M) and not re.search(r"^DOMAIN=", config, re.M):
        written[".site-config"] = (re.sub(r"^SITE_DOMAIN=", "DOMAIN=", config, flags=re.M).encode(), "100644")

    update, message = last_update(site)
    start = options.start or (re.findall(rf"^{TRAILER}: (\w+)$", message, re.M)[-1] if update else None)
    # A file that was left, and that is still the same, was not merged: its template is the older one.
    unmerged = {}
    if update and not options.start:
        then = blobs_of(site, update)
        for commit, path in re.findall(rf"^{UNMERGED}: (\w+) (.+)$", message, re.M):
            if path in blobs and blobs[path] == then.get(path):
                unmerged[path] = commit
    if not start:
        start, equal = starting_template(blobs, emdash)
        if equal < FEWEST_EQUAL:
            print(f"Only {equal} files are from a template, so this site is not one of Anglesite's: no file is merged.")
            start = None
    if start:
        print(git("log", "-1", "--format=The site has the template of %cs (%h).", start).decode().strip())
        now = entries_of(target)

        def site_files(commit):
            """The files that the site got from the template at `commit`, with its theme's own."""
            then = entries_of(commit)
            pack = pack_of(then, blobs)
            both = files(then, emdash, pack), files(now, emdash, pack)
            look = LOOK in blobs and look_of(then, git("cat-file", "blob", blobs[LOOK], cwd=site))
            if look:
                for side, entries in zip(both, (then, now)):
                    side[LOOK] = entries.get(look, then[look])
                # The pictures that the theme's file uses.
                for path in re.findall(r"/(images/theme/[\w./-]+)", contents_of(both[1][LOOK]).decode()):
                    for side, entries in zip(both, (then, now)):
                        if f"public/{path}" in entries:
                            side[f"public/{path}"] = entries[f"public/{path}"]
            return both

        old, new = site_files(start)
        for path, commit in unmerged.items():
            earlier = site_files(commit)[0]
            if path in earlier:
                old[path] = earlier[path]
        rarely = not_in_new_sites(now)
        packages = [side.pop("package.json") for side in (old, new)]
        locks = [side.pop("package-lock.json", None) for side in (old, new)]
        if "package.json" in blobs:
            before, after = map(contents_of, packages)
            mine = git("cat-file", "blob", blobs["package.json"], cwd=site)
            values, both = merged_packages(json.loads(mine), json.loads(before), json.loads(after))
            if both:
                by_hand["package.json"] = [f"package.json ({key})" for key in both]
            if values != json.loads(mine):
                text = json.dumps(values, indent=2, ensure_ascii=False).encode() + b"\n"
                written["package.json"] = (text, "100644")
            if {**values, "name": ""} == {**json.loads(after), "name": ""}:
                if locks[1] and blobs.get("package-lock.json") != locks[1][0]:
                    written["package-lock.json"] = (git("cat-file", "blob", locks[1][0]), "100644")
            elif "package.json" in written:
                install = True
        # The unchanged pages and entries that the template no longer has, each with what came in its place:
        # a page with the same address, or the new entries of the same collection.
        instead, left = {}, []
        for path in sorted(old.keys() - new.keys()):
            if SHOWN.match(path) and blobs.get(path) == old[path][0]:
                found = [other for other in sorted(new.keys() - old.keys())
                         if SHOWN.match(other) and not rarely.match(other) and place_of(other) == place_of(path)]
                if found:
                    instead[path] = found
                else:
                    left.append(path)
        replacements = {path for found in instead.values() for path in found}
        for path in sorted(old.keys() | new.keys()):
            before, after, mine = old.get(path), new.get(path), blobs.get(path)
            if before == after or (after and mine == after[0]):
                continue
            if before is None and mine is None:
                if path in replacements or not (SHOWN.match(path) or rarely.match(path)):
                    written[path] = (contents_of(after), after[1])
            elif mine is None:
                continue  # The site took this file out.
            elif after is None:
                if mine == before[0] and path not in left:
                    removed.append(path)
                # Else the file is the site's own now.
            elif before and mine == before[0]:
                written[path] = (contents_of(after), after[1])
            else:
                text = merged(git("cat-file", "blob", mine, cwd=site), contents_of(before), contents_of(after))
                if text is None:
                    by_hand[path] = [path]
                else:
                    written[path] = (text, after[1])

    # Git doesn't tell of a file that the site ignores, and it couldn't bring that file back.
    hidden = [path for path in written if path not in blobs and os.path.lexists(os.path.join(site, path))]
    if hidden:
        stop(f"the site ignores these files, and the template has its own. Move them first: {', '.join(hidden)}")

    for path in written:
        print(f"  {'change' if path in blobs else 'add   '} {path}")
    for path in removed:
        print(f"  remove {path}")
    if by_hand:
        print("Merge these by hand, because the site and the template changed the same lines:")
        for path, names in by_hand.items():
            for name in names:
                print(f"  {name}, from the template of {unmerged.get(path, start)[:9]}")
        print(f"To see the template's changes: git diff <that template> {target[:9]} -- {TEMPLATE}/<file>")
    if start and left:
        print("The template no longer has these pages and entries. They stay in the site:")
        for path in left:
            print(f"  {path}")
    if not options.dry_run and (written or removed):
        for path, (contents, mode) in written.items():
            file = os.path.join(site, path)
            os.makedirs(os.path.dirname(file), exist_ok=True)
            with open(file, "wb") as handle:
                handle.write(contents)
            os.chmod(file, 0o755 if mode == "100755" else 0o644)
        for path in removed:
            os.remove(os.path.join(site, path))
        git("add", "-A", "--", *written, *removed, cwd=site)
        trailers = [f"{TRAILER}: {target}"] + [f"{UNMERGED}: {unmerged.get(path, start)} {path}" for path in by_hand]
        git("commit", "-q", "-m", "Update the site to the current Anglesite template",
            *(["-m", "\n".join(trailers)] if start else []), cwd=site)
    if install:
        print("The site has packages of its own: run `npm install` in it, and commit package-lock.json.")
    print(f"{len(written)} files written, {len(removed)} removed, {sum(map(len, by_hand.values()))} to merge by hand."
          + (" Nothing was changed (--dry-run)." if options.dry_run else ""))
    return 1 if by_hand else 0


if __name__ == "__main__":
    sys.exit(main())
