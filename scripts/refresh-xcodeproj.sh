#!/usr/bin/env bash
#
# The "Regenerate Xcode project" build phase of project.yml's targets: brings the gitignored
# Anglesite.xcodeproj up to date with project.yml and Sources/ (#123) without ever removing
# the project directory (#2627).
#
# Why not just run `xcodegen generate` here: xcodegen deletes Anglesite.xcodeproj and copies a
# new one into its place on every run, even when nothing changed. Xcode compiles package targets
# with that directory as the working directory, at the same time as this phase, so each compile
# in flight at that moment fails with "failed to determine current working directory".
#
# Instead, xcodegen runs in a scratch directory that links to everything in the repo except the
# project. Only generated files that differ are then moved into the real project, each with a
# rename. A current project is not touched at all, and a stale one keeps its directory.
#
# Xcode has already read its list of files to compile when this phase runs, so a project that
# just went stale can still fail *this* build; the next one succeeds.
#
# Files that xcodegen no longer generates (such as the scheme of a removed target) stay until the
# next plain `xcodegen generate`, which the git hooks and scripts/build-app.sh run.
#
# Best-effort like the other pre-build scripts: warns and continues if xcodegen isn't installed.
# scripts/build-app.sh sets ANGLESITE_XCODEPROJ_CURRENT=1, because it has just regenerated.

set -euo pipefail

if [[ "${ANGLESITE_XCODEPROJ_CURRENT:-}" == "1" ]]; then
  echo "Anglesite.xcodeproj was regenerated before this build — nothing to do."
  exit 0
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "warning: xcodegen not found on PATH — skipping project regeneration (brew install xcodegen)." >&2
  exit 0
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
project="$repo_root/Anglesite.xcodeproj"

# Inside the repo's own (gitignored) .build, so that `mv` below is a rename on one volume and
# not a copy that another process could read half-written. One scratch directory per run: several
# targets run this phase, and Xcode may run them at the same time.
mkdir -p "$repo_root/.build"
scratch="$(mktemp -d "$repo_root/.build/refresh-xcodeproj.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

# Same directory name as the repo: xcodegen names the local package reference after it.
mirror="$scratch/$(basename "$repo_root")"
mkdir "$mirror"
for entry in "$repo_root"/*; do
  case "$entry" in
    "$project") ;;
    # A copy, not a link: xcodegen follows a linked spec and writes next to the original.
    "$repo_root/project.yml") cp "$entry" "$mirror/" ;;
    *) ln -s "$entry" "$mirror/" ;;
  esac
done

(cd "$mirror" && xcodegen generate --quiet)
if [[ ! -f "$mirror/Anglesite.xcodeproj/project.pbxproj" ]]; then
  echo "error: xcodegen did not write the project to $mirror." >&2
  exit 1
fi

updated=0
while IFS= read -r -d '' generated; do
  installed="$project/${generated#"$mirror/Anglesite.xcodeproj/"}"
  if ! cmp -s "$generated" "$installed"; then
    mkdir -p "$(dirname "$installed")"
    mv -f "$generated" "$installed"
    updated=1
  fi
done < <(find "$mirror/Anglesite.xcodeproj" -type f -print0)

if [[ "$updated" == 1 ]]; then
  echo "warning: Anglesite.xcodeproj was out of date and has been updated. If this build fails, build again." >&2
fi
