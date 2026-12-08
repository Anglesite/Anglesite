#!/usr/bin/env bash
# Fixture tests for ci-stable-source-mtimes.sh: throwaway git repos only, no build. Needs just
# bash, git, touch and xargs, so it runs in the swift:*-noble image (GNU) and on macOS (BSD).
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/ci-stable-source-mtimes.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
same_mtime() { [ ! "$1" -nt "$2" ] && [ ! "$2" -nt "$1" ]; }
commit() { git -C "$1" -c user.email=test@example.invalid -c user.name=test commit -q -m "$2"; }

# A marker older than every checkout below but far newer than any hash-derived time.
touch "$WORK/before"
sleep 1

git init -q "$WORK/origin"
(
  cd "$WORK/origin"
  mkdir -p Sources/A "dir with space"
  echo 'one' > Sources/A/one.swift
  echo 'two' > Sources/A/two.swift
  echo 'spaced' > "dir with space/file name.txt"
  echo 'dash' > ./-leading-dash.txt
  ln -s Sources/A/one.swift link-to-one
  echo 'doomed' > deleted-later.txt
  git add -A
)
commit "$WORK/origin" init

git clone -q "$WORK/origin" "$WORK/first"
sleep 1
git clone -q "$WORK/origin" "$WORK/second"

# Precondition: two plain checkouts do NOT agree, which is the problem being fixed.
same_mtime "$WORK/first/Sources/A/one.swift" "$WORK/second/Sources/A/one.swift" \
  && fail "fixture checkouts already share an mtime; the test would prove nothing"

rm "$WORK/second/deleted-later.txt"
echo 'untracked' > "$WORK/second/untracked.txt"
touch -r "$WORK/second/untracked.txt" "$WORK/untracked-reference"

(cd "$WORK/first" && "$SCRIPT")
# From a subdirectory: the script must still cover the whole checkout.
(cd "$WORK/second/Sources/A" && "$SCRIPT")

for f in Sources/A/one.swift Sources/A/two.swift "dir with space/file name.txt" ./-leading-dash.txt; do
  same_mtime "$WORK/first/$f" "$WORK/second/$f" || fail "$f differs between two checkouts of the same commit"
  [ "$WORK/first/$f" -nt "$WORK/before" ] && fail "$f was not given a time in the past"
done

same_mtime "$WORK/first/Sources/A/one.swift" "$WORK/first/Sources/A/two.swift" \
  && fail "files with different content got the same time"

# The symlink is stamped itself; its target keeps the time of its own content.
[ -L "$WORK/first/link-to-one" ] || fail "symlink was replaced"
[ "$(readlink "$WORK/first/link-to-one")" = "Sources/A/one.swift" ] || fail "symlink target changed"

[ -e "$WORK/second/deleted-later.txt" ] && fail "a tracked file missing from the working tree was created"
same_mtime "$WORK/second/untracked.txt" "$WORK/untracked-reference" || fail "an untracked file was touched"

# Changing one file (same size) changes that file's time and no other.
echo 'TWO' > "$WORK/origin/Sources/A/two.swift"
git -C "$WORK/origin" add -A
commit "$WORK/origin" change
git clone -q "$WORK/origin" "$WORK/third"
(cd "$WORK/third" && "$SCRIPT")
same_mtime "$WORK/first/Sources/A/one.swift" "$WORK/third/Sources/A/one.swift" || fail "an unchanged file's time moved"
same_mtime "$WORK/first/Sources/A/two.swift" "$WORK/third/Sources/A/two.swift" && fail "a changed file kept its old time"

# Running it twice changes nothing.
touch -r "$WORK/third/Sources/A/two.swift" "$WORK/third-reference"
(cd "$WORK/third" && "$SCRIPT")
same_mtime "$WORK/third/Sources/A/two.swift" "$WORK/third-reference" || fail "second run changed a time"

echo "ci-stable-source-mtimes.test.sh: all checks passed"
