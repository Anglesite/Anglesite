#!/usr/bin/env bash
#
# Exercises scripts/refresh-xcodeproj.sh (#2627) against a throwaway repo, with an `xcodegen` stub
# that does what the real one does to the project: delete the directory, then write a new one.
#
#   * current project            -> directory and files are the very same ones afterwards
#   * build phase environment    -> build settings don't get into the project
#   * stale project              -> file updated; directory, user data and a process working in
#                                   the directory survive
#   * ANGLESITE_XCODEPROJ_CURRENT=1 -> xcodegen not run
#   * no project yet             -> created
#   * scheme no longer generated -> removed
#   * xcodegen fails             -> script fails, project untouched
#   * xcodegen writes elsewhere  -> script fails instead of reporting the project as current
#   * xcodegen not installed     -> warns, exits 0
#   * scripts/build-app.sh       -> regenerates once in place, then tells the build phases to skip
#   * git hooks                  -> `git commit --amend` keeps the project directory
#   * project.yml                -> no build phase calls xcodegen itself
#
# Runs in CI's linux-build-test lane (ci.yml): it needs only bash, coreutils, findutils, git,
# grep and diffutils.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

tmp=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

overall_status=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; overall_status=1; }
check() { local name="$1"; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }

# ---- Fixture ----------------------------------------------------------------------------------

repo="$tmp/repo"
project="$repo/Anglesite.xcodeproj"
mkdir -p "$repo/scripts" "$repo/Sources"
cp "$SCRIPT_DIR/refresh-xcodeproj.sh" "$SCRIPT_DIR/build-app.sh" "$repo/scripts/"
cp -R "$SCRIPT_DIR/git-hooks" "$repo/scripts/"
rm "$repo/scripts/git-hooks/pre-commit"  # checks the app's string catalog, which isn't here
printf '.build/\nAnglesite.xcodeproj/\n' > "$repo/.gitignore"
echo "name: Anglesite" > "$repo/project.yml"
echo a > "$repo/Sources/A.swift"
git init -q -b main "$repo"
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name "Refresh Test"

# The stub's "project" is the directory name, the spec, the source list and PROJECT_DIR (the real
# xcodegen replaces ${PROJECT_DIR} in the spec if it is set), so it differs when any of them does.
# Like the real xcodegen, it follows a linked spec to its directory. The mode is a file, not a
# variable, because the script under test clears the environment.
stubs="$tmp/stubs"
calls="$tmp/xcodegen.log"
mkdir -p "$stubs"
cat > "$stubs/xcodegen" <<STUB
#!/usr/bin/env bash
set -euo pipefail
echo run >> "$calls"
case "\$(cat "$tmp/mode" 2>/dev/null)" in
  fail) echo "spec error" >&2; exit 1 ;;
  elsewhere) exit 0 ;;
esac
cd "\$(dirname "\$(readlink -f project.yml)")"
rm -rf Anglesite.xcodeproj
mkdir -p Anglesite.xcodeproj/xcshareddata/xcschemes
{ basename "\$PWD"; cat project.yml; ls Sources; echo "\${PROJECT_DIR:-}"; } > Anglesite.xcodeproj/project.pbxproj
echo scheme > Anglesite.xcodeproj/xcshareddata/xcschemes/Anglesite.xcscheme
STUB
cat > "$stubs/xcodebuild" <<STUB
#!/usr/bin/env bash
echo "current=\${ANGLESITE_XCODEPROJ_CURRENT:-} args=\$*" > "$tmp/xcodebuild.log"
STUB
chmod +x "$stubs/xcodegen" "$stubs/xcodebuild"
export PATH="$stubs:$PATH"
unset ANGLESITE_XCODEPROJ_CURRENT

snapshot() { (cd "$project" && find . -exec ls -di {} + | sort -k2); }
runs() { if [[ -f "$calls" ]]; then grep -c run "$calls"; else echo 0; fi; }
refresh() { (cd / && "$repo/scripts/refresh-xcodeproj.sh") > "$tmp/out" 2>&1; }
no_scratch_left() { [[ -z "$(ls -A "$repo/.build")" ]]; }

# ---- No project yet ---------------------------------------------------------------------------

check "no project: succeeds" refresh
check "no project: created" grep -qx A.swift "$project/project.pbxproj"
check "no project: no out-of-date warning" test ! -s "$tmp/out"
mkdir -p "$project/xcuserdata"
echo mine > "$project/xcuserdata/state"

# ---- Current project --------------------------------------------------------------------------

before="$(snapshot)"
check "current: succeeds" refresh
check "current: nothing replaced" test "$(snapshot)" = "$before"
check "current: says nothing" test ! -s "$tmp/out"
check "current: scratch directory removed" no_scratch_left

