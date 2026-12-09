#!/usr/bin/env python3
"""Reports whether the native components Dependabot can't see are behind their upstream (#2383).

Usage: check-upstream-versions.py <repo-root> [--json <out.json>]

Two components in the app binary are pinned by git revision in Package.resolved, so Dependabot
and the advisory databases never match them to their real upstream:

  - libgit2, a git submodule of our fork Anglesite/SwiftGit2. Pinned version = the libgit2 tag
    that points at the submodule commit at SwiftGit2's pinned revision.
  - libwebrtc, the prebuilt xcframework from stasel/WebRTC. Pinned version = the stasel/WebRTC
    tag that points at the pinned revision (tags follow Chromium milestones, e.g. 158.0.0 = M158).

Latest = the highest stable (X.Y.Z) tag upstream. Only plain git over HTTPS is used (ls-remote and
one shallow, blob-less fetch), so no token or API access is needed.

A component needs action when upstream has a newer release, or — libwebrtc only — when its
milestone trails Chrome stable's (chromiumdash) by more than MAX_WEBRTC_MILESTONES_BEHIND. For
libgit2 the check also asks OSV (api.osv.dev, no key) which advisories affect the pinned and the
latest tag: one the latest release fixes makes the update a security update ("security": true), the
7-day row of docs/specs/2026-12-08-native-dependency-update-lag-decision.md. One that affects both
has no fix yet; it is reported but opens no issue on its own.

OSV has no entries for WebRTC itself (not stasel/WebRTC, not webrtc.googlesource.com). WebRTC ships
in Chrome, so for libwebrtc the check reads OSV's Chromium advisories (the Debian "chromium" source
package) whose text says "... in WebRTC in Google Chrome prior to <version>", and takes the
milestone of that version as the fix milestone F. With the pin at milestone P and the latest
stasel/WebRTC build at L: P < F <= L is a fix the update brings (a security update, 7-day
deadline, as for libgit2); F > L has no build yet; F == P is a fix in a point release of the
pinned milestone. For F == P the check reads the WebRTC branch and commit the pinned build was
made from (its release notes, written by stasel/WebRTC's release.py from build.sh's metadata;
GitHub API, GH_TOKEN if set) and compares the commit with the current head of that branch on
webrtc.googlesource.com (#2435). The same commit means the build has every WebRTC fix of the
milestone, and the advisories are reported as covered. A different commit, or a failed lookup,
leaves them "may be missing". A fix the Chromium advisory places outside libwebrtc (e.g. Blink) is
not in the app either way.

Prints a Markdown report. Exits 0 when every lookup worked (behind or not), 1 when a lookup failed,
so a broken check shows as a red scheduled run rather than as silence.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request

COMPONENTS = {
    "libgit2": {
        "pin_location": "github.com/Anglesite/SwiftGit2",
        "submodule": "libgit2",
        "upstream": "https://github.com/libgit2/libgit2.git",
        "releases": "https://github.com/libgit2/libgit2/releases",
        "osv": {"name": "https://github.com/libgit2/libgit2.git", "ecosystem": "GIT"},
    },
    "libwebrtc": {
        "pin_location": "github.com/stasel/WebRTC",
        "upstream": "https://github.com/stasel/WebRTC.git",
        "releases": "https://github.com/stasel/WebRTC/releases",
        "osv_chromium": {"name": "chromium", "ecosystem": "Debian"},
    },
}

STABLE_TAG_RE = re.compile(r"^v?(\d+)\.(\d+)\.(\d+)$")
OSV_QUERY_URL = "https://api.osv.dev/v1/query"
STASEL_RELEASE_URL = "https://api.github.com/repos/stasel/WebRTC/releases/tags/{tag}"
WEBRTC_SOURCE = "https://webrtc.googlesource.com/src"
CHROME_STABLE_URL = "https://chromiumdash.appspot.com/fetch_releases?channel=Stable&platform=Mac&num=1"
# docs/specs/2026-12-08-native-dependency-update-lag-decision.md: libwebrtc may trail Chrome stable
# by at most one milestone.
MAX_WEBRTC_MILESTONES_BEHIND = 1
WEBRTC_FIX_RE = re.compile(r"\bWebRTC\b.*?\bGoogle Chrome(?: on\b[\w ]*?)? prior to (\d+)\.", re.S)


def normalize_location(location):
    loc = location.strip().removeprefix("https://").removeprefix("http://").removesuffix("/").removesuffix(".git")
    return loc.lower()


def pinned_revision(resolved, pin_location):
    for pin in resolved["pins"]:
        if normalize_location(pin["location"]) == pin_location.lower():
            return pin["state"]["revision"]
    return None


def parse_ls_remote_tags(text):
    """Maps tag name -> commit sha, using the peeled (^{}) sha for annotated tags."""
    tags = {}
    for line in text.splitlines():
        if not line.strip():
            continue
        sha, ref = line.split("\t", 1)
        if not ref.startswith("refs/tags/"):
            continue
        name = ref[len("refs/tags/"):]
        if name.endswith("^{}"):
            tags[name[:-3]] = sha  # peeled commit wins over the tag object
        else:
            tags.setdefault(name, sha)
    return tags


def stable_version(tag):
    m = STABLE_TAG_RE.match(tag)
    return tuple(int(x) for x in m.groups()) if m else None


def latest_stable_tag(tags):
    stable = [(stable_version(t), t) for t in tags if stable_version(t)]
    return max(stable)[1] if stable else None


def tag_for_commit(tags, sha):
    matches = sorted((t for t, s in tags.items() if s == sha), key=lambda t: stable_version(t) or (-1,))
    return matches[-1] if matches else None


def chrome_milestone_from_dash(payload):
    releases = json.loads(payload)
    return int(releases[0]["milestone"]) if releases else None


def compare(name, pinned_tag, latest_tag):
    pinned, latest = stable_version(pinned_tag or ""), stable_version(latest_tag or "")
    newer = bool(pinned and latest and latest > pinned)
    return {
        "component": name,
        "pinned": pinned_tag,
        "latest": latest_tag,
        "behind": newer,
        "reasons": [f"upstream {latest_tag} is newer than the pinned {pinned_tag}"] if newer else [],
    }


def apply_chrome_lag(result, chrome_milestone, max_behind=MAX_WEBRTC_MILESTONES_BEHIND):
    """Marks a libwebrtc result as needing action when it trails Chrome stable by too much."""
    pinned = stable_version(result.get("pinned") or "")
    result["chrome_stable_milestone"] = chrome_milestone
    if pinned and chrome_milestone is not None:
        lag = chrome_milestone - pinned[0]
        result["milestones_behind_chrome"] = lag
        if lag > max_behind:
            result["behind"] = True
            result["reasons"].append(
                f"M{pinned[0]} trails Chrome stable M{chrome_milestone} by {lag} milestones (limit {max_behind})")
    return result


def apply_advisories(result, pinned_ids, latest_ids):
    """Records OSV advisories; ones the latest release fixes make this a security update."""
    pinned_ids, latest_ids = set(pinned_ids), set(latest_ids)
    fixed, unfixed = sorted(pinned_ids - latest_ids), sorted(pinned_ids & latest_ids)
    result["advisories_fixed"], result["advisories_unfixed"] = fixed, unfixed
    result["security"] = bool(fixed)
    if fixed:
        result["behind"] = True
        result["reasons"].insert(0, f"{result['latest']} fixes {', '.join(fixed)} (OSV), which affect the pinned "
                                    f"{result['pinned']}: security update, 7-day deadline")
    return result


def webrtc_fix_milestones(vulns):
    """Maps advisory ID -> the Chrome milestone that fixes it, for advisories about WebRTC."""
    fixes = {}
    for v in vulns:
        m = WEBRTC_FIX_RE.search(f"{v.get('summary', '')} {v.get('details', '')}")
        if m:
            fixes[v["id"].removeprefix("DEBIAN-")] = int(m.group(1))
    return fixes


def apply_webrtc_advisories(result, fixes):
    """Sorts Chrome's WebRTC fixes by whether the pinned and the latest stasel/WebRTC build have them."""
    pinned, latest = stable_version(result.get("pinned") or ""), stable_version(result.get("latest") or "")
    if not pinned or not latest:
        return result
    p, l = pinned[0], latest[0]
    result["advisories_fixed"] = sorted(i for i, f in fixes.items() if p < f <= l)
    result["advisories_unfixed"] = sorted(i for i, f in fixes.items() if f > max(p, l))
    result["advisories_same_milestone"] = sorted(i for i, f in fixes.items() if f == p)
    result["security"] = bool(result["advisories_fixed"])
    if result["security"]:
        result["behind"] = True
        result["reasons"].insert(0, f"{result['latest']} brings Chrome's fixes for "
                                    f"{', '.join(result['advisories_fixed'])} (OSV), which M{p} lacks: security update, 7-day deadline")
    return result


