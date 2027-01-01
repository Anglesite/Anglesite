#!/usr/bin/env python3
"""Merges the Dependabot pull requests that are ready, and lists what needs a person.

Usage: merge-dependabot-prs.py <owner/repo> [--dry-run]

.github/workflows/dependabot-nightly.yml runs this every night. See docs/ci-troubleshooting.md ▸
"Dependabot nightly" for the rules in words. `assess` holds them all; the rest is GitHub API calls
through `gh`, with GH_TOKEN.

The repository is public, and so are this script's output and the issue it writes. For the security
reports it therefore prints a count and a link, never a package, a file or a severity.

Exits 1 when something could not be read, so a broken check shows as a red run.
"""
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timedelta, timezone

ISSUE_TITLE = "Dependabot and security reports: these need a person"
REQUIRED_CHECK = "CI required checks"  # the `Main` ruleset's required check
CODE_SCAN = "CodeQL"  # in a workflow of its own, so the required check does not wait for it
IGNORED_CHECK = "Linux (Flatpak manifest + AnglesiteLinux)"  # non-blocking by design, see ci.yml
HOLD_LABEL = "🚫 Blocked"
DEPENDABOT = "dependabot[bot]"
# What dependabot-attributions.yml may commit to a Dependabot branch, and nothing else.
MANIFESTS = re.compile(r"Resources/Attributions/[\w-]+\.json|scripts/attributions-overrides\.json")
PATIENCE = timedelta(days=2)  # a PR that waits by itself for longer than this needs a look

MERGE, WAIT, PERSON = "merge", "wait", "person"


def is_major(pr, commits):
    """True, False, or None when Dependabot does not say and the title does not show it."""
    message = "\n".join(c["message"] for c in commits if c["author"] == DEPENDABOT)
    kinds = re.findall(r"^\s*update-type: version-update:semver-(\w+)", message, re.M)
    names = re.findall(r"^\s*(?:- )?dependency-name: ", message, re.M)
    if "major" in kinds:
        return True
    if names and len(kinds) == len(names):
        return False
    # Dependabot gives no update-type for an indirect package, such as in a security update.
    versions = re.search(r" from v?(\d+)\S* to v?(\d+)", pr["title"])
    if len(names) == 1 and versions:
        return versions[1] != versions[2]
    return None


def assess(pr, commits, files, checks, now, merge_majors=False):
    """What to do with one open Dependabot PR: (MERGE | WAIT | PERSON, reason).

    pr: number, title, draft, labels, mergeable. commits: author, verified, message, date, files,
    oldest first. files: paths the PR changes. checks: name, status, conclusion, started_at, and
    head, false for a check of Dependabot's commit when regenerated manifests came after it.
    """
    if HOLD_LABEL in pr["labels"]:
        return PERSON, f"it has the label {HOLD_LABEL}"
    if pr["draft"]:
        return PERSON, "it is a draft"

    regenerated = False
    for c in commits:
        # `author` is only as good as the signature: anyone who can push can write any name.
        if c["author"] == DEPENDABOT and c["verified"]:
            continue
        if c["author"] == "github-actions[bot]" and all(MANIFESTS.fullmatch(f) for f in c["files"]):
            regenerated = True
            continue
        return PERSON, "it has a commit that is not from Dependabot"
    if any(f.startswith(".github/workflows/") for f in files):
        return PERSON, "it changes a workflow file, and GitHub does not let a workflow merge that"

    major = is_major(pr, commits)
    if major and not merge_majors:
        return PERSON, "it has a new major version"
    if major is None:
        return PERSON, "Dependabot does not say how large the update is"

    verdict = _state(pr, checks, regenerated)
    age = now - datetime.fromisoformat(commits[-1]["date"])
    if verdict[0] == WAIT and age > PATIENCE:
        return PERSON, f"{verdict[1]}, for more than {PATIENCE.days} days"
    return verdict


def _state(pr, checks, regenerated):
    if pr["mergeable"] is False:
        if regenerated:  # Dependabot stops its own rebases once someone else commits to the branch
            return PERSON, "it has a conflict with main. Comment `@dependabot recreate` on it"
        return WAIT, "it has a conflict with main that Dependabot has not corrected yet"
    if pr["mergeable"] is None:
        return WAIT, "GitHub has not said if it has a conflict"

    latest = {}
    for check in sorted(checks, key=lambda c: c["started_at"] or ""):
        if check["head"] or check["name"] != REQUIRED_CHECK:
            latest[check["name"]] = check
    required, scan = latest.get(REQUIRED_CHECK), latest.get(CODE_SCAN)
    if required and required["status"] == "completed" and required["conclusion"] != "success":
        return PERSON, "its checks failed"
    if not required or not scan or any(c["status"] != "completed" for c in latest.values()):
        return WAIT, "its checks are not complete"
    if scan["conclusion"] not in ("success", "neutral"):
        return PERSON, "the code scan did not pass"
    # Checks that the ruleset does not require, such as Windows: red there needs a person's look.
    red = [name for name, c in latest.items()
           if name != IGNORED_CHECK and c["conclusion"] in ("failure", "timed_out", "startup_failure")]
    if red:
        return PERSON, f"a check that is not required did not pass ({', '.join(sorted(red))})"
    return MERGE, "ready"


