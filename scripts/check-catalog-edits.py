#!/usr/bin/env python3
"""Stops a pull request that adds, removes or moves texts in a String Catalog by hand.

Usage: check-catalog-edits.py [--base <commit>]

Every feature adds texts, so every feature used to change Localizable.xcstrings, and two pull
requests that put a text between the same two lines conflict. On Dec 31, 2026 that was true for 108
of 231 pairs of open pull requests. The texts come from the code, so nobody has to add them: the app
shows a text that is not in the catalog as it is in the code, and a job collects the new ones from a
full build of the app (CONTRIBUTING.md, "Leave the String Catalogs alone").

So a pull request may change only the translations ("localizations") of texts that are in the catalog
already. This compares each tracked Localizable.xcstrings with its version in the base commit:

- with --base: that commit;
- in a `pull_request` run of GitHub Actions: the first parent of the merge commit that GitHub made
  for the run, which is the commit of the base branch that the pull request was merged with;
- in any other run: nothing, because there is no base to compare with.

The one pull request that may do more comes from the job's own branch, in this repository.
"""
import json
import os
import subprocess
import sys

CATALOG = "Localizable.xcstrings"
UPDATE_BRANCH = "automation/string-catalogs"  # the branch of the job that collects the texts
SHOWN = 10


def git(*args):
    # Not `capture_output`: git's own message must be in the log when it fails.
    return subprocess.run(["git", *args], check=True, stdout=subprocess.PIPE, text=True).stdout


def pull_request():
    """The `pull_request` of this GitHub Actions run, or None."""
    if os.environ.get("GITHUB_EVENT_NAME") != "pull_request":
        return None
    with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as f:
        return json.load(f)["pull_request"]


def merge_base_commit():
    """The base commit of GitHub's merge commit. The checkout has no history, so get one more level."""
    head = git("rev-parse", "HEAD").strip()
    git("fetch", "--quiet", "--no-tags", "--depth=2", "origin", head)
    parents = git("rev-list", "--parents", "--max-count=1", head).split()[1:]
    if len(parents) != 2:
        sys.exit(f"error: {head} is not the merge commit of a pull request, so there is no base to compare with.")
    return parents[0]


def problems(before, after):
    """What `after` changes in `before` other than translations, in words."""
    old, new = before["strings"], after["strings"]
    found = []
    for what, keys in (("added", [k for k in new if k not in old]), ("removed", [k for k in old if k not in new])):
        if keys:
            names = [json.dumps(k, ensure_ascii=False) for k in keys[:SHOWN]]
            more = [f"and {len(keys) - SHOWN} more"] if len(keys) > SHOWN else []
            found.append(f"{len(keys)} text(s) {what}: " + ", ".join(names + more))

    def untranslated(entry):
        return {field: value for field, value in entry.items() if field != "localizations"}

    changed = [k for k in new if k in old and untranslated(new[k]) != untranslated(old[k])]
    if changed:
        names = ", ".join(json.dumps(k, ensure_ascii=False) for k in changed[:SHOWN])
        found.append(f"{len(changed)} comment(s) or state(s) changed (write a comment in the code): {names}")
    if not found and list(old) != list(new):
        found.append("the order of the texts changed")
    return found


def main(args):
    if len(args) == 2 and args[0] == "--base":
        base = args[1]
    elif args:
        sys.exit(__doc__)
    else:
        pr = pull_request()
        if pr is None:
            return 0
        head = pr["head"]
        # `repo` is null when the fork was deleted.
        if head["ref"] == UPDATE_BRANCH and (head["repo"] or {}).get("id") == pr["base"]["repo"]["id"]:
            print(f"✓ this pull request is the one that collects the texts ({UPDATE_BRANCH}).")
            return 0
        base = merge_base_commit()

    failed = False
    for path in git("ls-files", "-z", "--", f"*{CATALOG}").split("\0"):
        # A catalog that is new has nothing to conflict with.
        if not path or not git("ls-tree", "--name-only", base, "--", path):
            continue
        with open(path, encoding="utf-8") as f:
            found = problems(json.loads(git("show", f"{base}:{path}")), json.load(f))
        if found:
            failed = True
            print(f"error: {path} changes more than translations:", file=sys.stderr)
            for problem in found:
                print(f"  {problem}", file=sys.stderr)
    if failed:
        print(
            "\nLeave the String Catalogs as they are on main: the texts are collected from the code "
            'later (CONTRIBUTING.md, "Leave the String Catalogs alone"). To undo the change:\n'
            "  git fetch origin main && git merge origin/main\n"
            f"  git checkout origin/main -- '*{CATALOG}'",
            file=sys.stderr,
        )
        return 1
    print("✓ no texts were added, removed or moved by hand in the String Catalogs.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
