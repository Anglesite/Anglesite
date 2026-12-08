#!/usr/bin/env bash
#
# Exercises scripts/annotate-swift-log.sh against fixture logs and a throwaway
# workspace (#2405). The failure lines are copied from real `swift test` runs
# in the swift:6.3.3-noble image:
#
#   * compiler error with an absolute path -> repo-relative file= annotation
#   * failing Swift Testing tests          -> one annotation per issue, file
#     name resolved to its repo-relative path (plain, parameterized, thrown),
#     with a display name ("…") or without one (bare function name)
#   * file name that two files share       -> annotation with no file=
#   * issue with no source location        -> annotation with no file=
#   * compile errors and test failures     -> compile errors annotated first
#   * passing / unrelated log              -> no annotations, log tail in summary
#   * duplicate issue lines                -> annotated once
#
# Runs in CI's linux-build-test lane (ci.yml). Needs only bash, grep, sed and
# find, so it runs the same on macOS. Run it locally after changing
# annotate-swift-log.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="$SCRIPT_DIR/annotate-swift-log.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

overall_status=0
pass() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  overall_status=1
}

# A workspace with one uniquely named test file, one name used twice, and a
# copy under .build that the resolver must ignore.
WS="$tmp/ws"
mkdir -p "$WS/Tests/CoreTests" "$WS/Tests/A" "$WS/Tests/B" "$WS/.build/checkouts/x"
touch "$WS/Tests/CoreTests/RunLoggingTests.swift"
touch "$WS/Tests/A/SharedName.swift" "$WS/Tests/B/SharedName.swift"
touch "$WS/.build/checkouts/x/RunLoggingTests.swift"

# run_case <name> <log-text> — runs the script; sets OUT (stdout) and SUM (summary).
run_case() {
  local log="$tmp/$1.log"
  printf '%s\n' "$2" >"$log"
  : >"$tmp/$1.summary"
  if ! OUT="$(GITHUB_WORKSPACE="$WS" GITHUB_STEP_SUMMARY="$tmp/$1.summary" bash "$TARGET" "$log" "label")"; then
    fail "$1: script exited non-zero (it must always exit 0)"
  fi
  SUM="$(cat "$tmp/$1.summary")"
}

expect_out() { # <case> <fixed string>
  if printf '%s\n' "$OUT" | grep -qF -- "$2"; then pass "$1"; else
    fail "$1: missing in output: $2"
    printf '%s\n' "$OUT" | sed 's/^/     | /'
  fi
}
expect_sum() {
  if printf '%s\n' "$SUM" | grep -qF -- "$2"; then pass "$1"; else
    fail "$1: missing in summary: $2"
  fi
}
count_annotations() { printf '%s\n' "$OUT" | grep -c '^::error ' || true; }

# --- compiler error ----------------------------------------------------------
run_case compile "Building for debugging...
$WS/Tests/CoreTests/RunLoggingTests.swift:13:31: error: cannot convert value of type 'String' to specified type 'Int'
error: fatalError"
expect_out "compile error: repo-relative file= annotation" \
  "::error file=Tests/CoreTests/RunLoggingTests.swift,line=13,col=31,title=Swift error::cannot convert value of type 'String' to specified type 'Int'"
expect_sum "compile error: sentinel explained" "not a compiler crash"

# --- failing tests -------------------------------------------------------------
run_case tests '◇ Test "probe" started.
✘ Test "run streams both pipes" recorded an issue at RunLoggingTests.swift:16:9: Expectation failed: (1 + 1 → 2) == 3
✘ Test "parameterized probe" recorded an issue with 1 argument n → 2 at RunLoggingTests.swift:6:31: Expectation failed: (n → 2) == 3
✘ Test "throwing probe" recorded an issue at RunLoggingTests.swift:7:6: Caught error: ProbeError()
✘ Test "run streams both pipes" recorded an issue at RunLoggingTests.swift:16:9: Expectation failed: (1 + 1 → 2) == 3
✘ Test "run streams both pipes" failed after 0.006 seconds with 1 issue.
✘ Test run with 5 tests in 1 suite failed after 0.008 seconds with 3 issues.'
expect_out "test failure: file resolved, .build copy ignored" \
  '::error file=Tests/CoreTests/RunLoggingTests.swift,line=16,col=9,title=Test failed::Test "run streams both pipes": Expectation failed: (1 + 1 → 2) == 3'
