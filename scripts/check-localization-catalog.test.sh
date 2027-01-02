#!/usr/bin/env bash
#
# Self-contained tests for scripts/check-localization-catalog.sh — in particular its
# owner-vocabulary lint (#1963, decision D1): a text that uses git/npm/wrangler/MCP/
# file-layout vocabulary fails the check unless it is allowlisted in
# scripts/lib/owner-vocabulary-allowlist.txt or it is in the Debug pane. Also tests
# scripts/check-catalog-edits.py, which the script runs, in "the catalogs change" below.
#
# Every case runs the real script against a throwaway git repo built from fixtures (a tiny
# Localizable.xcstrings, a view file, an optional DebugPaneView.swift, an optional allowlist),
# so nothing here touches the repo's own catalog. Needs only bash, git, and python3 — the same
# dependencies as the script under test — and runs in CI's `localization-catalog` lane right
# after the script itself (that lane is where python3 is guaranteed; the swift:6.3.3-noble
# image behind linux-build-test doesn't ship it).

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script_under_test="$script_dir/check-localization-catalog.sh"

overall_status=0
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/check-localization-catalog-test.XXXXXX")"
trap 'rm -rf "$tmp_root"' EXIT

# make_repo <name> — creates $tmp_root/<name> as a git repo with the expected layout and
# echoes its path. Callers then write fixtures into it.
make_repo() {
  local repo="$tmp_root/$1"
  mkdir -p "$repo/Sources/AnglesiteApp" "$repo/scripts/lib"
  git -C "$repo" init -q
  echo "$repo"
}

# run_check <repo> [VAR=value…] — runs the script from inside <repo>, capturing combined output and
# status. Without GITHUB_EVENT_NAME, so that a CI run of these tests doesn't compare catalogs.
run_check() {
  local repo="$1"; shift
  set +e
  output="$(cd "$repo" && env -u GITHUB_EVENT_NAME -u GITHUB_ACTIONS "$@" bash "$script_under_test" 2>&1)"
  status=$?
  set -e
}

pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; echo "$output" | sed 's/^/     | /'; overall_status=1; }

# A catalog from a list of keys (each key's entry is `{}` — the shape Xcode writes for a plain
# source-language string).
write_catalog() {
  local repo="$1"; shift
  python3 - "$repo/Sources/AnglesiteApp/Localizable.xcstrings" "$@" <<'PY'
import json, sys
path, keys = sys.argv[1], sys.argv[2:]
with open(path, "w", encoding="utf-8") as f:
    json.dump({"sourceLanguage": "en", "strings": {k: {} for k in keys}, "version": "1.0"}, f, indent=2)
    f.write("\n")
PY
}

echo "-- clean catalog passes --"
repo="$(make_repo clean)"
write_catalog "$repo" "Hello" "Publish a JSON feed from your source code"
cat > "$repo/Sources/AnglesiteApp/HomeView.swift" <<'EOF'
import SwiftUI
struct HomeView: View {
    var body: some View {
        Text("Hello")
        Text("Publish a JSON feed from your source code")
    }
}
EOF
run_check "$repo"
if [[ $status -eq 0 ]] && grep -q "no text in Sources/AnglesiteApp uses owner-surface vocabulary" <<<"$output"; then
  pass "clean catalog (and 'JSON feed' / 'source code' aren't false positives)"
else
  fail "clean catalog should pass (status=$status)"
fi

echo "-- a text that is not in the catalog passes --"
repo="$(make_repo missing)"
write_catalog "$repo" "Hello"
cat > "$repo/Sources/AnglesiteApp/HomeView.swift" <<'EOF'
import SwiftUI
struct HomeView: View { var body: some View { Text("Goodbye") } }
EOF
run_check "$repo"
if [[ $status -eq 0 ]] && ! grep -q 'Goodbye' <<<"$output"; then
  pass "a new text needs no catalog key"
else
  fail "a text that is not in the catalog should pass (status=$status)"
fi

