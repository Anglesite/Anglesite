#!/usr/bin/env python3
"""Puts the texts that the nightly build collected in a pull request, and merges it when CI passes.

Usage: open-string-catalog-pr.py <owner/repo> <folder>

The last job of .github/workflows/macos-selfhosted-nightly.yml runs this in a checkout of `main`, with
GH_TOKEN. <folder> is what scripts/sync-string-catalogs.sh wrote on the Mac: the new catalogs, each
with its path in the repository, and `commit`, the commit that was built.

It opens no pull request when nothing changed, or when a catalog changed on `main` after the build:
then the next night has both. It always uses the same branch, so there is never more than one.

GitHub holds back the `pull_request` runs of a branch that a workflow pushed, and it does not count
the checks of a run that a workflow started. So this starts CI itself, waits for it, and reports the
result as a commit status, as scripts/merge-dependabot-prs.py does for Dependabot.
"""
import importlib.util
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path

BRANCH = "automation/string-catalogs"  # scripts/check-catalog-edits.py has the same name
CATALOGS = ["Sources/AnglesiteApp/Localizable.xcstrings", "Sources/AnglesiteMobile/Localizable.xcstrings"]
TITLE = "chore(l10n): collect the app's new texts"
BOT = ("github-actions[bot]", "41898282+github-actions[bot]@users.noreply.github.com")
WAIT, PAUSE = 150 * 60, 60  # seconds: the Mac jobs can have to wait for other pull requests

# The GitHub calls, and the name of the required check.
_spec = importlib.util.spec_from_file_location(
    "merge_dependabot_prs", Path(__file__).resolve().parent / "merge-dependabot-prs.py")
github = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(github)


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout.strip()


def compare(before, after):
    """(added texts, removed texts, what is wrong) between two versions of a catalog."""
    old, new = before["strings"], after["strings"]
    added = [key for key in new if key not in old]
    removed = [key for key in old if key not in new]
    wrong = [f"the translations of {json.dumps(key, ensure_ascii=False)} changed" for key in old
             if key in new and old[key].get("localizations") and
             not translations(old[key]).items() <= translations(new[key]).items()]
    wrong += [f"{json.dumps(key, ensure_ascii=False)} was removed with its translations" for key in removed
              if set(old[key].get("localizations", {})) - {before["sourceLanguage"]}]
    return added, removed, wrong


def translations(entry):
    return {language: json.dumps(value, sort_keys=True) for language, value in entry.get("localizations", {}).items()}


def pull_request_text(changes, built):
    def texts(keys):
        shown = [f"- {json.dumps(key, ensure_ascii=False)}".replace("`", "'") for key in keys]
        return "\n".join(["```text", *shown, "```"])

    parts = [
        "## Summary\n",
        "These texts are in the app's code, and not yet in the String Catalogs. With this, they can be "
        "translated. The nightly build of the Mac collected them, and nobody wrote this by hand "
        "(`CONTRIBUTING.md` ▸ \"Leave the String Catalogs alone\"). It merges by itself when CI passes.\n",
        f"Built from {built}.\n",
    ]
    for path, (added, removed) in changes.items():
        for what, keys in (("new", added), ("no longer in the code", removed)):
            if keys:
                parts.append(f"<details>\n<summary>{path}: {len(keys)} {what}</summary>\n\n{texts(keys)}\n\n</details>\n")
    parts += [
        "## Paired PR check\n",
        "- [x] This change is **self-contained** to `Anglesite/Anglesite`.\n",
        "## Test plan\n",
        "- [x] The nightly built both apps from this code",
    ]
    return "\n".join(parts)[:60000]  # GitHub's limit is 65536 characters


def update_pull_request(repo, body):
    """Opens the pull request, or gives the open one the new text. Returns it."""
    owner = repo.split("/")[0]
    found = github.api(f"repos/{repo}/pulls?state=open&base=main&head={owner}:{BRANCH}")
    if found:
        return github.api(f"repos/{repo}/pulls/{found[0]['number']}", "-X", "PATCH", "-f", f"body={body}")
    return github.api(f"repos/{repo}/pulls", "-f", f"title={TITLE}", "-f", f"head={BRANCH}",
                      "-f", "base=main", "-f", f"body={body}")


