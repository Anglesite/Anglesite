#!/usr/bin/env python3
"""Carries Swift license overrides forward to new versions of packages with no license file.

Usage: carry-forward-swift-attribution-overrides.py <repo-root> <overrides.json>

The Swift counterpart of carry-forward-attribution-overrides.mjs. generate-swift-attributions.sh
fails on any Package.resolved pin with neither a license file in .build/checkouts/<name> nor an
override keyed `name@version` (or `name`). A Swift package has no package.json `license` field to
compare, so the "license unchanged" test here is the package's own git history: an override for
an earlier version is copied only when

  - the pin is a tagged version (not a branch or bare revision), and the earlier version's tag
    (`X` or `vX`) exists in the checkout, and
  - no license-declaring file changed between that tag and the checked-out revision: any file
    whose name starts with licen[cs]e, copying, notice or readme, any *.podspec, or Package*.swift.

Anything else stays unresolved, so generation still fails loudly and a person writes the
override. The Dependabot attributions workflow lists every carried entry in its commit message,
where the reviewer confirms it before merge
(docs/superpowers/specs/2026-07-31-oss-attributions-design.md ▸ "Overrides and failure mode").
Run after `swift package resolve`, before generate-swift-attributions.sh.
"""
import json
import os
import re
import subprocess
import sys

LICENSE_FILE_RE = re.compile(r"^(licen[cs]e|copying)", re.IGNORECASE)
DECLARING_FILE_RE = re.compile(r"^((licen[cs]e|copying|notice|readme).*|.*\.podspec|package.*\.swift)$", re.IGNORECASE)


def checkout_dir_name(location):
    # Same rule as generate-swift-attributions.sh: the checkout is named after the URL's repo name.
    name = location.rstrip("/").split("/")[-1]
    return name[:-4] if name.endswith(".git") else name


def has_license_file(directory):
    try:
        return any(LICENSE_FILE_RE.match(n) for n in os.listdir(directory))
    except OSError:
        return False


def version_key(version):
    return [int(p) if p.isdigit() else p for p in re.split(r"(\d+)", version)]


def latest_prior_override_key(overrides, name, version):
    prefix = f"{name}@"
    versions = [k[len(prefix):] for k in overrides if k.startswith(prefix)]
    versions = [v for v in versions if v != version and "@" not in v]
    if not versions:
        return None
    return prefix + max(versions, key=version_key)


def git_changed_files(checkout, ref):
    """Paths changed between `ref` (an earlier tag) and HEAD, or None if `ref` doesn't exist."""
    for tag in (ref, f"v{ref}"):
        probe = subprocess.run(["git", "-C", checkout, "rev-parse", "--verify", "--quiet", f"refs/tags/{tag}"],
                               capture_output=True, text=True)
        if probe.returncode == 0:
            out = subprocess.run(["git", "-C", checkout, "diff", "--name-only", f"refs/tags/{tag}", "HEAD"],
                                 capture_output=True, text=True, check=True).stdout
            return [line for line in out.splitlines() if line]
    return None


def plan_carry_forward(pins, overrides, checkouts_root, *, has_license=has_license_file, changed_files=git_changed_files):
    """Returns (carried, unresolved): lists of dicts describing each decision."""
    carried, unresolved = [], []
    for pin in pins:
        name = checkout_dir_name(pin["location"])
        state = pin.get("state", {})
        version = state.get("version")
        checkout = os.path.join(checkouts_root, name)
        label = f"{name}@{version or state.get('branch') or state.get('revision', 'unknown')[:12]}"
        if (version and overrides.get(f"{name}@{version}")) or overrides.get(name) or has_license(checkout):
            continue
        if not version:
            unresolved.append({"key": label, "reason": "not a tagged version"})
            continue
        prior = latest_prior_override_key(overrides, name, version)
        if not prior:
            unresolved.append({"key": label, "reason": "no override for an earlier version"})
            continue
        changed = changed_files(checkout, prior.split("@", 1)[1])
        if changed is None:
            unresolved.append({"key": label, "reason": f"no tag for {prior} in the checkout"})
            continue
        declaring = sorted(p for p in changed if DECLARING_FILE_RE.match(os.path.basename(p)))
        if declaring:
            unresolved.append({"key": label, "reason": f"license-declaring files changed since {prior}: {', '.join(declaring)}"})
            continue
        carried.append({"key": label, "from": prior})
    return carried, unresolved


def serialize_overrides(overrides):
    """Like the committed file (and carry-forward-attribution-overrides.mjs): sorted keys, two-space
    indent, non-ASCII escaped as lowercase \\uXXXX."""
    text = json.dumps(dict(sorted(overrides.items())), indent=2, ensure_ascii=True)
    return text.replace("\x7f", "\\u007f") + "\n"


def main(argv):
    if len(argv) != 3:
        sys.stderr.write("usage: carry-forward-swift-attribution-overrides.py <repo-root> <overrides.json>\n")
        return 2
    repo_root, overrides_path = argv[1], argv[2]
    with open(os.path.join(repo_root, "Package.resolved"), encoding="utf-8") as f:
        pins = json.load(f)["pins"]
    with open(overrides_path, encoding="utf-8") as f:
        overrides = json.load(f)

    carried, unresolved = plan_carry_forward(pins, overrides, os.path.join(repo_root, ".build", "checkouts"))
    for c in carried:
        overrides[c["key"]] = overrides[c["from"]]
    if carried:
        with open(overrides_path, "w", encoding="utf-8") as f:
            f.write(serialize_overrides(overrides))
    for c in carried:
        print(f"carried {c['from']} -> {c['key']} (no license-declaring file changed)")
    for u in unresolved:
        sys.stderr.write(f"unresolved {u['key']}: {u['reason']}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
