#!/usr/bin/env bash
# Rejects GitHub Actions workflows that can run fork code with this repo's secrets (#2363).
#
# A `pull_request_target` workflow runs in the context of the *base* repository: it gets the
# repo's secrets and a token that can write, even when the pull request comes from a fork. If
# such a workflow checks out or runs the pull request's code, a fork can steal secrets (signing
# material, deploy tokens) or push to the repo. A `workflow_run` workflow that checks out the
# triggering run's head (`github.event.workflow_run.head_sha` / `head_branch` / …) has the
# same hole. GitHub Security Lab calls these "pwn requests":
# https://securitylab.github.com/resources/github-actions-preventing-pwn-requests/
#
# Today no workflow here uses either, and plain `pull_request` already covers CI. This check
# keeps it that way, so a new workflow can't add one without a reviewed, explicit exception.
#
# Rules, per *.yml / *.yaml file (YAML comments are ignored, so prose that names a trigger
# is fine):
#   1. no `pull_request_target`;
#   2. no reference to `workflow_run.head_*` or `workflow_run.pull_requests`.
# A file that genuinely needs one carries an allow line naming the rule and a reason, e.g.
#   # workflow-trigger-check: allow pull_request_target -- labels PRs only, never checks out code
# The reason after `--` is required, so the exception is visible in review.
#
# Usage: scripts/check-workflow-triggers.sh [workflows-dir]   (default: .github/workflows)
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
workflows_dir="${1:-$repo_root/.github/workflows}"

if [[ ! -d "$workflows_dir" ]]; then
  echo "error: workflows directory not found: $workflows_dir" >&2
  exit 2
fi

# Prints the file with YAML comments removed: a `#` at line start or after whitespace starts
# a comment. Naive about `#` inside quoted strings, which only makes the check stricter there.
strip_comments() {
  sed -E 's/(^|[[:space:]])#.*$//' "$1"
}

# True when the file has an allow line for rule $2 with a non-empty reason.
allowed() {
  grep -Eq "^[[:space:]]*#[[:space:]]*workflow-trigger-check:[[:space:]]*allow[[:space:]]+$2[[:space:]]+--[[:space:]]*[^[:space:]]" "$1"
}

violations=()
shopt -s nullglob
for file in "$workflows_dir"/*.yml "$workflows_dir"/*.yaml; do
  name="${file#"$repo_root"/}"
  stripped="$(strip_comments "$file")"

  if grep -Eq '(^|[^A-Za-z0-9_])pull_request_target([^A-Za-z0-9_]|$)' <<<"$stripped" \
    && ! allowed "$file" pull_request_target; then
    violations+=("$name: uses the pull_request_target trigger")
  fi

  if grep -Eq 'workflow_run\.(head_[a-z_]+|pull_requests)' <<<"$stripped" \
    && ! allowed "$file" workflow_run; then
    violations+=("$name: uses the head of a workflow_run (fork-controlled code or refs)")
  fi
done

if [[ ${#violations[@]} -gt 0 ]]; then
  echo "error: ${#violations[@]} workflow trigger problem(s) found:" >&2
  for v in "${violations[@]}"; do
    echo "  $v" >&2
  done
  echo >&2
  echo "These triggers run with this repository's secrets and a write token, even for a pull" >&2
  echo "request from a fork. Use the plain \`pull_request\` trigger instead. If you truly need one," >&2
  echo "add a reviewed exception line to the workflow file:" >&2
  echo "  # workflow-trigger-check: allow <pull_request_target|workflow_run> -- <reason>" >&2
  echo "See docs/ci-troubleshooting.md ▸ workflow-lint and #2363." >&2
  exit 1
fi

echo "✓ no pull_request_target or workflow_run-head workflows in ${workflows_dir#"$repo_root"/}."