def advisory_count(n):
    return f"{n} security advisory" if n == 1 else f"{n} security advisories"


def issue_title(result):
    if result.get("security"):
        return (f"Upstream: {result['component']} {result['latest']} fixes "
                f"{advisory_count(len(result['advisories_fixed']))} (pinned {result['pinned']})")
    if any(reason.startswith("upstream ") for reason in result.get("reasons", [])):
        return f"Upstream: {result['component']} {result['latest']} is available (pinned {result['pinned']})"
    lag = result.get("milestones_behind_chrome")
    unit = "milestone" if lag == 1 else "milestones"
    return f"Upstream: {result['component']} is {lag} {unit} behind Chrome stable (pinned {result['pinned']})"


# --- I/O -----------------------------------------------------------------------------------------

def git(*args, cwd=None):
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True).stdout


def remote_tags(url):
    return parse_ls_remote_tags(git("ls-remote", "--tags", url))


def osv_ids(package, version):
    """IDs of the OSV advisories that affect one version of a package."""
    return sorted({v["id"] for v in osv_vulns({"version": version, "package": package})})


def osv_vulns(base_query):
    """Every OSV record a query matches, following page tokens."""
    vulns, token = [], None
    while True:
        query = dict(base_query)
        if token:
            query["page_token"] = token
        req = urllib.request.Request(OSV_QUERY_URL, data=json.dumps(query).encode(),
                                     headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=60) as r:
            body = json.load(r)
        vulns += body.get("vulns", [])
        token = body.get("next_page_token")
        if not token:
            return vulns


