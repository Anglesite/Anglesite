#!/usr/bin/env bash
# Rejects GitHub Actions workflows that can run fork code with this repo's secrets (#2363).
#
# A `pull_request_target` workflow runs in the context of the *base* repository: it gets the
# repo's secrets and a token that can write, even when the pull request comes from a fork. If
# such a workflow checks out or runs the pull request's code, a fork can steal secrets (signing
# material, deploy tokens) or push to the repo. A `workflow_run` workflow has the same hole in
# two ways: it checks out the triggering run's head (`github.event.workflow_run.head_sha` / …),
# or it downloads and runs an artifact that the fork's run produced (artifact poisoning, which
# never touches `head_*`). GitHub Security Lab calls these "pwn requests":
# https://securitylab.github.com/resources/github-actions-preventing-pwn-requests/
#
# Today no workflow here uses either, and plain `pull_request` already covers CI. This check
# keeps it that way, so a new workflow can't add one without a reviewed, explicit exception.
#
# Scope: every *.yml / *.yaml under .github/workflows/ and .github/actions/ (composite
# actions can read `github.event` too). Full-line YAML comments are ignored, so prose that
# names a trigger is fine. A trailing comment on a code line is NOT stripped: telling it apart
# from a `#` inside a quoted string needs a YAML parser, and stripping too much could hide a
# match. A trailing comment that names a trigger therefore fails the check; move it to its own
# line.
#
# Rules, per file:
#   1. no `pull_request_target`;
#   2. no `workflow_run` trigger;
#   3. no reference to the `workflow_run` head (`head_*`) or `pull_requests`, in dot or
#      bracket notation (`workflow_run.head_sha`, `workflow_run['head_sha']`,
#      `['workflow_run'].head_sha`).
# A file that genuinely needs one carries an allow line naming the trigger and a reason, e.g.
#   # workflow-trigger-check: allow pull_request_target -- labels PRs only, never checks out code
#   # workflow-trigger-check: allow workflow_run -- posts the CI conclusion; runs no PR code
# The reason after `--` is required, so the exception is visible in review. The
# `workflow_run` allow line covers rules 2 and 3.
#
# Usage: scripts/check-workflow-triggers.sh [dir ...]
#   Default: .github/workflows and .github/actions (the latter is skipped when absent).
#   An explicit dir that does not exist is a usage error (exit 2).
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"

dirs=()
if [[ $# -gt 0 ]]; then
  for d in "$@"; do
    if [[ ! -d "$d" ]]; then
      echo "error: directory not found: $d" >&2
      exit 2
    fi
    dirs+=("$d")
  done
else
  if [[ ! -d "$repo_root/.github/workflows" ]]; then
    echo "error: directory not found: $repo_root/.github/workflows" >&2
    exit 2
  fi
  dirs+=("$repo_root/.github/workflows")
  [[ -d "$repo_root/.github/actions" ]] && dirs+=("$repo_root/.github/actions")
fi

# Prints the file without full-line comments. See the header for why trailing comments stay.
strip_comments() {
  grep -Ev '^[[:space:]]*#' "$1" || true
}

# True when the file has an allow line for trigger $2 with a non-empty reason.
allowed() {
  grep -Eq "^[[:space:]]*#[[:space:]]*workflow-trigger-check:[[:space:]]*allow[[:space:]]+$2[[:space:]]+--[[:space:]]*[^[:space:]]" "$1"
}

word() { printf '(^|[^A-Za-z0-9_])%s([^A-Za-z0-9_]|$)' "$1"; }

violations=()
while IFS= read -r -d '' file; do
  name="${file#"$repo_root"/}"
  stripped="$(strip_comments "$file")"

  if grep -Eq "$(word pull_request_target)" <<<"$stripped" && ! allowed "$file" pull_request_target; then
    violations+=("$name: uses the pull_request_target trigger")
  fi

  if ! allowed "$file" workflow_run; then
    # Trigger forms: a block key (`workflow_run:`), a list item (`- workflow_run`), or inline
    # on the `on:` line (`on: workflow_run`, `on: [push, workflow_run]`).
    if grep -Eq '^[[:space:]]*(-[[:space:]]*)?["'\'']?workflow_run["'\'']?[[:space:]]*(:|$)' <<<"$stripped" \
      || grep -Eq "^[[:space:]]*[\"']?on[\"']?[[:space:]]*:.*$(word workflow_run)" <<<"$stripped"; then
      violations+=("$name: uses the workflow_run trigger")
    fi
    # Up to 6 non-space characters between the two names cover `.`, `['`, `["`, `'].`, `"].`.
    if grep -Eq 'workflow_run[^[:space:]]{0,6}(head_[a-z_]+|pull_requests)' <<<"$stripped"; then
      violations+=("$name: reads the head of a workflow_run (fork-controlled code or refs)")
    fi
  fi
done < <(find "${dirs[@]}" -type f \( -name '*.yml' -o -name '*.yaml' \) -print0 | sort -z)

if [[ ${#violations[@]} -gt 0 ]]; then
  echo "error: ${#violations[@]} workflow trigger problem(s) found:" >&2
  for v in "${violations[@]}"; do
    echo "  $v" >&2
  done
  echo >&2
  echo "These triggers run with this repository's secrets and a write token, even for a pull" >&2
  echo "request from a fork. Use the plain \`pull_request\` trigger instead. If you truly need one," >&2
  echo "add a reviewed exception line to the file:" >&2
  echo "  # workflow-trigger-check: allow <pull_request_target|workflow_run> -- <reason>" >&2
  echo "See docs/ci-troubleshooting.md ▸ workflow-lint and #2363." >&2
  exit 1
fi

echo "✓ no pull_request_target or workflow_run use in ${#dirs[@]} director$([[ ${#dirs[@]} == 1 ]] && echo y || echo ies)."
