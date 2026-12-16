#!/usr/bin/env bash
# Fixture tests for swift-coverage-report.sh --summarize: a hand-written lcov file only, no
# toolchain or build. Needs just bash, awk and sort, so it runs in the swift:*-noble image
# (mawk, GNU sort) and on macOS (BSD awk and sort).
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/swift-coverage-report.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
expect_line() {
  grep -qxF -- "$2" "$1" || { echo "--- output:" >&2; cat "$1" >&2; fail "missing line: $2"; }
}

# Absolute paths as llvm-cov writes them on Linux CI, a relative one, a file outside
# Sources/, and a file with no instrumented lines.
cat > "$WORK/fixture.lcov" <<'EOF'
SF:/__w/Anglesite/Anglesite/Sources/AnglesiteCore/Site/A.swift
DA:1,1
LF:10
LH:7
end_of_record
SF:/__w/Anglesite/Anglesite/Sources/AnglesiteCore/B.swift
LF:10
LH:2
end_of_record
SF:Sources/AnglesiteSiteModel/Package.swift
LF:4
LH:4
end_of_record
SF:/__w/Anglesite/Anglesite/Plugins/Gen/main.swift
LF:6
LH:0
end_of_record
SF:/__w/Anglesite/Anglesite/Sources/AnglesiteBridgeCore/Empty.swift
LF:0
LH:0
end_of_record
EOF

"$SCRIPT" --summarize "$WORK/fixture.lcov" > "$WORK/out.md"

expect_line "$WORK/out.md" '| Target | Lines covered | Lines | Coverage |'
expect_line "$WORK/out.md" '| `AnglesiteCore` | 9 | 20 | 45.0% |'
expect_line "$WORK/out.md" '| `AnglesiteSiteModel` | 4 | 4 | 100.0% |'
expect_line "$WORK/out.md" '| `(other)` | 0 | 6 | 0.0% |'
expect_line "$WORK/out.md" '| `AnglesiteBridgeCore` | 0 | 0 | 0.0% |'
expect_line "$WORK/out.md" '| **Total** | **13** | **30** | **43.3%** |'
[ "$(wc -l < "$WORK/out.md")" -eq 7 ] || { cat "$WORK/out.md" >&2; fail "expected header, divider, 4 targets and a total"; }

# Rows are in a stable order, so two runs over the same data give the same summary.
"$SCRIPT" --summarize "$WORK/fixture.lcov" | cmp -s - "$WORK/out.md" || fail "output is not stable"

# A missing lcov file is an error, not an empty table.
if "$SCRIPT" --summarize "$WORK/missing.lcov" > /dev/null 2>&1; then
  fail "a missing lcov file should fail"
fi

echo "swift-coverage-report.test.sh: all checks passed"
