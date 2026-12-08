#!/usr/bin/env bash
#
# Exercises scripts/check-workflow-triggers.sh (#2363) against throwaway workflow directories,
# then against the real .github/workflows. Pure bash + grep/sed, no external dependency: runs
# in CI's workflow-lint lane next to the check itself.

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check="$script_dir/check-workflow-triggers.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

failures=0

# expect <name> <expected-exit> <yaml>
expect() {
  local name="$1" want="$2" yaml="$3" dir="$tmp/$1" got=0
  mkdir -p "$dir"
  printf '%s\n' "$yaml" >"$dir/workflow.yml"
  "$check" "$dir" >"$dir/out" 2>&1 || got=$?
  if [[ "$got" == "$want" ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name: want exit $want, got $got"
    sed 's/^/     /' "$dir/out"
    failures=$((failures + 1))
  fi
}

expect plain-pull-request 0 'on:
  pull_request:
    branches: [main]'

expect prt-block-key 1 'on:
  pull_request_target:
    types: [opened]'

expect prt-inline 1 'on: pull_request_target'

expect prt-flow-list 1 'on: [push, pull_request_target]'

expect prt-in-comment-only 0 '# We deliberately do not use pull_request_target here.
on:
  pull_request:'

expect prt-allowed-with-reason 0 '# workflow-trigger-check: allow pull_request_target -- labels PRs only, never checks out code
on: pull_request_target'

expect prt-allow-without-reason 1 '# workflow-trigger-check: allow pull_request_target --
on: pull_request_target'

expect prt-allow-wrong-rule 1 '# workflow-trigger-check: allow workflow_run -- wrong rule named
on: pull_request_target'

expect wr-head-checkout 1 'on:
  workflow_run:
    workflows: [CI]
jobs:
  x:
    steps:
      - uses: actions/checkout@v4
        with:
          ref: ${{ github.event.workflow_run.head_sha }}'

expect wr-pull-requests 1 'on:
  workflow_run:
    workflows: [CI]
jobs:
  x:
    steps:
      - run: echo "${{ github.event.workflow_run.pull_requests[0].number }}"'

expect wr-without-head 0 'on:
  workflow_run:
    workflows: [CI]
jobs:
  x:
    steps:
      - run: echo "${{ github.event.workflow_run.conclusion }}"'

expect wr-allowed 0 '# workflow-trigger-check: allow workflow_run -- reads conclusion and head_sha for a status badge only
on:
  workflow_run:
    workflows: [CI]
jobs:
  x:
    steps:
      - run: echo "${{ github.event.workflow_run.head_sha }}"'

expect similar-name-not-matched 0 'on:
  pull_request:
env:
  NOT_pull_request_targets: 1'

# .yaml extension is checked too.
mkdir -p "$tmp/yaml-ext"
printf 'on: pull_request_target\n' >"$tmp/yaml-ext/w.yaml"
if "$check" "$tmp/yaml-ext" >/dev/null 2>&1; then
  echo "FAIL yaml-extension: .yaml file was not checked"
  failures=$((failures + 1))
else
  echo "ok   yaml-extension"
fi

# Missing directory is a usage error (exit 2), not a pass.
got=0
"$check" "$tmp/does-not-exist" >/dev/null 2>&1 || got=$?
if [[ "$got" == 2 ]]; then echo "ok   missing-dir"; else echo "FAIL missing-dir: got $got"; failures=$((failures + 1)); fi

# The real tree must pass.
if "$check" >/dev/null; then
  echo "ok   real-workflows"
else
  echo "FAIL real-workflows"
  "$check" || true
  failures=$((failures + 1))
fi

if [[ $failures -gt 0 ]]; then
  echo "$failures check-workflow-triggers test(s) failed." >&2
  exit 1
fi
echo "✓ all check-workflow-triggers tests passed."
