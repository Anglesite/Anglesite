#!/usr/bin/env bash
#
# Self-contained tests for scripts/check-owner-error-text.sh (#2292), the ratchet that keeps
# `localizedDescription` out of new owner-facing app code. Every case runs the real script in a
# throwaway git repo, so nothing here touches the repo's own baseline. Needs only bash, git, awk,
# and coreutils.

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script_under_test="$script_dir/check-owner-error-text.sh"

overall_status=0
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/check-owner-error-text-test.XXXXXX")"
trap 'rm -rf "$tmp_root"' EXIT

make_repo() {
  local repo="$tmp_root/$1"
  mkdir -p "$repo/Sources/AnglesiteApp" "$repo/scripts/lib"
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

repo="$(make_repo at-limit)"
write "$repo" Sources/AnglesiteApp/A.swift "$raw"
write "$repo" scripts/lib/owner-error-text-baseline.txt "1 Sources/AnglesiteApp/A.swift"
run_check "$repo"
expect "a file at its limit passes" 0 "ok:"

repo="$(make_repo over-limit)"
write "$repo" Sources/AnglesiteApp/A.swift "$raw
$raw"
write "$repo" scripts/lib/owner-error-text-baseline.txt "1 Sources/AnglesiteApp/A.swift"
run_check "$repo"
expect "a file over its limit fails and names the lines" 1 "A.swift:2:"

repo="$(make_repo new-file)"
write "$repo" Sources/AnglesiteApp/B.swift "$raw"
write "$repo" scripts/lib/owner-error-text-baseline.txt "# nothing yet"
run_check "$repo"
expect "a new file with a use fails" 1 "the limit is 0"

repo="$(make_repo under-limit)"
write "$repo" Sources/AnglesiteApp/A.swift "$raw"
write "$repo" scripts/lib/owner-error-text-baseline.txt "2 Sources/AnglesiteApp/A.swift"
run_check "$repo"
expect "a file under its limit asks for the baseline to go down" 1 "lower its line"

repo="$(make_repo cleared)"
write "$repo" Sources/AnglesiteApp/A.swift 'errorText = "Anglesite couldn'"'"'t save."'
write "$repo" scripts/lib/owner-error-text-baseline.txt "1 Sources/AnglesiteApp/A.swift"
run_check "$repo"
expect "a file that no longer uses it asks for its line to go" 1 "remove its line"

repo="$(make_repo marker)"
write "$repo" Sources/AnglesiteApp/A.swift "log(\"\\(error.localizedDescription)\") // owner-error-text: not shown (Debug pane)"
write "$repo" scripts/lib/owner-error-text-baseline.txt "# nothing"
run_check "$repo"
expect "a marked Debug-pane line is not counted" 0 "ok:"

repo="$(make_repo outside-app)"
mkdir -p "$repo/Sources/AnglesiteCore"
write "$repo" Sources/AnglesiteCore/C.swift "$raw"
write "$repo" scripts/lib/owner-error-text-baseline.txt "# nothing"
run_check "$repo"
expect "code outside Sources/AnglesiteApp is not checked" 0 "ok:"

repo="$(make_repo update)"
write "$repo" Sources/AnglesiteApp/A.swift "$raw"
write "$repo" scripts/lib/owner-error-text-baseline.txt "5 Sources/AnglesiteApp/A.swift"
run_check "$repo" --update
run_check "$repo"
expect "--update writes a baseline the check accepts" 0 "ok:"

exit "$overall_status"