def issue_body(repo, held, reports, main_red):
    """The tracking issue's text, or None when nobody needs to do anything. The same facts give the
    same text, so that the issue gets a new comment only when something changed."""
    lines = []
    if main_red:
        lines += [f"**No PR was merged, because CI on `main` failed:** {main_red}", ""]
    if held:
        lines += ["**Dependabot PRs that the nightly check did not merge**", ""]
        lines += [f"- #{number}: {reason}." for number, reason in held] + [""]
    if any(count != 0 for _, _, count in reports):
        lines += ["**Open security reports** (only maintainers can open these pages)", ""]
        lines += [f"- [{name}]({url}): {count if count is not None else 'could not be read'}"
                  for name, url, count in reports] + [""]
    if not lines:
        return None
    return "\n".join(lines + [
        "The nightly check writes this text again when it changes, and closes this issue when nothing"
        " is left. It cannot read secret scanning or privately reported problems: look at the"
        f" [Security page](https://github.com/{repo}/security) for those."
        f" Rules: [Dependabot nightly](https://github.com/{repo}/blob/main/docs/ci-troubleshooting.md#dependabot-nightly).",
    ])


class APIError(Exception):
    pass


def api(path, *args):
    done = subprocess.run(["gh", "api", path, *args], capture_output=True, text=True)
    if done.returncode:
        try:
            message = json.loads(done.stdout)["message"]
        except (ValueError, KeyError, TypeError):
            message = done.stderr.strip() or "gh failed"
        raise APIError(" ".join(message.split()))
    return json.loads(done.stdout) if done.stdout.strip() else None


def pages(path, key=None):
    found, page, joint = [], 1, "&" if "?" in path else "?"
    while True:
        batch = api(f"{path}{joint}per_page=100&page={page}")
        batch = batch[key] if key else batch
        found += batch
        if len(batch) < 100:
            return found
        page += 1


def look(repo, number, merge_majors):
    """Reads one PR and assesses it. Returns (verdict, reason, head commit, CI run to report).

    The last is the page of the passed required check when GitHub will not count it by itself: see
    `report`. Otherwise None.
    """
    for _ in range(6):  # GitHub works out `mergeable` after the first request for it
        pr = api(f"repos/{repo}/pulls/{number}")
        if pr["mergeable"] is not None:
            break
        time.sleep(5)
    head = pr["head"]["sha"]
    commits = [{
        "sha": c["sha"],
        "author": (c["author"] or {}).get("login"),
        "verified": c["commit"]["verification"]["verified"],
        "message": c["commit"]["message"],
        "date": c["commit"]["committer"]["date"],
        "files": [f["filename"] for f in api(f"repos/{repo}/commits/{c['sha']}").get("files", [])],
    } for c in pages(f"repos/{repo}/pulls/{number}/commits")]
    facts = {"number": number, "title": pr["title"], "draft": pr["draft"],
             "labels": [label["name"] for label in pr["labels"]], "mergeable": pr["mergeable"]}
    files = [f["filename"] for f in pages(f"repos/{repo}/pulls/{number}/files")]
    checks = [{**c, "head": True} for c in pages(f"repos/{repo}/commits/{head}/check-runs", "check_runs")]
    # GitHub holds back CodeQL on a commit that a workflow pushed, until a person approves it. The
    # regenerated manifests hold nothing that it scans, so its result on Dependabot's own commit
    # counts. So does any other check that did not run again on the new commit.
    own = [c["sha"] for c in commits if c["author"] == DEPENDABOT]
    run = None
    if own and own[-1] != head:
        required = [c for c in checks if c["name"] == REQUIRED_CHECK]
        run = max(required, key=lambda c: c["started_at"] or "")["html_url"] if required else None
        checks += [{**c, "head": False}
                   for c in pages(f"repos/{repo}/commits/{own[-1]}/check-runs", "check_runs")]
    return *assess(facts, commits, files, checks, datetime.now(timezone.utc), merge_majors), head, run


def report(repo, head, run):
    """Reports a passed CI run on `head` as a commit status with the required check's name.

    dependabot-attributions.yml starts CI with workflow_dispatch, because GitHub holds back the
    `pull_request` run of a commit that a workflow pushed. But GitHub does not count the checks of a
    dispatched run for the ruleset, only a commit status. Call this only for a commit that `assess`
    found ready: by then the run passed on this same commit, and the PR changes no workflow file.
    """
    api(f"repos/{repo}/statuses/{head}", "-f", "state=success", "-f", f"context={REQUIRED_CHECK}",
        "-f", f"target_url={run}", "-f", "description=Passed in the run that a workflow started")


