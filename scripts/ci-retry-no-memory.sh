#!/usr/bin/env bash
# Runs a command, and runs it once more if it failed with "errno=12 (Cannot allocate memory)".
#
# Why: on the self-hosted Mac the linker sometimes cannot open the SDK's files while SwiftPM
# compiles the manifests of all packages at once. It did so 3 times in 116 jobs (2026-12-31 and
# 2027-01-01), each time while the other runner deleted its last build folder. No code was wrong.
# Any other failure is reported at once, so this hides nothing that a change can cause.
#
# Usage: scripts/ci-retry-no-memory.sh <command> [argument…]
# ANGLESITE_RETRY_WAIT_SECONDS: how long to wait before the second run (default: 30).
set -uo pipefail

[ $# -ge 1 ] || { echo "usage: $0 <command> [argument…]" >&2; exit 64; }
log=$(mktemp "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/ci-retry.XXXXXX")
trap 'rm -f "$log"' EXIT

"$@" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}
if [ "$status" -ne 0 ] && LC_ALL=C grep -a 'errno=12 (Cannot allocate memory)' "$log" >/dev/null; then
  echo "::warning title=Linker had no memory::The command failed with errno=12, so it runs once more."
  sleep "${ANGLESITE_RETRY_WAIT_SECONDS:-30}"
  "$@"
  status=$?
fi
exit "$status"
