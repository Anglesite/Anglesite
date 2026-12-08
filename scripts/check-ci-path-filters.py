#!/usr/bin/env python3
"""Check that ci.yml's narrow macOS path groups list every script their jobs run.

The four macOS jobs are gated on the `swiftMac` / `swiftMacTsan` / `swiftMacTest` outputs of the `changes`
job, which list individual scripts instead of `scripts/**`. If a job gains a step that runs
a script its group does not list, a PR changing only that script would skip the job that
exercises it. This reads ci.yml as text (stdlib only, no YAML parser) and fails when:

  * a guarded job's `if:` no longer names its expected group, or
  * a `scripts/…` or `container/…` path on a non-comment line of a guarded job matches no
    pattern in that group's `matches … && <group>=true` line.

It cannot see what a listed script sources in turn, so when you list a script, list what it
sources too. Usage: check-ci-path-filters.py [path/to/ci.yml]
"""
import fnmatch
import re
import shlex
import sys

GUARDED = {
    "build-test": "swiftMacTest",
    "concurrency-tsan": "swiftMacTsan",
    "xcode27-compile": "swiftMac",
    "ios-build": "swiftMac",
}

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
    used = set()
    for l in body:
        if l.lstrip().startswith("#"):
            continue
        for token in re.findall(r"(?<![\w./-])(?:scripts|container)/[A-Za-z0-9_./-]+", l):
            used.add(token.rstrip("./"))
    for token in sorted(used):
        if not any(fnmatch.fnmatchcase(token, pat) for pat in groups[group]):
            errors.append(f"job '{job}' uses {token}, which the {group} path group does not list")

if errors:
    for e in errors:
        print(f"::error file={path}::{e}")
    print(f"\n{len(errors)} problem(s). Add the path to the group's `matches` line in the "
          "`changes` job, or the job will be skipped by a PR that changes only that file.")
    sys.exit(1)
print(f"✓ macOS path groups cover every script their {len(GUARDED)} jobs run.")