expect_out "parameterized test: arguments kept in message" \
  '::error file=Tests/CoreTests/RunLoggingTests.swift,line=6,col=31,title=Test failed::Test "parameterized probe" with 1 argument n → 2: Expectation failed: (n → 2) == 3'
expect_out "thrown error: annotated" \
  'line=7,col=6,title=Test failed::Test "throwing probe": Caught error: ProbeError()'
n="$(count_annotations)"
if [ "$n" = 3 ]; then pass "duplicate issue line annotated once (3 annotations)"; else fail "expected 3 annotations, got $n"; fi
expect_sum "summary lists failing tests" '**3 failing test issue(s)**'
expect_sum "summary keeps the log tail" "Last 40 log lines:"
expect_out "final count line" "Annotated 3 of 0 distinct error(s) and 3 failing test issue(s)"

# --- tests with no display name (bare function name, no quotes) ----------------
# Real swift:6.3.3-noble output for `@Test func plainProbe()` and a parameterized
# `@Test(arguments:) func paramProbe(n:)`.
run_case unnamed '✘ Test plainProbe() recorded an issue at RunLoggingTests.swift:2:27: Expectation failed: 1 == 2
✘ Test paramProbe(n:) recorded an issue with 1 argument n → 2 at RunLoggingTests.swift:5:56: Expectation failed: (n → 2) == 3
✘ Test bareNoLocation() recorded an issue: Issue recorded'
expect_out "unnamed test: annotated" \
  '::error file=Tests/CoreTests/RunLoggingTests.swift,line=2,col=27,title=Test failed::Test plainProbe(): Expectation failed: 1 == 2'
expect_out "unnamed parameterized test: annotated with arguments" \
  '::error file=Tests/CoreTests/RunLoggingTests.swift,line=5,col=56,title=Test failed::Test paramProbe(n:) with 1 argument n → 2: Expectation failed: (n → 2) == 3'
expect_out "unnamed test with no location: annotated" \
  '::error title=Test failed (log line 3)::Test bareNoLocation(): Issue recorded'

# --- a quote in the message must not stretch the name -------------------------
run_case quote '✘ Test "named" recorded an issue at RunLoggingTests.swift:8:3: Expectation failed: (s → "a") == "b"'
expect_out "quote in message: name stops at its closing quote" \
  'line=8,col=3,title=Test failed::Test "named": Expectation failed: (s → "a") == "b"'

# --- ambiguous file name / no location ---------------------------------------
run_case ambiguous '✘ Test "shared" recorded an issue at SharedName.swift:3:5: Expectation failed: false
✘ Test "nowhere" recorded an issue: Issue recorded
✘ Test "missing file" recorded an issue at NotInWorkspace.swift:9:1: Expectation failed: false'
expect_out "shared file name: no file=, name and line in title" \
  '::error title=Test failed (SharedName.swift%3A3; log line 1)::Test "shared": Expectation failed: false'
expect_out "no source location: annotation without file=" \
  '::error title=Test failed (log line 2)::Test "nowhere": Issue recorded'
expect_out "unknown file name: no file=" \
  '::error title=Test failed (NotInWorkspace.swift%3A9; log line 3)::Test "missing file": Expectation failed: false'

# --- compile errors take the annotation slots first ----------------------------
mixed="✘ Test \"late\" recorded an issue at RunLoggingTests.swift:1:1: Expectation failed: false"
for i in 1 2 3 4 5 6 7 8 9 10; do
  mixed="$mixed
$WS/Tests/CoreTests/RunLoggingTests.swift:$i:1: error: problem $i"
done
run_case mixed "$mixed"
n="$(count_annotations)"
if [ "$n" = 10 ]; then pass "annotation cap of 10 kept"; else fail "expected 10 annotations, got $n"; fi
if printf '%s\n' "$OUT" | grep -q 'title=Test failed'; then
  fail "a test annotation took a slot before the compile errors"
else
  pass "compile errors annotated before test failures"
fi
expect_sum "mixed: test still listed in summary" '**1 failing test issue(s)**'

# --- nothing to annotate -------------------------------------------------------
run_case clean '✔ Test run with 5 tests in 1 suite passed after 0.008 seconds.
some other failure'
n="$(count_annotations)"
if [ "$n" = 0 ]; then pass "clean log: no annotations"; else fail "clean log: expected 0 annotations, got $n"; fi
expect_sum "clean log: fallback text" "No \`error:\` compiler diagnostics or failing tests found"

exit "$overall_status"
