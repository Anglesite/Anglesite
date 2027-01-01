#!/usr/bin/env bash
#
# Exercises scripts/generate-swift-attributions.sh's nested-component path (NESTED_COMPONENTS,
# e.g. the libgit2 submodule SwiftGit2 compiles from source) against a throwaway repo root with a
# one-pin Package.resolved and a fake .build/checkouts tree:
#
#   * nested checkout present        -> a libgit2 entry with the version.h version, the COPYING
#                                       text and the table's SPDX id; a LibXDiff entry assembled
#                                       from its licenseParts (header notices + LGPL file); a
#                                       reftable entry with its own LICENSE; all three sorted
#                                       ahead of SwiftGit2's entry
#   * a licenseParts file missing    -> exits 1, "license part not found (header xhistogram.c)"
#   * nested checkout empty          -> exits 1, "checkout missing or empty"
#   * nested license file missing    -> exits 1, "no license file found"
#   * version.h format changed       -> exits 1, "version not found in include/git2/version.h"
#   * vendored font present          -> an entry with its license file's text (VENDORED_FILES)
#   * vendored font, license missing -> exits 1, "license file … not found"
#   * vendored script                -> its version comes from its own first lines
#   * … without a version            -> exits 1, "version not found"
#   * every failure skips the        -> none of them prints the pin loop's "Add an entry to
#     overrides advice                  …overrides…" advice, which can't fix a nested component
#
# Runs in CI's build-test lane (ci.yml), next to the app-binary attributions check; the script
# under test needs python3, which the swift:6.3.3-noble image lacks.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="$SCRIPT_DIR/generate-swift-attributions.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

overall_status=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; overall_status=1; }

# Builds a repo root with one SwiftGit2 pin and a populated nested libgit2 checkout.
make_root() {
    local root="$1"
    local libgit2="$root/.build/checkouts/SwiftGit2/libgit2"
    mkdir -p "$libgit2/include/git2"
    cat > "$root/Package.resolved" <<'JSON'
{
  "pins" : [
    {
      "identity" : "swiftgit2",
      "kind" : "remoteSourceControl",
      "location" : "https://github.com/Anglesite/SwiftGit2.git",
      "state" : { "revision" : "cabf713c7db9b6c82d36ad45ff14b22f4d915be2" }
    }
  ],
  "version" : 3
}
JSON
    printf 'MIT License\n\nPermission is hereby granted, free of charge, to any person\n' \
        > "$root/.build/checkouts/SwiftGit2/LICENSE.md"
    printf 'fixture libgit2 COPYING text\n' > "$libgit2/COPYING"
    printf '#define LIBGIT2_VERSION           "9.8.7"\n' > "$libgit2/include/git2/version.h"
    mkdir -p "$libgit2/deps/xdiff" "$libgit2/deps/winhttp" "$libgit2/deps/reftable"
    printf 'fixture reftable LICENSE text\n' > "$libgit2/deps/reftable/LICENSE"
    printf '/*\n *  LibXDiff fixture notice\n *\n *  LGPL line\n */\n\n#define XDIFF_H\n' \
        > "$libgit2/deps/xdiff/xdiff.h"
    printf '/*\n * Histogram fixture notice\n */\n#include "xinclude.h"\n' \
        > "$libgit2/deps/xdiff/xhistogram.c"
    printf 'fixture LGPL text\n' > "$libgit2/deps/winhttp/COPYING.LGPL"
    echo '{}' > "$root/overrides.json"
}

run() {
    local root="$1"
    bash "$TARGET" "$root" "$root/out.json" "$root/overrides.json" > "$root/stdout" 2> "$root/stderr"
}

# --- nested checkout present: the entry is emitted -------------------------------------------
root="$tmp/ok"; make_root "$root"
if run "$root" && python3 - "$root/out.json" <<'PY'
import json, sys
entries = json.load(open(sys.argv[1]))
names = [e["name"] for e in entries]
assert names == ["libgit2", "LibXDiff (bundled in libgit2)", "reftable (bundled in libgit2)", "SwiftGit2"], names
libgit2 = entries[0]
assert libgit2["version"] == "9.8.7", libgit2["version"]
assert libgit2["licenseText"] == "fixture libgit2 COPYING text\n", libgit2["licenseText"]
assert libgit2["licenseSPDXId"] == "GPL-2.0-only WITH GCC-exception-2.0", libgit2["licenseSPDXId"]
assert libgit2["homepage"] == "https://github.com/libgit2/libgit2", libgit2["homepage"]
xdiff = entries[1]
assert xdiff["version"] == "9.8.7", xdiff["version"]
assert xdiff["licenseSPDXId"] == "LGPL-2.1-or-later AND BSD-3-Clause", xdiff["licenseSPDXId"]
separator = "\n" + "-" * 70 + "\n\n"
expected = separator.join([
    "LibXDiff fixture notice\n\nLGPL line\n",
    "Histogram fixture notice\n",
    "fixture LGPL text\n",
])
assert xdiff["licenseText"] == expected, repr(xdiff["licenseText"])
reftable = entries[2]
assert reftable["version"] == "9.8.7", reftable["version"]
assert reftable["licenseSPDXId"] == "BSD-3-Clause", reftable["licenseSPDXId"]
assert reftable["licenseText"] == "fixture reftable LICENSE text\n", reftable["licenseText"]
assert entries[3]["version"] == "cabf713c7db9", entries[3]["version"]
PY
then pass "nested checkout present -> libgit2, LibXDiff and reftable entries emitted"
else fail "nested checkout present -> libgit2, LibXDiff and reftable entries emitted"; cat "$root/stderr"
fi

