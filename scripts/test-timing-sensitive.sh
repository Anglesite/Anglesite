#!/usr/bin/env bash
#
# Run the timing-sensitive suites (real sockets, real subprocess spawns, wall-clock
# budget assertions) in their own low-concurrency swift test invocation, isolated from
# build-test's ~4,700-test `swift test --parallel` run.
#
# Why: build-test's shared GCD/dispatch thread pool gets oversubscribed under full
# parallel load badly enough that these suites miss their own real-I/O deadlines — not a
# code defect, a scheduling one. PR #1289 saw build-test fail 7/7 times on an unmodified
# commit, rotating through VsockTCPProxyTests, E2EServerReadinessTests, and
# AuditCommandTests with no code changes between retries. See #1344 for the full
# writeup and scripts/lib/timing-sensitive-tests.sh for the suite list and inclusion
# criteria.
#
# Deliberately does NOT pass --parallel: `swift test`'s default is already
# --no-parallel (confirmed via `swift test --help`), which is exactly the "less
# concurrent load" the suites below need — no extra flag required.
#
# Prerequisites:
#   - macOS: Xcode 27+ toolchain selected (CI selects the newest installed Xcode before
#     invoking this script; locally, point DEVELOPER_DIR at one).
#   - Linux: the swift:6.3.3-noble image's toolchain (the linux-build-test lane runs this
#     script too; there the filter matches only the suites the off-Darwin manifest builds).
#   - Optional: the sidecar e2e suites in the filter (MCPClientHTTPEndToEndTests,
#     AppliesEditEndToEndTests, #2466) cold-start a real `node` MCP sidecar. They run when
#     a Node 22+ binary and a sidecar checkout (ANGLESITE_PLUGIN_PATH, or ../anglesite-skills) are
#     found, and skip otherwise.
#
# Usage:
#   scripts/test-timing-sensitive.sh [extra swift test arguments]
#
# Extra arguments go to `swift test` unchanged. The linux-build-test lane passes
# --enable-code-coverage, so this run reuses that lane's instrumented build instead of
# rebuilding every module without coverage (and adds these suites to the coverage report).
#
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/lib/timing-sensitive-tests.sh

echo "Running timing-sensitive suites in isolation: $TIMING_SENSITIVE_TEST_FILTER"
# Through swift-test.sh, so ANGLESITE_TEST_LOCK=always (set by build-test on macOS) makes these
# suites wait for the machine-wide test lock; with its default they run unlocked, as before.
exec scripts/swift-test.sh -c debug --filter "$TIMING_SENSITIVE_TEST_FILTER" "$@"
