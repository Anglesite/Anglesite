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
  - the template has a new file: the site gets it, but no new pages, entries or pictures.

It finds the template that the site started from: the commit of Resources/Template with the most
files equal to the site's. The commit that this script makes in the site names the template
("Anglesite-Template: <commit>"), and the next run starts there. --from names it by hand.

package.json gets the same merge, key by key, and package-lock.json goes with it. A site with packages
of its own needs `npm install` after that, which the script says. Nothing is pushed. The site must have no uncommitted changes, and `git revert` undoes the update.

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
# Fewer equal files than this is a site that no template made.
FEWEST_EQUAL = 20
# What scripts/scaffold.sh leaves out of every site.
NOT_IN_SITES = re.compile(
    r"(emdash|packs|integrations|looks)/|public/(fonts|images/theme)/|README\.md$"
    r"|scripts/([^/]*\.test\.ts|scaffold\.sh|themes\.(ts|json)|check-pack\.ts|build-packs\.sh)$")
# Folders where a new template file would show on the site, which is the owner's choice.
SHOWN = ("src/pages/", "src/content/", "public/")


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


def files(entries, emdash):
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
    return site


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
        equal = sum(blobs.get(path) == blob for path, (blob, _) in files(entries, emdash).items())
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
    blobs = {}
    for line in git("ls-tree", "-r", "-z", "HEAD", cwd=site).decode().split("\0"):
        if line:
            info, path = line.split("\t", 1)
            blobs[path] = info.split()[2]

    written, removed, by_hand, install = {}, [], [], False
    target = git("log", "-1", "--format=%H", "HEAD", "--", TEMPLATE).decode().strip()

    # The older name of this setting.
    with open(os.path.join(site, ".site-config"), encoding="utf-8") as file:
        config = file.read()
    if re.search(r"^SITE_DOMAIN=", config, re.M) and not re.search(r"^DOMAIN=", config, re.M):
        written[".site-config"] = (re.sub(r"^SITE_DOMAIN=", "DOMAIN=", config, flags=re.M).encode(), "100644")

    last = re.findall(
        rf"^{TRAILER}: (\w+)$", git("log", f"--grep=^{TRAILER}: ", "-1", "--format=%B", cwd=site).decode(), re.M)
    start = options.start or (last[-1] if last else None)
    if not start:
        start, equal = starting_template(blobs, emdash)
        if equal < FEWEST_EQUAL:
            print(f"Only {equal} files are from a template, so this site is not one of Anglesite's: no file is merged.")
            start = None
    if start:
        print(git("log", "-1", "--format=The site has the template of %cs (%h).", start).decode().strip())
        old, new = files(entries_of(start), emdash), files(entries_of(target), emdash)
        packages = [side.pop("package.json") for side in (old, new)]
        locks = [side.pop("package-lock.json", None) for side in (old, new)]
        if "package.json" in blobs:
            before, after = (git("cat-file", "blob", entry[0]) for entry in packages)
            mine = git("cat-file", "blob", blobs["package.json"], cwd=site)
            values, both = merged_packages(json.loads(mine), json.loads(before), json.loads(after))
            by_hand += [f"package.json ({key})" for key in both]
            if values != json.loads(mine):
                text = json.dumps(values, indent=2, ensure_ascii=False).encode() + b"\n"
                written["package.json"] = (text, "100644")
            if {**values, "name": ""} == {**json.loads(after), "name": ""}:
                if locks[1] and blobs.get("package-lock.json") != locks[1][0]:
                    written["package-lock.json"] = (git("cat-file", "blob", locks[1][0]), "100644")
            elif "package.json" in written:
                install = True
        for path in sorted(old.keys() | new.keys()):
            before, after, mine = old.get(path), new.get(path), blobs.get(path)
            if before == after or (after and mine == after[0]):
                continue
            if before is None and mine is None:
                if not path.startswith(SHOWN):
                    written[path] = (git("cat-file", "blob", after[0]), after[1])
            elif mine is None:
                continue  # The site took this file out.
            elif after is None:
                if mine == before[0]:
                    removed.append(path)
                # Else the file is the site's own now.
            elif before and mine == before[0]:
                written[path] = (git("cat-file", "blob", after[0]), after[1])
            else:
                theirs = git("cat-file", "blob", before[0]) if before else b""
                text = merged(git("cat-file", "blob", mine, cwd=site), theirs, git("cat-file", "blob", after[0]))
                if text is None:
                    by_hand.append(path)
                else:
                    written[path] = (text, after[1])

    for path in written:
        print(f"  {'change' if path in blobs else 'add   '} {path}")
    for path in removed:
        print(f"  remove {path}")
    if by_hand:
        print("Merge these by hand, because the site and the template changed the same lines:")
        for path in by_hand:
            print(f"  {path}")
        print(f"To see the template's changes: git diff {start[:9]} {target[:9]} -- {TEMPLATE}/<file>")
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
        message = "Update the site to the current Anglesite template"
        git("commit", "-q", "-m", message, *(["-m", f"{TRAILER}: {target}"] if start else []), cwd=site)
    if install:
        print("The site has packages of its own: run `npm install` in it, and commit package-lock.json.")
    print(f"{len(written)} files written, {len(removed)} removed, {len(by_hand)} to merge by hand."
          + (" Nothing was changed (--dry-run)." if options.dry_run else ""))
    return 1 if by_hand else 0


if __name__ == "__main__":
    sys.exit(main())