echo "-- a key that is two times in one object of a catalog fails --"
repo="$(make_repo repeated)"
# As a merge of two changes that add the same key leaves it. Valid JSON, but only the last one counts.
cat > "$repo/Sources/AnglesiteApp/Localizable.xcstrings" <<'EOF'
{
  "sourceLanguage" : "en",
  "strings" : {
    "Hello" : {
      "comment" : "A greeting."
    },
    "Name" : {
      "comment" : "A person.",
      "localizations" : {
        "de" : {

        },
        "de" : {

        }
      }
    },
    "Hello" : {

    }
  },
  "version" : "1.0"
}
EOF
mkdir -p "$repo/Sources/Other"
echo '{"strings": {"Bye": {}, "Bye": {}}}' > "$repo/Sources/Other/InfoPlist.xcstrings"
git -C "$repo" add Sources/Other
cat > "$repo/Sources/AnglesiteApp/HomeView.swift" <<'EOF'
import SwiftUI
struct HomeView: View { var body: some View { Text("Hello"); Text("Name") } }
EOF
run_check "$repo"
if [[ $status -ne 0 ]] && grep -q '3 key(s) are two or more times' <<<"$output" \
   && grep -q 'AnglesiteApp/Localizable.xcstrings: "strings" > "Hello"$' <<<"$output" \
   && grep -q 'AnglesiteApp/Localizable.xcstrings: "strings" > "Name" > "localizations" > "de"$' <<<"$output" \
   && grep -q 'Other/InfoPlist.xcstrings: "strings" > "Bye"$' <<<"$output"; then
  pass "a repeated key fails in each catalog, and the message says where it is"
else
  fail "a repeated key should fail (status=$status)"
fi

echo "-- a bare error-property assignment still fails (regression) --"
repo="$(make_repo bare)"
write_catalog "$repo"
cat > "$repo/Sources/AnglesiteApp/Model.swift" <<'EOF'
final class Model { var errorMessage: String?; func load() { errorMessage = "Boom" } }
EOF
run_check "$repo"
if [[ $status -ne 0 ]] && grep -q 'bare string literal' <<<"$output"; then
  pass "bare errorMessage assignment fails"
else
  fail "bare errorMessage assignment should fail (status=$status)"
fi

echo "-- owner-surface vocabulary in a text fails, in the catalog or not --"
repo="$(make_repo vocab)"
write_catalog "$repo" "Commit and push working-tree changes to your current branch" "Copy SHA"
cat > "$repo/Sources/AnglesiteApp/HomeView.swift" <<'EOF'
import SwiftUI
struct HomeView: View {
    var body: some View {
        Text("Commit and push working-tree changes to your current branch")
        Text("Couldn't find this site's wrangler.toml")
        Text("Dev server stopped")
        Button("Copy SHA") {}
        Text("Check git status in this site's Source folder")
        Text("Undo unavailable: MCP not running.")
        Text("npm run build failed (exit 1)")
        Text("Restricted content in Config/")
        Button("Astro Website…") {}
        Image(systemName: "bolt").accessibilityLabel("Merged \(count) commits").help(
            "Opens the branch")
        Text(String(
            localized: "Edit package.json", comment: "A button."))
    }
    static let title: LocalizedStringResource = "Run npm"
}
EOF
run_check "$repo"
if [[ $status -ne 0 ]] && grep -q "13 text(s) in Sources/AnglesiteApp use git/npm/wrangler/MCP/file-layout" <<<"$output" \
   && grep -q "'Commit' in" <<<"$output" && grep -q "'wrangler' in" <<<"$output" \
   && grep -q "'Dev server' in" <<<"$output" && grep -q "'SHA' in" <<<"$output" \
   && grep -q "'git' in" <<<"$output" && grep -q "'MCP' in" <<<"$output" \
   && grep -q "'npm' in" <<<"$output" && grep -q "'Config/' in" <<<"$output" \
   && grep -q "'Astro' in" <<<"$output" \
   && grep -qF "HomeView.swift:13: 'commits' in \"Merged \(count) commits\"" <<<"$output" \
   && grep -q "'branch' in \"Opens the branch\"" <<<"$output" \
   && grep -q "'package.json' in \"Edit package.json\"" <<<"$output" \
   && grep -q "'npm' in \"Run npm\"" <<<"$output" \
   && ! grep -q "warning:" <<<"$output" \
   && grep -q "owner-vocabulary-allowlist.txt" <<<"$output"; then
  pass "all thirteen vocabulary hits are reported with the matched word"
else
  fail "vocabulary hits should fail and name each word (status=$status)"
fi

