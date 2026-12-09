#!/usr/bin/env bash
# Fixture tests for ci-stable-source-mtimes.sh: throwaway git repos only, no build. Needs just
# bash, git, touch and xargs, so it runs in the swift:*-noble image (GNU) and on macOS (BSD).
set -euo pipefail

SOURCE_SCRIPT="$(cd "$(dirname "$0")" && pwd)/ci-stable-source-mtimes.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# The script refuses to run outside CI; these are throwaway clones, so opt in explicitly.
export ANGLESITE_ALLOW_SOURCE_MTIMES=1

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
  # The script acts on the checkout it lives in, so the fixture carries its own copy.
  mkdir scripts
  cp "$SOURCE_SCRIPT" scripts/ci-stable-source-mtimes.sh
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

"$WORK/first/scripts/ci-stable-source-mtimes.sh"
# From a subdirectory: the script must still cover the whole checkout.
(cd "$WORK/second/Sources/A" && ../../scripts/ci-stable-source-mtimes.sh)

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
# As root (the linux-build-test container), hand the checkout to another user first: git
# then refuses it as "dubious ownership" unless the script arranges for it to be trusted,
# which is how the real CI checkout looks from inside that container.
if [ "$(id -u)" = 0 ]; then
  chown -R 65534 "$WORK/third"
  if git -C "$WORK/third" status >/dev/null 2>&1; then
    echo "note: git did not object to the foreign-owned fixture; ownership case not exercised"
  else
    echo "foreign-owned fixture: plain git refuses it, as in CI"
  fi
fi
"$WORK/third/scripts/ci-stable-source-mtimes.sh"
same_mtime "$WORK/first/Sources/A/one.swift" "$WORK/third/Sources/A/one.swift" || fail "an unchanged file's time moved"
same_mtime "$WORK/first/Sources/A/two.swift" "$WORK/third/Sources/A/two.swift" && fail "a changed file kept its old time"

# Running it twice changes nothing.
touch -r "$WORK/third/Sources/A/two.swift" "$WORK/third-reference"
"$WORK/third/scripts/ci-stable-source-mtimes.sh"
same_mtime "$WORK/third/Sources/A/two.swift" "$WORK/third-reference" || fail "second run changed a time"

# Outside CI and without the opt-in it must refuse, and change nothing.
git clone -q "$WORK/origin" "$WORK/fourth"
touch -r "$WORK/fourth/Sources/A/one.swift" "$WORK/fourth-reference"
if env -u CI -u ANGLESITE_ALLOW_SOURCE_MTIMES "$WORK/fourth/scripts/ci-stable-source-mtimes.sh" 2>/dev/null; then
  fail "ran outside CI without the opt-in"
fi
same_mtime "$WORK/fourth/Sources/A/one.swift" "$WORK/fourth-reference" || fail "refused run still changed a time"

# A git failure must fail the script with git's own error, not a confusing one from touch.
rm -rf "$WORK/fourth/.git"
if output=$("$WORK/fourth/scripts/ci-stable-source-mtimes.sh" 2>&1); then
  fail "succeeded on a directory that is not a git repository"
fi
case "$output" in
  *touch:*) fail "git failure was buried under a touch error: $output" ;;
esac

echo "ci-stable-source-mtimes.test.sh: all checks passed"
