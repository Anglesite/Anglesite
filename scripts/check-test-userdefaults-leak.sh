#!/usr/bin/env bash
# Fails if a `swift test` run left test `UserDefaults` suites behind (#1727).
#
# Every test suite that needs defaults goes through AnglesiteTestSupport's
# TemporaryUserDefaults, which persists the suite as a path-shaped domain inside a
# `$TMPDIR/test-anglesite-*` scratch directory and deletes that directory in cleanup().
# The in-suite assertions can only observe what happens while the test process is alive;
# whether cfprefsd writes a domain back out at process exit (the mechanism behind the
# original ~/Library/Preferences leak) is only visible from another process afterwards. So
# run this as a SEPARATE process after `swift test` has exited — CI does, in build-test.
#
# Two places are checked: the helper's scratch directory (a leftover means cleanup() did not
# run or did not work) and ~/Library/Preferences (a `test-anglesite-*.plist` there means a
# suite regressed to a plain `UserDefaults(suiteName:)` name, which cfprefsd never reclaims).
# On a Mac that still carries the pre-#1727 backlog, clear it once first:
#   rm ~/Library/Preferences/test-anglesite-*.plist
#
# Usage:
#   scripts/check-test-userdefaults-leak.sh                    # check, after the tests
#   scripts/check-test-userdefaults-leak.sh --clean-leftovers  # CI only, before the tests
#
# --clean-leftovers deletes the suites that an earlier job left in the scratch directory. A
# crashed or cancelled test process never reaches cleanup(), and the self-hosted Mac is not
# wiped between jobs, so without this one crash fails the check above in every later job. It
# deletes only entries directly in that directory whose name starts with `test-anglesite-`, and
# prints each one with its contents first. It keeps (and fails on) an entry that holds a file
# the helper did not write. It never touches ~/Library/Preferences: that folder belongs to the
# whole account, and a plist there is a test bug to fix.
#
# It cannot delete the live suites of another job: a runner takes one job at a time, and no two
# runners share a scratch directory. scripts/setup-selfhosted-mac-runner.sh gives each runner
# its own; for a runner installed before that, a step of each workflow that runs the tests does.
# A developer's Mac has no such rule, so the option refuses to run outside GitHub Actions.
set -u

prefix="test-anglesite-"
# Where TemporaryUserDefaults puts its suites: ANGLESITE_TEST_SCRATCH_DIR if set (each
# self-hosted CI runner sets its own), else Foundation's temporary directory, which on Darwin is
# the per-user confstr directory (/var/folders/.../T/) before $TMPDIR, else /tmp.
tmpdir="${ANGLESITE_TEST_SCRATCH_DIR:-}"
[ -n "$tmpdir" ] || tmpdir=$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)
[ -n "$tmpdir" ] || tmpdir="${TMPDIR:-/tmp}"
status=0

case "${1:-}" in
  '') ;;
  --clean-leftovers)
    if [ "${GITHUB_ACTIONS:-}" != true ]; then
      echo "--clean-leftovers is for CI only: here it could delete the suites of a test run in progress" >&2
      exit 64
    fi
    found=0
    # -mindepth 1: never the scratch directory itself. A symbolic link is unlinked, not followed.
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      found=$((found + 1))
      echo "Left by an earlier job: $entry"
      find "$entry" -mindepth 1 | sed 's/^/  holds /'
      if [ -n "$(find "$entry" -mindepth 1 ! -name "${prefix}*")" ]; then
        echo "::error title=Unexpected file in a leftover test suite::Not deleted: $entry holds a file that the tests did not write"
        status=1
      elif rm -rf "$entry"; then
        echo "  deleted"
      else
        echo "::error title=Cannot delete a leftover test suite::$entry"
        status=1
      fi
    done <<EOF
$(find "$tmpdir" -mindepth 1 -maxdepth 1 -name "${prefix}*" 2>/dev/null | sort)
EOF
    [ "$found" -gt 0 ] || echo "OK: no earlier job left ${prefix}* suites in $tmpdir"
    exit "$status"
    ;;
  *)
    echo "usage: $0 [--clean-leftovers]" >&2
    exit 64
    ;;
esac

scratch=$(find "$tmpdir" -mindepth 1 -maxdepth 1 -name "${prefix}*" 2>/dev/null | sort)
if [ -n "$scratch" ]; then
  echo "::error title=Leaked test UserDefaults scratch suites::$(printf '%s\n' "$scratch" | wc -l | tr -d ' ') left in $tmpdir"
  printf '%s\n' "$scratch"
  status=1
fi

prefs="$HOME/Library/Preferences"
leaked=$(ls "$prefs" 2>/dev/null | grep "^${prefix}" | sort)
if [ -n "$leaked" ]; then
  echo "::error title=Test UserDefaults suites in ~/Library/Preferences::$(printf '%s\n' "$leaked" | wc -l | tr -d ' ') ${prefix}*.plist under $prefs (first 10 shown)"
  printf '%s\n' "$leaked" | head -10
  status=1
fi

if [ "$status" -eq 0 ]; then
  echo "OK: no ${prefix}* suites left in $tmpdir or $prefs"
fi
exit "$status"
