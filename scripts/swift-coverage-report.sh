#!/usr/bin/env bash
# Turn the coverage data from one or more `swift test --enable-code-coverage` runs into an
# lcov file and a per-target Markdown table (lines covered / lines / percent).
#
#   swift-coverage-report.sh LCOV_OUT PROFDATA [PROFDATA...]
#       Merges the given .profdata files, exports lcov for the package's test binary to
#       LCOV_OUT, and prints the Markdown table on stdout (CI appends it to the job summary).
#   swift-coverage-report.sh --summarize LCOV
#       Prints the Markdown table for an existing lcov file. No toolchain needed; this is the
#       part scripts/swift-coverage-report.test.sh checks.
#
# Why several .profdata files: each `swift test --enable-code-coverage` run deletes the
# previous run's coverage directory before it starts, and CI runs the suites in two processes
# (the parallel run, then the timing-sensitive suites in isolation, #1344). The caller copies
# `.build/debug/codecov/default.profdata` aside after the first run and passes both here.
#
# Only first-party sources are counted: anything under `.build/` (dependency checkouts) or
# `Tests/` is excluded. A file is grouped by the directory after `Sources/`; anything else
# lands in "(other)". Reporting only: no threshold, nothing here fails a build on a low number.
set -euo pipefail

summarize() {
  local lcov=$1
  [ -f "$lcov" ] || { echo "swift-coverage-report: no lcov file at $lcov" >&2; return 1; }
  # LF = lines found (instrumented), LH = lines hit. One SF/LF/LH group per file.
  awk '
    /^SF:/ {
      path = substr($0, 4)
      target = "(other)"
      rest = ""
      n = index(path, "/Sources/")
      if (substr(path, 1, 8) == "Sources/") { rest = substr(path, 9) }
      else if (n > 0) { rest = substr(path, n + 9) }
      if (rest != "") {
        slash = index(rest, "/")
        if (slash > 0) { target = substr(rest, 1, slash - 1) }
      }
      next
    }
    /^LF:/ { found[target] += substr($0, 4); seen[target] = 1; next }
    /^LH:/ { hit[target] += substr($0, 4); next }
    END {
      for (t in seen) {
        pct = found[t] > 0 ? 100 * hit[t] / found[t] : 0
        printf "%s\t%d\t%d\t%.1f\n", t, hit[t], found[t], pct
      }
    }
  ' "$lcov" | LC_ALL=C sort > "$tmp/rows"

  echo "| Target | Lines covered | Lines | Coverage |"
  echo "| --- | ---: | ---: | ---: |"
  local total_hit=0 total_found=0 target hit found pct
  while IFS=$'\t' read -r target hit found pct; do
    echo "| \`$target\` | $hit | $found | $pct% |"
    total_hit=$((total_hit + hit))
    total_found=$((total_found + found))
  done < "$tmp/rows"
  awk -v h="$total_hit" -v f="$total_found" \
    'BEGIN { printf "| **Total** | **%d** | **%d** | **%.1f%%** |\n", h, f, (f > 0 ? 100 * h / f : 0) }'
}

tool() {
  if command -v "$1" > /dev/null 2>&1; then
    command -v "$1"
  elif command -v xcrun > /dev/null 2>&1; then
    xcrun --find "$1"
  else
    echo "swift-coverage-report: $1 not found" >&2
    return 1
  fi
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

if [ "${1:-}" = "--summarize" ]; then
  [ $# -eq 2 ] || { echo "usage: $0 --summarize LCOV" >&2; exit 2; }
  summarize "$2"
  exit 0
fi

[ $# -ge 2 ] || { echo "usage: $0 LCOV_OUT PROFDATA [PROFDATA...]" >&2; exit 2; }
lcov_out=$1
shift
for profdata in "$@"; do
  [ -f "$profdata" ] || { echo "swift-coverage-report: no coverage data at $profdata" >&2; exit 1; }
done

cd "$(dirname "$0")/.."

# The package's single test product: an executable on Linux, a bundle on macOS.
test_product=$(find .build/debug/ -maxdepth 1 -name '*PackageTests.xctest' | head -n 1)
[ -n "$test_product" ] || { echo "swift-coverage-report: no *PackageTests.xctest under .build/debug" >&2; exit 1; }
if [ -d "$test_product" ]; then
  test_binary="$test_product/Contents/MacOS/$(basename "$test_product" .xctest)"
else
  test_binary=$test_product
fi

"$(tool llvm-profdata)" merge -sparse "$@" -o "$tmp/merged.profdata"
"$(tool llvm-cov)" export -format=lcov \
  -instr-profile "$tmp/merged.profdata" \
  -ignore-filename-regex '(^|/)(\.build|Tests)/' \
  "$test_binary" > "$lcov_out"

summarize "$lcov_out"
