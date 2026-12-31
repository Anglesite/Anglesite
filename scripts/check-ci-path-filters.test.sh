#!/usr/bin/env bash
# Failure cases for check-ci-path-filters.py: each mutates a throwaway copy of the real
# .github/workflows/ci.yml and expects the checker to object (or, for the control cases, not
# to). Needs bash, sed and python3; runs in CI's workflow-lint lane next to the check itself.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
check="$script_dir/check-ci-path-filters.py"
real="$repo_root/.github/workflows/ci.yml"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

# mutate <name> <sed expression>: writes $work/<name>.yml and fails the test if sed changed nothing,
# so a case cannot pass (or fail) just because ci.yml moved on and the expression stopped matching.
mutate() {
  sed -e "$2" "$real" > "$work/$1.yml"
  if cmp -s "$real" "$work/$1.yml"; then
    echo "FAIL [$1]: the sed expression no longer changes ci.yml; update this test" >&2
    failures=$((failures + 1))
    return 1
  fi
}

expect_fail() { # <name> <text the error must contain>
  local out
  if out=$(python3 "$check" "$work/$1.yml" 2>&1); then
    echo "FAIL [$1]: checker passed, expected an error mentioning: $2" >&2
    failures=$((failures + 1))
  elif [[ "$out" != *"$2"* ]]; then
    echo "FAIL [$1]: checker failed, but not with: $2" >&2
    echo "$out" >&2
    failures=$((failures + 1))
  else
    echo "ok [$1]"
  fi
}

expect_pass() { # <name>
  local out
  if out=$(python3 "$check" "$work/$1.yml" 2>&1); then
    echo "ok [$1]"
  else
    echo "FAIL [$1]: checker failed, expected a pass" >&2
    echo "$out" >&2
    failures=$((failures + 1))
  fi
}

# The tree itself is clean.
cp "$real" "$work/real.yml"
expect_pass real

leak='run: scripts/check-test-userdefaults-leak.sh'

# A script dropped from a group that a job still runs.
mutate dropped "s# 'scripts/test-timing-sensitive.sh'##" \
  && expect_fail dropped "uses scripts/test-timing-sensitive.sh, which the swiftMacTest path group does not list"

# A new, unlisted script, called each way a step might write it.
mutate bare "s#$leak#run: scripts/new-thing.sh#" \
  && expect_fail bare "uses scripts/new-thing.sh"
mutate dot-slash "s#$leak#run: bash ./scripts/new-thing.sh#" \
  && expect_fail dot-slash "uses scripts/new-thing.sh"
mutate env-prefix "s#$leak#run: \"\$GITHUB_WORKSPACE/scripts/other.sh\"#" \
  && expect_fail env-prefix "uses scripts/other.sh"
mutate braced-env-prefix "s#$leak#run: \"\${REPO_ROOT}/container/other.sh\"#" \
  && expect_fail braced-env-prefix "uses container/other.sh"

# Not only scripts: a resource a job reads directly, and a local action it uses.
mutate resource "s#$leak#run: cat Resources/Anglesite.help/index.html#" \
  && expect_fail resource "uses Resources/Anglesite.help/index.html"
mutate local-action "s#$leak#run: true \&\& echo ./.github/actions/new-action#" \
  && expect_fail local-action "uses .github/actions/new-action"

# A path nested under a listed directory is that directory's file, not a second `scripts/` one.
mutate nested "s#$leak#run: cat Resources/Template/scripts/scaffold.sh#"
# concurrency-tsan does not list the template, build-test does: one error, naming the whole path.
expect_fail nested "job 'concurrency-tsan' uses Resources/Template/scripts/scaffold.sh"
if python3 "$check" "$work/nested.yml" 2>&1 | grep -q "uses scripts/scaffold.sh"; then
  echo "FAIL [nested]: a nested path was also read as a top-level scripts/ path" >&2
  failures=$((failures + 1))
fi

# A comment that mentions a script is not a use of it.
mutate comment "s#$leak#run: true  \# see scripts/not-run.sh#"
expect_fail comment "scripts/not-run.sh"   # inline comments on a run line still count...
sed -e "s#^      - name: Check no test UserDefaults suites leaked#      \# scripts/only-in-a-comment.sh\\
&#" "$real" > "$work/comment-line.yml"
expect_pass comment-line                    # ...whole-line comments do not.

# A job moved off its group.
mutate regated "s#outputs.swiftMacTsan == 'true'#outputs.swift == 'true'#" \
  && expect_fail regated "job 'concurrency-tsan' is not gated on needs.changes.outputs.swiftMacTsan"

# A compile input dropped from one group: no step names it, so only the shared-input check sees it.
mutate lost-input "s#\(matches_outside_app 'Package.swift' 'Package.resolved' 'project.yml' 'Sources/\*\*' \)'Tests/\*\*' \(.*swiftMacTsan=true\)#\1\2#" \
  && expect_fail lost-input "the swiftMacTsan path group (job 'concurrency-tsan') no longer lists Tests/**"

# build-test stands in for xcode27-compile, so it must run every script that the other one runs.
# Listing the script in both path groups does not make that so.
app_docc='run: swift package generate-documentation --target AnglesiteAppCore --warnings-as-errors'
mutate uncovered "s#$app_docc#run: scripts/app-only.sh#; s#'scripts/ci-swift-packages.sh'#& 'scripts/app-only.sh'#" \
  && expect_fail uncovered "job 'xcode27-compile' uses scripts/app-only.sh, which 'build-test' does not"

if [ "$failures" -gt 0 ]; then
  echo "$failures check-ci-path-filters test(s) failed." >&2
  exit 1
fi
echo "check-ci-path-filters.test.sh: all cases passed"