def wait_for_ci(repo, head, now=time.monotonic, sleep=time.sleep):
    """The page of the passed required check on `head`, or an exit that says what is wrong."""
    end = now() + WAIT
    while now() < end:
        checks = [c for c in github.pages(f"repos/{repo}/commits/{head}/check-runs", "check_runs")
                  if c["name"] == github.REQUIRED_CHECK and c["status"] == "completed"]
        if checks:
            check = max(checks, key=lambda c: c["started_at"] or "")
            if check["conclusion"] != "success":
                sys.exit(f"::error::CI did not pass ({check['conclusion']}): {check['html_url']}")
            return check["html_url"]
        sleep(PAUSE)
    sys.exit(f"::error::CI was not complete after {WAIT // 60} minutes. The next night tries again.")


def main(repo, folder):
    built = (folder / "commit").read_text(encoding="utf-8").strip()
    if git("rev-parse", "HEAD") != built:
        git("fetch", "--quiet", "--no-tags", "--depth=1", "origin", built)
        if git("diff", "--name-only", built, "HEAD", "--", *CATALOGS):
            print("A catalog changed on main after the build. The next night collects the texts.")
            return

    changes, wrong = {}, []
    for path in CATALOGS:
        with open(path, encoding="utf-8") as f, open(folder / path, encoding="utf-8") as g:
            added, removed, problems = compare(json.load(f), json.load(g))
        wrong += [f"{path}: {problem}" for problem in problems]
        changes[path] = (added, removed)
        shutil.copyfile(folder / path, path)
    if wrong:
        sys.exit("::error::The Mac changed translations, so nothing is committed: " + "; ".join(wrong[:10]))
    if not git("diff", "--name-only", "--", *CATALOGS):
        print("The catalogs have all texts already.")
        return

    base = git("rev-parse", "HEAD")
    count = sum(len(added) for added, _ in changes.values())
    git("checkout", "--quiet", "-B", BRANCH)
    git("add", "--", *CATALOGS)
    git("-c", f"user.name={BOT[0]}", "-c", f"user.email={BOT[1]}", "commit", "--quiet", "-m", TITLE,
        "-m", "Collected by .github/workflows/macos-selfhosted-nightly.yml from a full build of both apps.")
    git("push", "--quiet", "--force", "origin", BRANCH)
    head = git("rev-parse", "HEAD")
    try:
        pr = update_pull_request(repo, pull_request_text(changes, built))
    except github.APIError as error:
        sys.exit(f"::error::The texts are on the branch {BRANCH}, but there is no pull request: {error} "
                 "See docs/ci-troubleshooting.md, \"The pull request with the app's texts\".")
    print(f"{pr['html_url']}: {count} new texts")

    github.api(f"repos/{repo}/actions/workflows/ci.yml/dispatches", "-f", f"ref={BRANCH}")
    run = wait_for_ci(repo, head)

    pr = github.api(f"repos/{repo}/pulls/{pr['number']}")
    if pr["draft"] or github.HOLD_LABEL in [label["name"] for label in pr["labels"]]:
        print("CI passed, but a person holds the pull request.")
        return
    github.report(repo, head, run)
    # `sha` makes GitHub refuse when the branch moved. The ruleset applies as for a person.
    github.api(f"repos/{repo}/pulls/{pr['number']}/merge", "-X", "PUT", "-f", "merge_method=squash", "-f", f"sha={head}")
    print("Merged.")
    # GitHub starts no push workflow for a merge made with a workflow's own token.
    github.api(f"repos/{repo}/actions/workflows/ci.yml/dispatches", "-f", "ref=main", "-f", f"inputs[base]={base}")


if __name__ == "__main__":
    main(sys.argv[1], Path(sys.argv[2]))