def parse_release_notes(body):
    """(branch, commit) a stasel/WebRTC release was built from, from the notes its release.py writes."""
    branch = re.search(r"WebRTC Branch: \[([^\]\s]+)\]", body or "")
    commit = re.search(r"WebRTC Commit: `([0-9a-f]{40})`", body or "")
    if not branch or not commit:
        raise RuntimeError("the release notes name no WebRTC branch and commit")
    return branch.group(1), commit.group(1)


def apply_branch_coverage(result, branch, built_commit, branch_head):
    """Same-milestone fixes are covered when the build is the current head of its WebRTC branch."""
    result["webrtc_branch"] = branch
    result["webrtc_built_commit"] = built_commit
    result["webrtc_branch_head"] = branch_head
    if result.get("advisories_same_milestone") and built_commit == branch_head:
        result["advisories_same_milestone_covered"] = result["advisories_same_milestone"]
        result["advisories_same_milestone"] = []
    return result


def release_notes(tag):
    req = urllib.request.Request(STASEL_RELEASE_URL.format(tag=tag),
                                 headers={"Accept": "application/vnd.github+json"})
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if token:  # the Actions token avoids the shared runner IP's unauthenticated rate limit
        req.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r).get("body", "")


def check_branch_coverage(result):
    """Looks up the commits for apply_branch_coverage; on failure the advisories stay 'may be missing'."""
    try:
        branch, built = parse_release_notes(release_notes(result["pinned"]))
        heads = git("ls-remote", WEBRTC_SOURCE, f"refs/{branch}").split()
        if not heads:
            raise RuntimeError(f"{WEBRTC_SOURCE} has no refs/{branch}")
        apply_branch_coverage(result, branch, built, heads[0])
    except Exception as e:  # narrows a warning only; never fails the check
        result["branch_coverage_error"] = e.stderr.strip() if isinstance(e, subprocess.CalledProcessError) else str(e)
    return result


def submodule_commit(repo_url, revision, path):
    with tempfile.TemporaryDirectory() as d:
        git("init", "-q", d)
        git("fetch", "-q", "--depth", "1", "--filter=blob:none", repo_url, revision, cwd=d)
        line = git("ls-tree", revision, path, cwd=d).strip()
        if not line:
            raise RuntimeError(f"{path} not found in {repo_url} at {revision}")
        mode, kind, sha = line.split("\t", 1)[0].split()
        if kind != "commit":
            raise RuntimeError(f"{path} in {repo_url} is a {kind}, not a submodule")
        return sha


