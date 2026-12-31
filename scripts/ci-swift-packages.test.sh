#!/usr/bin/env bash
# Fixture tests for ci-swift-packages.sh: throwaway folders only, no `swift` and no network.
set -euo pipefail

SOURCE_SCRIPT="$(cd "$(dirname "$0")" && pwd)/ci-swift-packages.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# A runner as GitHub lays it out: <work>/<repo> is RUNNER_WORKSPACE, the checkout is inside it.
export RUNNER_WORKSPACE="$WORK/work/Repo"
export RUNNER_TEMP="$WORK/work/_temp"
checkout="$RUNNER_WORKSPACE/Repo"

new_job() { # what the runner and actions/checkout do before the first step
  rm -rf "$WORK/work/_temp" "$WORK/work/Repo/Repo"
  mkdir -p "$RUNNER_TEMP" "$checkout/scripts"
  # The script acts on the checkout it lives in, so the fixture carries its own copy.
  cp "$SOURCE_SCRIPT" "$checkout/scripts/ci-swift-packages.sh"
}
build() { # <marker>: what a swift command leaves in .build
  mkdir -p "$checkout/.build/repositories/a" "$checkout/.build/checkouts/a" \
    "$checkout/.build/artifacts/webrtc" "$checkout/.build/debug"
  echo "$1" > "$checkout/.build/checkouts/a/Package.swift"
  echo "$1" > "$checkout/.build/workspace-state.json"
  echo "$1" > "$checkout/.build/debug/product.o"
}
run() { "$checkout/scripts/ci-swift-packages.sh" "$@"; }

# The first job on a runner has nothing to take, and that is not an error.
new_job
out=$(run take)
[[ "$out" == *"No packages kept"* ]] || fail "first take said: $out"
[ ! -e "$checkout/.build" ] || fail "a take with nothing kept made .build"
build one
run keep >/dev/null
[ ! -e "$checkout/.build/checkouts" ] || fail "keep left the checkouts in .build"

# The next job gets the packages with their file times, and no build product.
touch -t 200101010000 "$RUNNER_WORKSPACE/swift-packages/checkouts/a/Package.swift"
touch -t 200201010000 "$WORK/newer"
new_job
run take >/dev/null
[ "$(cat "$checkout/.build/checkouts/a/Package.swift")" = one ] || fail "the checkout did not come back"
[ "$(cat "$checkout/.build/workspace-state.json")" = one ] || fail "the workspace state did not come back"
[ -d "$checkout/.build/artifacts/webrtc" ] || fail "the artifacts did not come back"
[ -d "$checkout/.build/repositories/a" ] || fail "the repositories did not come back"
[ ! -e "$checkout/.build/debug" ] || fail "a build product was kept"
[ "$WORK/newer" -nt "$checkout/.build/checkouts/a/Package.swift" ] || fail "the file times changed"
[ ! -e "$RUNNER_WORKSPACE/swift-packages" ] || fail "take left a second copy behind"

# That job fails or is cancelled: it never runs keep, so the next one starts with nothing.
new_job
out=$(run take)
[[ "$out" == *"No packages kept"* ]] || fail "a job that did not pass left packages: $out"

# An incomplete set is not kept.
build two
rm "$checkout/.build/workspace-state.json"
out=$(run keep)
[[ "$out" == *"Nothing kept"* ]] || fail "keep of an incomplete set said: $out"
[ ! -e "$RUNNER_WORKSPACE/swift-packages" ] || fail "an incomplete set was kept"

# No binary package is not incomplete.
new_job
build three
rm -r "$checkout/.build/artifacts"
run keep >/dev/null
new_job
run take >/dev/null
[ "$(cat "$checkout/.build/workspace-state.json")" = three ] || fail "a set without artifacts was not kept"

# A keep with an older set in place replaces it whole.
new_job
build four
run keep >/dev/null
new_job
build five
run keep >/dev/null
[ "$(cat "$RUNNER_WORKSPACE/swift-packages/workspace-state.json")" = five ] || fail "the older set stayed"
[ ! -e "$RUNNER_WORKSPACE/swift-packages/swift-packages-staged" ] || fail "the new set landed inside the older one"

# Too late: .build is there already, so the take stops and the kept set stays whole.
new_job
build six
out=$(run take)
[[ "$out" == *"not taken"* ]] || fail "take over an existing .build said: $out"
[ "$(cat "$checkout/.build/workspace-state.json")" = six ] || fail "take changed an existing .build"
[ "$(cat "$RUNNER_WORKSPACE/swift-packages/workspace-state.json")" = five ] || fail "a refused take changed the kept set"

if run >/dev/null 2>&1; then fail "a call with no argument passed"; fi
if run other >/dev/null 2>&1; then fail "a call with an unknown argument passed"; fi

echo "ci-swift-packages.test.sh: all cases passed"
