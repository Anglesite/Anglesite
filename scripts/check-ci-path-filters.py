#!/usr/bin/env python3
"""Check that ci.yml's narrow macOS path groups list every script their jobs run.

The four macOS jobs are gated on the `swiftMac` / `swiftMacApp` / `swiftMacTsan` /
`swiftMacTest` outputs of the `changes` job, which list individual scripts instead of
`scripts/**`. If a job gains a step that runs a script its group does not list, a PR changing
only that script would skip the job that exercises it. This reads ci.yml as text (stdlib only, no YAML parser) and fails when:

  * a guarded job's `if:` no longer names its expected group,
  * a group no longer lists one of the inputs every Swift build depends on (COMPILE_INPUTS),
  * a job that another job stands in for (COVERED_BY) uses a repo path that the other job does
    not, because then only a PR that changes ci.yml would run it beside a wider change, or
  * a repo path on a non-comment line of a guarded job — under `scripts/`, `container/`,
    `Resources/` or `.github/actions/`, written bare or as `./…`, `$VAR/…` or `${VAR}/…` —
    matches no pattern in that group's `matches … && <group>=true` line.

It cannot see what a listed script sources in turn, so when you list a script, list what it
sources too. scripts/check-ci-path-filters.test.sh holds the failure cases. Usage: check-ci-path-filters.py [path/to/ci.yml]
"""
import fnmatch
import re
import shlex
import sys

GUARDED = {
    "build-test": "swiftMacTest",
    "concurrency-tsan": "swiftMacTsan",
    "xcode27-compile": "swiftMacApp",
    "ios-build": "swiftMac",
}

# What any Swift build or test reads, so what every macOS group must keep listing. The
# per-job check below cannot catch one of these being dropped: no step names them.
COMPILE_INPUTS = [
    "Package.swift",
    "Package.resolved",
    "project.yml",
    "Sources/**",
    "Tests/**",
    ".github/workflows/ci.yml",
]

# The `changes` job turns off the first job when the second one runs, because the second does all
# that the first does. This compares the repo paths that they use. It cannot see a step that uses
# none, so when you add one to the first job, add it to the second too.
COVERED_BY = {"xcode27-compile": "build-test"}

# A repo path as a step would write it: optionally behind `./` or a `$VAR/` / `${VAR}/`
# prefix, but not in the middle of some longer path (`…/Template/scripts/x` is one token
# starting at `Resources/`, not a second one starting at `scripts/`).
TOKEN = re.compile(
    r"(?<![\w./$}-])(?:\./|\$\{?\w+\}?/)?"
    r"((?:scripts|container|Resources|\.github/actions)/[A-Za-z0-9_./-]+)"
)


def listed(token, patterns):
    # `token + "/"` lets a directory (`working-directory: Resources/Template`) match `dir/**`.
    return any(
        fnmatch.fnmatchcase(token, pat) or fnmatch.fnmatchcase(token + "/", pat)
        for pat in patterns
    )


path = sys.argv[1] if len(sys.argv) > 1 else ".github/workflows/ci.yml"
lines = open(path, encoding="utf-8").read().split("\n")

groups = {}
for line in lines:
    m = re.match(r"\s*matches(?:_outside_app)? (.+) && (\w+)=true\s*$", line)
    if m:
        groups[m.group(2)] = shlex.split(m.group(1))

jobs, name = {}, None
for line in lines:
    m = re.match(r"  ([A-Za-z0-9_-]+):\s*$", line)
    if m:
        name = m.group(1)
        jobs[name] = []
    elif name is not None:
        jobs[name].append(line)

errors = []
uses = {}
for job, group in GUARDED.items():
    if job not in jobs:
        errors.append(f"job '{job}' not found; update GUARDED in {sys.argv[0]}")
        continue
    if group not in groups:
        errors.append(f"no `matches … && {group}=true` line found in the changes job")
        continue
    body = jobs[job]
    if not any(re.match(rf"    if: needs\.changes\.outputs\.{group} == 'true'\s*$", l) for l in body):
        errors.append(f"job '{job}' is not gated on needs.changes.outputs.{group}")
    for needed in COMPILE_INPUTS:
        if needed not in groups[group]:
            errors.append(f"the {group} path group (job '{job}') no longer lists {needed}")
    used = set()
    for l in body:
        if l.lstrip().startswith("#"):
            continue
        for token in TOKEN.findall(l):
            used.add(token.rstrip("./"))
    uses[job] = used
    for token in sorted(used):
        if not listed(token, groups[group]):
            errors.append(f"job '{job}' uses {token}, which the {group} path group does not list")

for job, cover in COVERED_BY.items():
    for token in sorted(uses.get(job, set()) - uses.get(cover, set())):
        errors.append(f"job '{job}' uses {token}, which '{cover}' does not, although it stands in for "
                      f"'{job}': run it in '{cover}' too")

if errors:
    for e in dict.fromkeys(errors):
        print(f"::error file={path}::{e}")
    print(f"\n{len(errors)} problem(s). Add the path to the group's `matches` line in the "
          "`changes` job, or the job will be skipped by a PR that changes only that file.")
    sys.exit(1)
print(f"✓ macOS path groups cover every script their {len(GUARDED)} jobs run.")