def check(repo_root):
    with open(os.path.join(repo_root, "Package.resolved"), encoding="utf-8") as f:
        resolved = json.load(f)
    results, errors = [], []
    for name, c in COMPONENTS.items():
        try:
            rev = pinned_revision(resolved, c["pin_location"])
            if not rev:
                raise RuntimeError(f"no pin for {c['pin_location']} in Package.resolved")
            tags = remote_tags(c["upstream"])
            commit = submodule_commit(f"https://{c['pin_location']}.git", rev, c["submodule"]) if "submodule" in c else rev
            pinned_tag = tag_for_commit(tags, commit)
            if not pinned_tag:
                raise RuntimeError(f"pinned commit {commit[:12]} matches no {c['upstream']} tag")
            result = compare(name, pinned_tag, latest_stable_tag(tags))
            result["releases"] = c["releases"]
            results.append(result)
            if "osv" in c:
                # A failed OSV lookup fails the run: silence here would hide a security update.
                pinned_ids = osv_ids(c["osv"], result["pinned"])
                latest_ids = pinned_ids if result["latest"] == result["pinned"] else osv_ids(c["osv"], result["latest"])
                apply_advisories(result, pinned_ids, latest_ids)
            if "osv_chromium" in c:
                apply_webrtc_advisories(result, webrtc_fix_milestones(osv_vulns({"package": c["osv_chromium"]})))
                if result.get("advisories_same_milestone"):
                    check_branch_coverage(result)
        except (subprocess.CalledProcessError, RuntimeError, KeyError, ValueError, OSError) as e:
            detail = e.stderr.strip() if isinstance(e, subprocess.CalledProcessError) else str(e)
            errors.append(f"{name}: {detail}")
    try:
        with urllib.request.urlopen(CHROME_STABLE_URL, timeout=30) as r:
            milestone = chrome_milestone_from_dash(r.read())
        for res in results:
            if res["component"] == "libwebrtc":
                apply_chrome_lag(res, milestone)
    except Exception as e:  # informational only; never fails the check
        for res in results:
            if res["component"] == "libwebrtc":
                res["chrome_stable_milestone_error"] = str(e)
    return results, errors


def report(results, errors):
    lines = ["| Component | Pinned | Latest upstream | Status |", "|---|---|---|---|"]
    for r in results:
        status = "**needs update**" if r["behind"] else "within limits"
        lines.append(f"| {r['component']} | {r['pinned']} | [{r['latest']}]({r['releases']}) | {status} |")
    for r in results:
        for reason in r.get("reasons", []):
            lines.append(f"\n- {r['component']}: {reason}")
    for r in results:
        if "chrome_stable_milestone" in r:
            lines.append(f"\nChrome stable is M{r['chrome_stable_milestone']}; libwebrtc is pinned to {r['pinned']} "
                         f"(M{(stable_version(r['pinned']) or ('?',))[0]}); the limit is "
                         f"{MAX_WEBRTC_MILESTONES_BEHIND} milestone behind.")
    for r in results:
        if "advisories_fixed" in r:
            if not (r["advisories_fixed"] or r["advisories_unfixed"] or r.get("advisories_same_milestone")
                    or r.get("advisories_same_milestone_covered")):
                lines.append(f"\nOSV lists no advisory against {r['component']} {r['pinned']}.")
            if r["advisories_unfixed"]:
                lines.append(f"\nOSV lists {', '.join(r['advisories_unfixed'])} against {r['component']} {r['pinned']} "
                             f"and the latest {r['latest']}: no release fixes them yet.")
            if r.get("advisories_same_milestone"):
                lines.append(f"\nChrome fixed {', '.join(r['advisories_same_milestone'])} in a point release of the "
                             f"pinned milestone; the {r['component']} {r['pinned']} build may lack them.")
                if r.get("webrtc_branch_head"):
                    lines.append(f"\nThe {r['pinned']} build is WebRTC {r['webrtc_branch']} at "
                                 f"{r['webrtc_built_commit'][:12]}; the branch head is now {r['webrtc_branch_head'][:12]}, "
                                 f"so later commits on the branch may hold these fixes.")
                elif r.get("branch_coverage_error"):
                    lines.append(f"\nCould not compare the build with its WebRTC branch: {r['branch_coverage_error']}")
            if r.get("advisories_same_milestone_covered"):
                lines.append(f"\nChrome fixed {', '.join(r['advisories_same_milestone_covered'])} in a point release of the "
                             f"pinned milestone. The {r['component']} {r['pinned']} build is WebRTC {r['webrtc_branch']} at "
                             f"{r['webrtc_built_commit'][:12]}, the current head of that branch, so it has every WebRTC "
                             f"fix of that milestone.")
    for e in errors:
        lines.append(f"\nLookup failed: {e}")
    return "\n".join(lines) + "\n"


def main(argv):
    if len(argv) not in (2, 4) or (len(argv) == 4 and argv[2] != "--json"):
        sys.stderr.write("usage: check-upstream-versions.py <repo-root> [--json <out.json>]\n")
        return 2
    results, errors = check(argv[1])
    for r in results:
        r["title"] = issue_title(r) if r["behind"] else None
    sys.stdout.write(report(results, errors))
    if len(argv) == 4:
        with open(argv[3], "w", encoding="utf-8") as f:
            json.dump({"results": results, "errors": errors}, f, indent=2)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
