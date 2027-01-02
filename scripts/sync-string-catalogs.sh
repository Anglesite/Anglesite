#!/usr/bin/env bash
# Updates copies of the String Catalogs with the texts of a full build of both apps.
#
# Usage: sync-string-catalogs.sh <derived-data> <out>
#
# <derived-data>: the -derivedDataPath of `xcodebuild` builds of the Anglesite and AnglesiteMobile
#   schemes. Each must be a complete build from nothing: a text that no file of the build has is
#   taken out of the catalog, or marked as stale when it has translations. What only another build
#   has, such as a Release build, scripts/open-string-catalog-pr.py puts back.
# <out>: an empty or new folder. It gets the new catalogs, each with its path in the repository, and
#   `commit`, the commit that was built. The checkout stays as it is.
#
# The compiler writes the texts of each Swift file in a .stringsdata file (SWIFT_EMIT_LOC_STRINGS).
# The Xcode app puts those in the catalogs after a build. `xcodebuild` doesn't, so this does.
# .github/workflows/macos-selfhosted-nightly.yml runs it, and then
# scripts/open-string-catalog-pr.py makes the pull request.
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: $0 <derived-data> <out>" >&2
  exit 2
fi
derived_data="$1"
out="$2"
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# sync <target in project.yml> <folder in Sources/>
sync() {
  local target="$1" catalog="Sources/$2/Localizable.xcstrings" file files=()
  # Only the target's own files: the packages' texts aren't in the app's catalog. One architecture
  # has them all.
  while IFS= read -r -d '' file; do
    files+=("$file")
  done < <(find "$derived_data/Build/Intermediates.noindex/Anglesite.build" \
    -path "*/$target.build/Objects-normal/arm64/*.stringsdata" -print0)
  # Fewer files than Swift files is not an error (a file can have no texts), but none is: then
  # xcstringstool would empty the catalog.
  if [[ ${#files[@]} -eq 0 ]]; then
    echo "error: no .stringsdata files of $target in $derived_data. Was the app built there?" >&2
    exit 1
  fi
  mkdir -p "$out/$(dirname "$catalog")"
  cp "$catalog" "$out/$catalog"
  xcrun xcstringstool sync "$out/$catalog" --stringsdata "${files[@]}"
  # As scripts/git-hooks/pre-commit: Apple's tools leave out the last newline.
  [[ -z "$(tail -c 1 "$out/$catalog")" ]] || echo >> "$out/$catalog"
  echo "$catalog: texts from ${#files[@]} files"
}

sync Anglesite AnglesiteApp
sync AnglesiteMobile AnglesiteMobile
git rev-parse HEAD > "$out/commit"