def is_merged(repo, number):
    try:
        return bool(api(f"repos/{repo}/pulls/{number}").get("merged"))
    except APIError:
        return False  # it is then listed, and the next night corrects the list


def count_reports(repo):
    """[(name, private page, open count or None when unreadable)]"""
    reports = []
    for name, endpoint, page in (("Dependabot alerts", "dependabot/alerts", "security/dependabot"),
                                 ("Code scanning", "code-scanning/alerts", "security/code-scanning")):
        try:
            # Dependabot alerts have no page numbers, and a count above 100 changes nothing.
            found = api(f"repos/{repo}/{endpoint}?state=open&per_page=100")
            count = "100 or more" if len(found) == 100 else len(found)
        except APIError as error:
            print(f"::error::{name} could not be read: {error}")
            count = None
        reports.append((name, f"https://github.com/{repo}/{page}", count))
    return reports


def update_issue(repo, body):
    found = [i for i in pages(f"repos/{repo}/issues?state=open&labels=dependencies")
             if i["title"] == ISSUE_TITLE and "pull_request" not in i]
    if not found:
        if body:
            api(f"repos/{repo}/issues", "-f", f"title={ISSUE_TITLE}", "-f", f"body={body}",
                "-f", "labels[]=dependencies")
        return
    issue = f"repos/{repo}/issues/{found[0]['number']}"
    if not body:
        api(f"{issue}/comments", "-f", "body=Nothing is left to do.")
        api(issue, "-X", "PATCH", "-f", "state=closed")
    elif body.split() != (found[0]["body"] or "").split():
        api(issue, "-X", "PATCH", "-f", f"body={body}")
        # An edit sends no notification; a comment does.
        api(f"{issue}/comments", "-f", "body=The list changed. The text at the top is the current one.")


def main():
    repo, dry_run = sys.argv[1], "--dry-run" in sys.argv[2:]
    merge_majors = os.environ.get("MERGE_MAJOR_VERSIONS") == "true"

    main_head = api(f"repos/{repo}/commits/main")["sha"]
    # A fork's own `main` has the same branch name, so leave out the runs of pull requests. A run
    # that a newer merge replaced is "cancelled" and says nothing about main.
    runs = [r for r in api(f"repos/{repo}/actions/workflows/ci.yml/runs?branch=main&per_page=100")["workflow_runs"]
            if r["event"] != "pull_request" and r["conclusion"] != "cancelled"]
    last = next((r for r in runs if r["status"] == "completed"), None)
    main_red = last["html_url"] if last and last["conclusion"] != "success" else None
    if main_red:
        print(f"CI on main failed, so nothing is merged: {main_red}")

    held, merged, unread = [], [], False
    try:
        for pr in pages(f"repos/{repo}/pulls?state=open&base=main&sort=created&direction=asc"):
            same_repo = pr["head"]["repo"] and pr["head"]["repo"]["id"] == pr["base"]["repo"]["id"]
            if pr["user"]["login"] != DEPENDABOT or not same_repo:
                continue
            number = pr["number"]
            try:
                verdict, reason, head, run = look(repo, number, merge_majors)
            except APIError as error:
                print(f"::error::#{number} could not be read: {error}")
                held.append((number, "it could not be read"))
                unread = True
                continue
            if verdict == MERGE and not dry_run and not main_red:
                try:
                    if run:
                        report(repo, head, run)
                    # `sha` makes GitHub refuse if the branch moved after the look above. The ruleset
                    # still applies: GitHub also refuses while a review thread is open, for example.
                    api(f"repos/{repo}/pulls/{number}/merge", "-X", "PUT", "-f", "merge_method=squash", "-f", f"sha={head}")
                    merged.append(number)
                    verdict = "merged"
                except APIError as error:
                    # With auto-merge on, GitHub can merge the PR as soon as it has the status.
                    if run and is_merged(repo, number):
                        verdict = "merged"
                    else:
                        verdict, reason = PERSON, f"GitHub refused the merge ({str(error).rstrip('.')})"
            print(f"#{number}: {verdict} ({reason})")
            if verdict == PERSON:
                held.append((number, reason))
    finally:
        # GitHub starts no push workflow for a merge made with a workflow's own token, so start CI
        # on `main`: for this run's merges, or when an earlier night could not start it. Compare
        # with the last commit that passed, because this run can replace a waiting one.
        if not dry_run and (merged or not any(r["head_sha"] == main_head for r in runs)):
            base = next((r["head_sha"] for r in runs if r["conclusion"] == "success"), main_head)
            api(f"repos/{repo}/actions/workflows/ci.yml/dispatches", "-f", "ref=main", "-f", f"inputs[base]={base}")

    reports = count_reports(repo)
    body = issue_body(repo, held, reports, main_red)
    if dry_run:
        print(f"\nThe issue would say:\n\n{body}")
    else:
        update_issue(repo, body)
    if unread or any(count is None for _, _, count in reports):
        sys.exit(1)


if __name__ == "__main__":
    main()
