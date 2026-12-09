#!/usr/bin/env bash
#
# Self-contained tests for scripts/check-owner-error-text.sh (#2292), the ban that keeps
# `localizedDescription` out of owner-facing app code. Every case runs the real script in a
# throwaway git repo, so nothing here touches the repo itself. Needs only bash, git, and
# coreutils.

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script_under_test="$script_dir/check-owner-error-text.sh"

overall_status=0
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/check-owner-error-text-test.XXXXXX")"
trap 'rm -rf "$tmp_root"' EXIT

make_repo() {
  local repo="$tmp_root/$1"
  mkdir -p "$repo/Sources/AnglesiteApp"
  git -C "$repo" init -q
  echo "$repo"
}

# write <repo> <relative path> <content> — writes a file and stages it (the script uses git grep).
write() {
  printf '%s\n' "$3" > "$1/$2"
  git -C "$1" add "$2"
}

run_check() {
  set +e
  output="$(cd "$1" && bash "$script_under_test" "${@:2}" 2>&1)"
  status=$?
  set -e
}

expect() {
  local name="$1" want_status="$2" want_text="$3"
  if [[ "$status" -ne "$want_status" ]] || [[ "$output" != *"$want_text"* ]]; then
    echo "FAIL: $name (status $status, wanted $want_status; output must contain \"$want_text\")"
    echo "$output" | sed 's/^/    /'
    overall_status=1
  else
    echo "ok: $name"
  fi
}

raw='errorText = "Save failed: \(error.localizedDescription)"'

repo="$(make_repo clean)"
write "$repo" Sources/AnglesiteApp/A.swift 'errorText = "Anglesite couldn'"'"'t save."'
run_check "$repo"
expect "app code without it passes" 0 "ok:"

repo="$(make_repo use)"
write "$repo" Sources/AnglesiteApp/A.swift "let ok = true
$raw"
run_check "$repo"
expect "a use fails and names the line" 1 "A.swift:2:"

repo="$(make_repo untracked)"
printf '%s\n' "$raw" > "$repo/Sources/AnglesiteApp/New.swift"
run_check "$repo"
expect "an untracked new file is checked too" 1 "New.swift:1:"

repo="$(make_repo subfolder)"
mkdir -p "$repo/Sources/AnglesiteApp/Views"
write "$repo" Sources/AnglesiteApp/Views/B.swift "$raw"
run_check "$repo"
expect "a use in a subfolder fails too" 1 "Views/B.swift:1:"

repo="$(make_repo grep-error)"
write "$repo" Sources/AnglesiteApp/A.swift 'let ok = true'
# A `git` shim ahead of the real one: `git grep` fails with 128 (as on a real error); every
# other subcommand runs the real git.
shim="$tmp_root/shim-bin"
mkdir -p "$shim"
real_git="$(command -v git)"
printf '#!/usr/bin/env bash\nif [[ "$1" == grep ]]; then echo "fatal: simulated" >&2; exit 128; fi\nexec "%s" "$@"\n' "$real_git" > "$shim/git"
chmod +x "$shim/git"
PATH="$shim:$PATH" run_check "$repo"
expect "a git grep error fails closed" 1 "git grep failed (exit 128)"

repo="$(make_repo marker)"
write "$repo" Sources/AnglesiteApp/A.swift "log(\"\\(error.localizedDescription)\") // owner-error-text: not shown (Debug pane)"
run_check "$repo"
expect "a marked log line is not counted" 0 "ok:"

repo="$(make_repo outside-app)"
mkdir -p "$repo/Sources/AnglesiteCore"
write "$repo" Sources/AnglesiteCore/C.swift "$raw"
run_check "$repo"
expect "code outside Sources/AnglesiteApp is not checked" 0 "ok:"

exit "$overall_status"
