#!/usr/bin/env bash
# Hands the Swift packages of a CI job that passed on to the next job of the same self-hosted
# runner.
#
# Why: `actions/checkout` empties the workspace, so each job that uses SwiftPM made new working
# copies of all packages and unpacked WebRTC again: about 45 seconds before its build started
# (measured 2026-12-30). SwiftPM keeps what it downloaded in four entries of `.build`. Only those
# move here, never what a build made, so every job still compiles everything itself.
#
#   take   moves the kept packages into `.build`. Run it before the first `swift` command.
#   keep   moves them out again. Run it last, and only in a job that passed.
#
# The packages move, they are never copied, so they are in one place at a time: a job that fails or
# is cancelled keeps nothing, and the job after it gets all packages again. A damaged package can
# therefore fail one job, but not all later ones (that happened to the Xcode project job on
# 2026-12-27). SwiftPM compares the packages with Package.resolved, so a job with other versions
# gets those.
#
# They stay beside the checkout, in this runner's own work folder. The runners of one Mac do not
# share them, because `workspace-state.json` holds absolute paths. RUNNER_TEMP is on the same disk,
# and the runner empties it for each job, so what is put there needs no clean-up.
set -euo pipefail

usage() { echo "usage: $0 take|keep" >&2; exit 64; }
[ $# -eq 1 ] || usage
: "${RUNNER_WORKSPACE:?is set by GitHub Actions}" "${RUNNER_TEMP:?is set by GitHub Actions}"

cd "$(dirname "$0")/.."
kept="$RUNNER_WORKSPACE/swift-packages"
# workspace-state.json is last: without it SwiftPM resolves the packages from the start.
entries=(repositories checkouts artifacts workspace-state.json)

case "$1" in
  take)
    if [ ! -d "$kept" ]; then
      echo "No packages kept: SwiftPM gets all of them again."
      exit 0
    fi
    if [ -e .build ]; then
      # Slower, but not wrong: this job gets its own packages.
      echo "::warning title=Swift packages not taken::.build exists already. Run this before the first swift command."
      exit 0
    fi
    # One rename first, so a job that is cancelled in the loop cannot leave a part of them behind.
    taken="$RUNNER_TEMP/swift-packages-taken"
    mv "$kept" "$taken"
    mkdir .build
    for entry in "${entries[@]}"; do
      if [ -e "$taken/$entry" ]; then mv "$taken/$entry" ".build/$entry"; fi
    done
    echo "Took the packages of the last job that passed."
    ;;
  keep)
    for entry in repositories checkouts workspace-state.json; do
      if [ ! -e ".build/$entry" ]; then
        echo "Nothing kept: .build/$entry is missing."
        exit 0
      fi
    done
    staged="$RUNNER_TEMP/swift-packages-staged"
    mkdir "$staged"
    for entry in "${entries[@]}"; do
      if [ -e ".build/$entry" ]; then mv ".build/$entry" "$staged/$entry"; fi
    done
    # Only a job that did not take them first finds older ones here.
    if [ -e "$kept" ]; then mv "$kept" "$RUNNER_TEMP/swift-packages-replaced"; fi
    mv "$staged" "$kept"
    echo "Kept the packages for the next job on this runner."
    ;;
  *) usage ;;
esac