# Asserts a failing run: exit 1, the expected message, and no overrides advice.
expect_failure() {
    local label="$1" root="$2" message="$3"
    if run "$root"; then
        fail "$label -> exits 1 (it succeeded)"
        return
    fi
    if ! grep -qF "$message" "$root/stderr"; then
        fail "$label -> message '$message'"; cat "$root/stderr"
    elif grep -qF "Add an entry to" "$root/stderr"; then
        fail "$label -> no overrides advice"; cat "$root/stderr"
    else
        pass "$label -> exits 1 with '$message'"
    fi
}

root="$tmp/empty"; make_root "$root"
rm -rf "$root/.build/checkouts/SwiftGit2/libgit2"; mkdir "$root/.build/checkouts/SwiftGit2/libgit2"
expect_failure "nested checkout empty" "$root" "SwiftGit2/libgit2: checkout missing or empty"

root="$tmp/nolicense"; make_root "$root"
rm "$root/.build/checkouts/SwiftGit2/libgit2/COPYING"
expect_failure "nested license missing" "$root" "SwiftGit2/libgit2: no license file found"

root="$tmp/noversion"; make_root "$root"
printf '#define LIBGIT2_VER_MAJOR 9\n' > "$root/.build/checkouts/SwiftGit2/libgit2/include/git2/version.h"
expect_failure "version.h format changed" "$root" \
    "SwiftGit2/libgit2: version not found in include/git2/version.h"

root="$tmp/nopart"; make_root "$root"
rm "$root/.build/checkouts/SwiftGit2/libgit2/deps/xdiff/xhistogram.c"
expect_failure "a licenseParts file missing" "$root" \
    "SwiftGit2/libgit2/deps/xdiff: license part not found (header xhistogram.c)"

# --- files committed to the repo (VENDORED_FILES) ----------------------------------------------
root="$tmp/font"; make_root "$root"
mkdir -p "$root/Resources/Fonts"
printf 'fixture font' > "$root/Resources/Fonts/SyneMono-Regular.ttf"
printf 'fixture OFL text\n' > "$root/Resources/Fonts/SyneMono-OFL.txt"
if run "$root" && python3 - "$root/out.json" <<'PY'
import json, sys
fonts = [e for e in json.load(open(sys.argv[1])) if e["name"] == "Syne Mono (font)"]
assert len(fonts) == 1, fonts
assert fonts[0]["licenseSPDXId"] == "OFL-1.1", fonts[0]["licenseSPDXId"]
assert fonts[0]["licenseText"] == "fixture OFL text\n", fonts[0]["licenseText"]
PY
then pass "vendored font present -> its entry emitted"
else fail "vendored font present -> its entry emitted"; cat "$root/stderr"
fi

rm "$root/Resources/Fonts/SyneMono-OFL.txt"
expect_failure "vendored font without its license" "$root" \
    "vendored file Resources/Fonts/SyneMono-Regular.ttf: license file Resources/Fonts/SyneMono-OFL.txt not found"

root="$tmp/script"; make_root "$root"
mkdir -p "$root/Resources/PageCheck"
printf '/*! axe v9.8.7\n * notice\n */\ncode' > "$root/Resources/PageCheck/axe.min.js"
printf 'fixture MPL text\n' > "$root/Resources/PageCheck/axe-LICENSE.txt"
if run "$root" && python3 - "$root/out.json" <<'PY'
import json, sys
assert [e["version"] for e in json.load(open(sys.argv[1])) if e["name"] == "axe-core"] == ["9.8.7"]
PY
then pass "vendored script -> the version that it says"
else fail "vendored script -> the version that it says"; cat "$root/stderr"
fi

printf 'code' > "$root/Resources/PageCheck/axe.min.js"
expect_failure "vendored script without a version" "$root" \
    "vendored file Resources/PageCheck/axe.min.js: version not found"

exit "$overall_status"
