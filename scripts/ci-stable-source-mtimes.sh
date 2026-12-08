#!/usr/bin/env bash
# Give every tracked file a modification time derived from its git blob hash, so the time is
# the same on every checkout of the same content.
#
# Why: SwiftPM decides what to recompile from each source file's modification time, and a CI
# checkout stamps every file with "now". A restored `.build` cache therefore matched nothing
# first-party: dependencies (whose checkouts live inside the cache) were skipped, but all of
# AnglesiteCore and every other module in this repo recompiled on every run. With hash-derived
# times, a file the PR did not change has the time the cache was built against and is skipped;
# a changed file has a different hash, so a different time, and is rebuilt.
#
# The time is built from the first 28 bits of the hash as a calendar date between 2001 and
# 2009 (never in the future). It is written with `touch -t` under TZ=UTC because that form
# is the same on BSD (macOS) and GNU (the swift:*-noble image) touch, and needs no
# epoch-to-date conversion, which is not.
#
# Acts on the checkout this script lives in, whatever the current directory. Run it before the
# cache-backed build.
#
# CI only, and it refuses to run anywhere else: in a working checkout it would make every
# tracked file look years old to editors, backup tools and anything else that reads file
# times. GitHub Actions sets CI=true (in container jobs too). The fixture test, which runs it
# only on throwaway clones, sets ANGLESITE_ALLOW_SOURCE_MTIMES=1 instead.
set -euo pipefail

if [ -z "${CI:-}" ] && [ "${ANGLESITE_ALLOW_SOURCE_MTIMES:-}" != 1 ]; then
  echo "error: ci-stable-source-mtimes.sh rewrites every tracked file's modification time and is meant for CI only (CI is not set)." >&2
  exit 1
fi

# The repo root comes from this script's own path, not `git rev-parse`, and git is pointed at
# a throwaway global config that trusts it: linux-build-test's container runs as a different
# user than the one that owns the checkout, and git refuses such a repo ("detected dubious
# ownership") unless safe.directory says otherwise. safe.directory is only honoured from a
# global or system config, never from `-c` or the environment, hence the file.
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$repo_root"
export TZ=UTC

trusting_config=$(mktemp)
trap 'rm -f "$trusting_config"' EXIT
printf '[safe]\n\tdirectory = %s\n' "$repo_root" > "$trusting_config"

GIT_CONFIG_GLOBAL="$trusting_config" git ls-files -s -z | {
  while IFS= read -r -d '' entry; do
    meta=${entry%%$'\t'*}
    path=${entry#*$'\t'}
    mode=${meta%% *}
    rest=${meta#* }
    hash=${rest%% *}
    # A submodule entry is a directory, not content of ours.
    if [ "$mode" = 160000 ]; then
      continue
    fi
    n=$((16#${hash:0:7}))
    printf -v stamp '%04d%02d%02d%02d%02d.%02d' \
      $((2001 + (n / 29030400) % 9)) \
      $(((n / 2419200) % 12 + 1)) \
      $(((n / 86400) % 28 + 1)) \
      $(((n / 3600) % 24)) \
      $(((n / 60) % 60)) \
      $((n % 60))
    # "./" keeps a path that starts with "-" from being read as an option.
    printf '%s\0./%s\0' "$stamp" "$path"
  done
  # -c: never create a file that is tracked but absent from the working tree.
  # -h: stamp a symlink itself, not the (possibly also tracked) file it points at.
  # -r: with no input (git failed, or nothing is tracked) run nothing. GNU xargs would
  #     otherwise run a bare `touch -t` once and bury git's own error under touch's; BSD
  #     xargs never does, and takes -r as a no-op.
} | xargs -0 -r -n 2 -P 8 touch -c -h -t
