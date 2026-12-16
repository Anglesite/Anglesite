#!/usr/bin/env bash
# Fixture tests for js-coverage-report.sh: a hand-written lcov file only, no Node or vitest.
# Needs just bash, awk and sort, so it runs in the swift:*-noble image (mawk, GNU sort) and on
# macOS (BSD awk and sort).
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/js-coverage-report.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
expect_line() {
  grep -qxF -- "$2" "$1" || { echo "--- output:" >&2; cat "$1" >&2; fail "missing line: $2"; }
}

# Package-relative paths as vitest writes them (v8 and istanbul alike), a nested directory, a
# file at the package root, and a file with no instrumented lines.
cat > "$WORK/fixture.lcov" <<'EOF'
TN:
SF:src/app.ts
FN:1,main
DA:1,1
LF:10
LH:7
end_of_record
TN:
SF:src/auth.ts
LF:10
LH:2
end_of_record
TN:
SF:src/host/mount.ts
LF:4
LH:4
end_of_record
TN:
SF:worker.ts
LF:6
LH:0
end_of_record
TN:
SF:src/types/empty.ts
LF:0
LH:0
end_of_record
EOF

"$SCRIPT" "$WORK/fixture.lcov" > "$WORK/out.md"

expect_line "$WORK/out.md" '| Directory | Lines covered | Lines | Coverage |'
expect_line "$WORK/out.md" '| `src` | 9 | 20 | 45.0% |'
expect_line "$WORK/out.md" '| `src/host` | 4 | 4 | 100.0% |'
expect_line "$WORK/out.md" '| `.` | 0 | 6 | 0.0% |'
expect_line "$WORK/out.md" '| `src/types` | 0 | 0 | 0.0% |'
expect_line "$WORK/out.md" '| **Total** | **13** | **30** | **43.3%** |'
[ "$(wc -l < "$WORK/out.md")" -eq 7 ] || { cat "$WORK/out.md" >&2; fail "expected header, divider, 4 directories and a total"; }

# Rows are in a stable order, so two runs over the same data give the same summary.
"$SCRIPT" "$WORK/fixture.lcov" | cmp -s - "$WORK/out.md" || fail "output is not stable"

# A missing lcov file is an error, not an empty table.
if "$SCRIPT" "$WORK/missing.lcov" > /dev/null 2>&1; then
  fail "a missing lcov file should fail"
fi

echo "js-coverage-report.test.sh: all checks passed"