echo "-- the other shapes of a text: ternaries, and the app's own helpers and properties --"
repo="$(make_repo shapes)"
write_catalog "$repo"
cat > "$repo/Sources/AnglesiteApp/HomeView.swift" <<'EOF'
import SwiftUI
struct HomeView: View {
    var body: some View {
        Button(isNew ? "Commit changes" : "Save") {}
        Text(
            state == "git" // not "git" to the owner
                ? "Saved"
                : count > 1 ? "Pushed (\(names.joined(separator: ", ")))" : "Pulled")
        Text(AttributedString(localized: "Push ^[\(n) file](inflect: true)"))
        note("Check your git branch")
        OwnBox(title: "Bundle", detail: "git")
    }
    private func note(_ text: LocalizedStringKey) -> some View { Text(text) }
    private var hint: LocalizedStringKey? {
        switch kind {
        case "npm": return "Reads package.json"
        case "git": nil
        default: isNew ? "New branch" : nil
        }
    }
    func run() { let help: LocalizedStringKey = isNew
        ? "Exit code"
        : "Done"
        log("git pull")
        send(command: isNew ? "git push" : "git fetch", count ?? "git")
    }
}
struct OwnBox: View {
    init(title: LocalizedStringKey, detail: String) {}
    var body: some View { Text(verbatim: "git") }
}
struct OwnRow: View {
    init(_ title: LocalizedStringKey) {}
    var body: some View { OwnRow("Merge commits") }
}
EOF
run_check "$repo"
want=("Commit changes" 'Pushed (\(names.joined(separator: ", ")))' "Pulled" 'Push ^[\(n) file](inflect: true)' \
  "Check your git branch" "Bundle" "Reads package.json" "New branch" "Exit code" "Merge commits")