export PROJECT_DIR="$repo"
check "build phase environment: succeeds" refresh
unset PROJECT_DIR
check "build phase environment: nothing replaced" test "$(snapshot)" = "$before"

# ---- Stale project ----------------------------------------------------------------------------

echo b > "$repo/Sources/B.swift"
dir_before="$(ls -di "$project")"
echo old > "$project/xcshareddata/xcschemes/Removed.xcscheme"
scheme_before="$(ls -i "$project/xcshareddata/xcschemes/Anglesite.xcscheme")"
# Stands in for a compile in flight: its working directory is the project directory.
mkfifo "$tmp/go"
(cd "$project" && read -r _ < "$tmp/go" && ls project.pbxproj) > "$tmp/worker" 2>&1 &
worker=$!
check "stale: succeeds" refresh
echo go > "$tmp/go"
check "stale: process in the project directory still works" wait "$worker"
check "stale: new source is in the project" grep -qx B.swift "$project/project.pbxproj"
check "stale: named after the repo, not the scratch directory" grep -qx repo "$project/project.pbxproj"
check "stale: directory not replaced" test "$(ls -di "$project")" = "$dir_before"
check "stale: unchanged file not replaced" \
  test "$(ls -i "$project/xcshareddata/xcschemes/Anglesite.xcscheme")" = "$scheme_before"
check "stale: scheme no longer generated is removed" \
  test ! -e "$project/xcshareddata/xcschemes/Removed.xcscheme"
check "stale: user data kept" grep -qx mine "$project/xcuserdata/state"
check "stale: warns" grep -q "^warning: .*out of date" "$tmp/out"
check "stale: scratch directory removed" no_scratch_left
check "stale: sources untouched" test "$(cat "$repo/Sources/A.swift" "$repo/Sources/B.swift")" = $'a\nb'

# ---- Skip, failure and missing tool -----------------------------------------------------------

before="$(snapshot)"
runs_before="$(runs)"
export ANGLESITE_XCODEPROJ_CURRENT=1
check "skip: succeeds" refresh
unset ANGLESITE_XCODEPROJ_CURRENT
check "skip: xcodegen not run" test "$(runs)" = "$runs_before"

for mode in fail elsewhere; do
  echo "$mode" > "$tmp/mode"
  if refresh; then fail "xcodegen $mode: script fails"; else pass "xcodegen $mode: script fails"; fi
  rm "$tmp/mode"
  check "xcodegen $mode: project untouched" test "$(snapshot)" = "$before"
  check "xcodegen $mode: scratch directory removed" no_scratch_left
done

mv "$stubs/xcodegen" "$tmp/xcodegen.off"
if command -v xcodegen >/dev/null 2>&1; then
  echo "skip missing xcodegen: a real one is installed on this machine"
else
  check "missing xcodegen: succeeds" refresh
  check "missing xcodegen: warns" grep -q "^warning: xcodegen not found" "$tmp/out"
fi
mv "$tmp/xcodegen.off" "$stubs/xcodegen"

# ---- Callers ----------------------------------------------------------------------------------

before="$(snapshot)"
runs_before="$(runs)"
check "build-app.sh: succeeds" bash -c 'cd "$1" && scripts/build-app.sh -scheme Anglesite build' _ "$repo"
check "build-app.sh: regenerates once" test "$(runs)" = "$((runs_before + 1))"
check "build-app.sh: current project untouched" test "$(snapshot)" = "$before"
check "build-app.sh: tells the build phases to skip" \
  grep -qx "current=1 args=-scheme Anglesite build" "$tmp/xcodebuild.log"

git -C "$repo" add -A
git -C "$repo" commit -qm one
git -C "$repo" config core.hooksPath scripts/git-hooks
echo c > "$repo/Sources/C.swift"
git -C "$repo" add -A
dir_before="$(ls -di "$project")"
check "git amend: succeeds" git -C "$repo" commit -q --amend -m two
check "git amend: project updated by the hook" grep -qx C.swift "$project/project.pbxproj"
check "git amend: directory not replaced" test "$(ls -di "$project")" = "$dir_before"

spec="$SCRIPT_DIR/../project.yml"
phases="$(grep -c 'name: Regenerate Xcode project' "$spec")"
check "project.yml: every regenerate phase uses the script" \
  test "$(grep -c 'script: .*scripts/refresh-xcodeproj.sh' "$spec")" = "$phases"
if grep -v '^ *#' "$spec" | grep 'xcodegen generate' >/dev/null; then
  fail "project.yml: no build phase runs xcodegen generate"
else
  pass "project.yml: no build phase runs xcodegen generate"
fi

exit "$overall_status"
