#!/usr/bin/env bash
# Print a per-directory Markdown coverage table (lines covered / lines / percent) for the lcov
# file a vitest `--coverage` run writes (#2523). CI appends it to the job summary, next to the
# Swift table from scripts/swift-coverage-report.sh.
#
#   js-coverage-report.sh LCOV
#
# vitest writes each source path relative to the package root (`SF:src/host/mount.ts`); a file
# is grouped by its directory (`src/host`), and a file at the package root lands in `.`.
# Reporting only: no threshold, nothing here fails a build on a low number.
set -euo pipefail

[ $# -eq 1 ] || { echo "usage: $0 LCOV" >&2; exit 2; }
lcov=$1
[ -f "$lcov" ] || { echo "js-coverage-report: no lcov file at $lcov" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# LF = lines found (instrumented), LH = lines hit. One SF/LF/LH group per file.
awk '
  /^SF:/ {
    path = substr($0, 4)
    dir = "."
    n = match(path, /\/[^\/]*$/)
    if (n > 0) { dir = substr(path, 1, n - 1) }
    next
  }
  /^LF:/ { found[dir] += substr($0, 4); seen[dir] = 1; next }
  /^LH:/ { hit[dir] += substr($0, 4); next }
  END {
    for (d in seen) {
      pct = found[d] > 0 ? 100 * hit[d] / found[d] : 0
      printf "%s\t%d\t%d\t%.1f\n", d, hit[d], found[d], pct
    }
  }
' "$lcov" | LC_ALL=C sort > "$tmp/rows"

echo "| Directory | Lines covered | Lines | Coverage |"
echo "| --- | ---: | ---: | ---: |"
total_hit=0
total_found=0
while IFS=$'\t' read -r dir hit found pct; do
  echo "| \`$dir\` | $hit | $found | $pct% |"
  total_hit=$((total_hit + hit))
  total_found=$((total_found + found))
done < "$tmp/rows"
awk -v h="$total_hit" -v f="$total_found" \
  'BEGIN { printf "| **Total** | **%d** | **%d** | **%.1f%%** |\n", h, f, (f > 0 ? 100 * h / f : 0) }'
