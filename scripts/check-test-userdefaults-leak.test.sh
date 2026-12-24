#!/usr/bin/env bash
#
# Exercises scripts/check-test-userdefaults-leak.sh, above all its --clean-leftovers option: what
# it deletes, what it must keep, and that the check still fails on a suite left after it. Uses
# throwaway scratch and home folders only. Runs in CI's linux-build-test lane; also passes on
# bash 3.2, the macOS runners' /bin/bash.
set -euo pipefail

script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check-test-userdefaults-leak.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
status=0
out=""

# The scratch folder's own name starts with the prefix on purpose: it must survive.
scratch="$work/test-anglesite-root"
home="$work/home"
prefs="$home/Library/Preferences"

fail() { echo "FAIL [$1]: $2" >&2; printf '%s\n' "$out" | sed 's/^/     /' >&2; failures=$((failures + 1)); }

reset() {
  rm -rf "$scratch" "$home"
  mkdir -p "$scratch" "$prefs"
}

suite() { # <name>: a suite as TemporaryUserDefaults leaves it
  mkdir -p "$scratch/$1"
  echo plist > "$scratch/$1/$1.plist"
}

run() { # [arguments]: sets $status and $out
  status=0
  out=$(env GITHUB_ACTIONS="${actions-true}" HOME="$home" ANGLESITE_TEST_SCRATCH_DIR="$scratch" "$script" "$@" 2>&1) || status=$?
}

expect_status() { [ "$status" -eq "$2" ] || fail "$1" "want exit $2, got $status"; }
expect_out() { [[ "$out" == *"$2"* ]] || fail "$1" "output does not mention: $2"; }
expect_kept() { [ -e "$2" ] || fail "$1" "deleted $2"; }
expect_gone() { [ ! -e "$2" ] && [ ! -L "$2" ] || fail "$1" "did not delete $2"; }

t="clean: deletes leftover suites and prints them"
reset; suite test-anglesite-A; suite test-anglesite-label-B; mkdir "$scratch/test-anglesite-empty"
run --clean-leftovers
expect_status "$t" 0
expect_gone "$t" "$scratch/test-anglesite-A"
expect_gone "$t" "$scratch/test-anglesite-label-B"
expect_gone "$t" "$scratch/test-anglesite-empty"
expect_kept "$t" "$scratch"
expect_out "$t" "$scratch/test-anglesite-A"
expect_out "$t" "test-anglesite-label-B.plist"
run
expect_status "$t, then the check passes" 0

t="clean: keeps everything else"
reset; suite test-anglesite-A
mkdir -p "$scratch/other/test-anglesite-nested" "$scratch/my-test-anglesite-x" "$work/outside"
echo keep > "$work/outside/file"
ln -s "$work/outside" "$scratch/test-anglesite-link"
echo plist > "$prefs/test-anglesite-P.plist"
run --clean-leftovers
expect_status "$t" 0
expect_gone "$t" "$scratch/test-anglesite-A"
expect_gone "$t" "$scratch/test-anglesite-link"
expect_kept "$t" "$work/outside/file"
expect_kept "$t" "$scratch/other/test-anglesite-nested"
expect_kept "$t" "$scratch/my-test-anglesite-x"
expect_kept "$t" "$prefs/test-anglesite-P.plist"

t="clean: keeps a suite that holds an unexpected file"
reset; suite test-anglesite-A; suite test-anglesite-B
echo notes > "$scratch/test-anglesite-A/notes.txt"
run --clean-leftovers
expect_status "$t" 1
expect_kept "$t" "$scratch/test-anglesite-A/test-anglesite-A.plist"
expect_kept "$t" "$scratch/test-anglesite-A/notes.txt"
expect_gone "$t" "$scratch/test-anglesite-B"
expect_out "$t" "notes.txt"

t="clean: nothing to do"
reset; run --clean-leftovers
expect_status "$t" 0
rm -rf "$scratch"; run --clean-leftovers
expect_status "$t, no scratch folder yet" 0

t="clean: refuses outside GitHub Actions"
reset; suite test-anglesite-A
actions="" run --clean-leftovers
expect_status "$t" 64
expect_kept "$t" "$scratch/test-anglesite-A"

t="check: a suite left after the clean-up still fails, and is not deleted"
reset; suite test-anglesite-old
run --clean-leftovers
suite test-anglesite-new
run
expect_status "$t" 1
expect_out "$t" "test-anglesite-new"
expect_kept "$t" "$scratch/test-anglesite-new"

t="check: a plist in Preferences fails"
reset; echo plist > "$prefs/test-anglesite-P.plist"
run
expect_status "$t" 1

t="an unknown option is refused"
reset; suite test-anglesite-A
run --clean
expect_status "$t" 64
expect_kept "$t" "$scratch/test-anglesite-A"

if [ "$failures" -gt 0 ]; then
  echo "$failures check-test-userdefaults-leak check(s) failed." >&2
  exit 1
fi
echo "check-test-userdefaults-leak.test.sh: all cases passed"