missed=()
for text in "${want[@]}"; do grep -qF " in \"$text\"" <<<"$output" || missed+=("$text"); done
if [[ $status -ne 0 && ${#missed[@]} -eq 0 ]] && grep -q "${#want[@]} text(s) in" <<<"$output"; then
  pass "each of them is read, and comparisons, comments, logs and verbatim texts are not"
else
  fail "exactly these should be reported (status=$status), missed: ${missed[*]:-none}"
fi

echo "-- an allowlisted key passes --"
repo="$(make_repo allowlisted)"
cat > "$repo/Sources/AnglesiteApp/SettingsView.swift" <<'EOF'
import SwiftUI
struct SettingsView: View {
    var body: some View { Section("Safari MCP Bridge") { Text("MCP port of \(name)") } }
}
EOF
write_catalog "$repo" "Safari MCP Bridge"
cat > "$repo/scripts/lib/owner-vocabulary-allowlist.txt" <<'EOF'
# Advanced developer section, gated by #1964.

Safari MCP Bridge
MCP port of %@
EOF
run_check "$repo"
if [[ $status -eq 0 ]] && ! grep -q "warning:" <<<"$output"; then
  pass "allowlisted texts pass without a stale-entry warning, also one that is not in the catalog"
else
  fail "allowlisted key should pass cleanly (status=$status)"
fi

echo "-- a key used only by the Debug pane is exempt --"
repo="$(make_repo debugpane)"
write_catalog "$repo" "git status" "%@ exited with exit code %lld" "Hello"
cat > "$repo/Sources/AnglesiteApp/DebugPaneView.swift" <<'EOF'
import SwiftUI
struct DebugPaneView: View {
    let name = "x"; let code = 1
    var body: some View {
        Text("git status")
        Text("\(name) exited with exit code \(code)")
    }
}
EOF
cat > "$repo/Sources/AnglesiteApp/HomeView.swift" <<'EOF'
import SwiftUI
struct HomeView: View { var body: some View { Text("Hello") } }
EOF
run_check "$repo"
if [[ $status -eq 0 ]]; then
  pass "Debug-pane-only keys (plain and interpolated) are exempt"
else
  fail "Debug-pane-only keys should be exempt (status=$status)"
fi

echo "-- a key the Debug pane shares with a primary surface still fails --"
repo="$(make_repo debugpane-shared)"
write_catalog "$repo" "git status"
cat > "$repo/Sources/AnglesiteApp/DebugPaneView.swift" <<'EOF'
import SwiftUI
struct DebugPaneView: View { var body: some View { Text("git status") } }
EOF
cat > "$repo/Sources/AnglesiteApp/HomeView.swift" <<'EOF'
import SwiftUI
struct HomeView: View { var body: some View { Text("git status") } }
EOF
run_check "$repo"
# The exemption is keyed on call sites, not just catalog-key membership: HomeView (a primary
# surface) is also a call site for "git status", so the Debug pane isn't its *only* call site
# and the vocabulary lint must still catch it (#1963 review — this used to silently pass).
if [[ $status -ne 0 ]] && grep -q "'git' in" <<<"$output"; then
  pass "a key the Debug pane shares with a primary surface is still linted on that surface"
else
  fail "shared Debug-pane key should still fail on its primary-surface call site (status=$status)"
fi

echo "-- a stale allowlist entry warns but doesn't fail --"
repo="$(make_repo stale)"
write_catalog "$repo" "Hello"
cat > "$repo/Sources/AnglesiteApp/HomeView.swift" <<'EOF'
import SwiftUI
struct HomeView: View { var body: some View { Text("Hello") } }
EOF
cat > "$repo/scripts/lib/owner-vocabulary-allowlist.txt" <<'EOF'
This key was rewritten and no longer exists
EOF
run_check "$repo"
if [[ $status -eq 0 ]] && grep -q "warning: 1 scripts/lib/owner-vocabulary-allowlist.txt entry no longer match any text" <<<"$output" \
   && grep -q '"This key was rewritten and no longer exists"' <<<"$output"; then
  pass "stale allowlist entry is reported as a warning"
else
  fail "stale allowlist entry should warn without failing (status=$status)"
fi

echo "-- word boundaries: 'pushover', 'branching out', 'gitignore' aren't hits; 'pushed' is --"
repo="$(make_repo boundaries)"
write_catalog "$repo" "Pushover notifications" "Branching out to new readers" "A .gitignore-style list" "Changes were pushed"
cat > "$repo/Sources/AnglesiteApp/HomeView.swift" <<'EOF'
import SwiftUI
struct HomeView: View {
    var body: some View {
        Text("Pushover notifications")
        Text("Branching out to new readers")
        Text("A .gitignore-style list")
        Text("Changes were pushed")
    }
}
EOF
run_check "$repo"
if [[ $status -ne 0 ]] && grep -q "1 text(s) in Sources/AnglesiteApp use" <<<"$output" \
   && grep -q "'pushed' in \"Changes were pushed\"" <<<"$output"; then
  pass "only the whole-word hit is reported"
else
  fail "expected exactly one whole-word hit (status=$status)"
fi

echo "-- a catalog key that the scan can't find in the code warns but doesn't fail --"
repo="$(make_repo unseen)"
write_catalog "$repo" "Push now"
cat > "$repo/Sources/AnglesiteApp/HomeView.swift" <<'EOF'
import SwiftUI
struct HomeView: View { var body: some View { Text(verbatim: names["Push now"]) } }
EOF
run_check "$repo"
if [[ $status -eq 0 ]] && grep -q "warning: 1 Sources/AnglesiteApp/Localizable.xcstrings key(s) use" <<<"$output" \
   && grep -q "'Push' in \"Push now\"" <<<"$output"; then
  pass "a key that only the catalog shows is a warning"
else
  fail "a key that only the catalog shows should warn without failing (status=$status)"
fi
run_check "$repo" GITHUB_ACTIONS=true
if [[ $status -eq 0 ]] && grep -q "^::warning title=Owner vocabulary::1 .*%0A  'Push' in \"Push now\"$" <<<"$output"; then
  pass "in GitHub Actions it is an annotation"
else
  fail "in GitHub Actions the warning should be an annotation (status=$status)"
fi

echo "-- the catalogs change in a pull request --"
# As in CI: `origin` has the merge commit that GitHub makes of the base and the pull request, and the
# checkout has that commit alone. Its first parent is the base.
git_quiet() { git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c init.defaultBranch=main "$@"; }
origin="$tmp_root/origin"
catalog=Sources/AnglesiteApp/Localizable.xcstrings
git_quiet init -q "$origin"
mkdir -p "$origin/Sources/AnglesiteApp"
cat > "$origin/$catalog" <<'EOF'
{
  "sourceLanguage" : "en",
  "strings" : {
    "Hello" : {
      "comment" : "A greeting."
    },
    "Name" : {

    }
  },
  "version" : "1.0"
}
EOF
git_quiet -C "$origin" add . && git_quiet -C "$origin" commit -qm base
git -C "$origin" config uploadpack.allowAnySHA1InWant true

# pull_request_run <name> <branch> <head repo id> <python that changes `strings`> — sets output, status.
pull_request_run() {
  local name="$1" branch="$2" repo_id="$3" change="$4" checkout="$tmp_root/checkout-$1"
  git_quiet -C "$origin" checkout -q -B "$name" main
  CHANGE="$change" python3 - "$origin/$catalog" <<'PY'
import json, os, sys
catalog = json.load(open(sys.argv[1], encoding="utf-8"))
strings = catalog["strings"]
exec(os.environ["CHANGE"])
catalog["strings"] = strings
json.dump(catalog, open(sys.argv[1], "w", encoding="utf-8"), ensure_ascii=False, indent=2)
PY
  git_quiet -C "$origin" commit -qam "$name"
  git_quiet -C "$origin" checkout -q -B "$name-merge" main
  git_quiet -C "$origin" merge -q --no-ff -m merge "$name"
  git clone -q --depth 1 --branch "$name-merge" "file://$origin" "$checkout"
  git -C "$origin" checkout -q main
  printf '{"pull_request": {"head": {"ref": "%s", "repo": {"id": %s}}, "base": {"repo": {"id": 1}}}}' \
    "$branch" "$repo_id" > "$tmp_root/$name.json"
  run_check "$checkout" GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$tmp_root/$name.json"
}

pull_request_run added claude/feature 1 'strings = {"Goodbye": {}, **strings}'
if [[ $status -ne 0 ]] && grep -q '1 text(s) added: "Goodbye"' <<<"$output" \
   && grep -q "git checkout origin/main -- " <<<"$output"; then
  pass "a text that a pull request adds fails, and the message says how to undo it"
else
  fail "an added text should fail (status=$status)"
fi

pull_request_run removed claude/feature 1 'del strings["Name"]; strings["Hello"]["comment"] = "Hi."'
if [[ $status -ne 0 ]] && grep -q '1 text(s) removed: "Name"' <<<"$output" \
   && grep -q '1 comment(s) or state(s) changed.*"Hello"' <<<"$output"; then
  pass "a removed text and a changed comment fail"
else
  fail "a removed text and a changed comment should fail (status=$status)"
fi

pull_request_run moved claude/feature 1 'strings = dict(reversed(strings.items()))'
if [[ $status -ne 0 ]] && grep -q 'the order of the texts changed' <<<"$output"; then
  pass "a new order of the texts fails"
else
  fail "a new order should fail (status=$status)"
fi

pull_request_run translated claude/german 1 \
  'strings["Name"]["localizations"] = {"de": {"stringUnit": {"state": "translated", "value": "Name"}}}'
if [[ $status -eq 0 ]] && grep -q 'no texts were added, removed or moved by hand' <<<"$output"; then
  pass "a translation passes"
else
  fail "a translation should pass (status=$status)"
fi

pull_request_run collected automation/string-catalogs 1 'strings = {"Goodbye": {}, **strings}'
if [[ $status -eq 0 ]] && grep -q 'is the one that collects the texts' <<<"$output"; then
  pass "the pull request that collects the texts may add them"
else
  fail "the pull request that collects the texts should pass (status=$status)"
fi

pull_request_run fork automation/string-catalogs 2 'strings = {"Goodbye": {}, **strings}'
if [[ $status -ne 0 ]] && grep -q '1 text(s) added: "Goodbye"' <<<"$output"; then
  pass "a branch of a fork with the same name may not"
else
  fail "a fork's branch with that name should fail (status=$status)"
fi

# The nightly job that collects the texts. Here, because this lane runs for each change in scripts/.
echo "-- scripts/sync-string-catalogs.sh and scripts/open-string-catalog-pr.py --"
python3 "$script_dir/test-string-catalog-job.py" || overall_status=1

if [[ $overall_status -eq 0 ]]; then
  echo "all check-localization-catalog.sh tests passed"
else
  echo "some check-localization-catalog.sh tests FAILED"
fi
exit $overall_status
