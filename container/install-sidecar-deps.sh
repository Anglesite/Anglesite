#!/usr/bin/env bash
#
# Install the MCP sidecar's production dependencies in <dir>, using whichever
# lockfile the sidecar checkout ships:
#
#   pnpm-lock.yaml     → pnpm (version from package.json "packageManager"),
#                        --prod --frozen-lockfile, node-linker=hoisted
#   package-lock.json  → npm ci --omit=dev
#
# The sidecar (Anglesite/anglesite-skills) moved its own tooling from npm to
# pnpm after v1.13.0; releases before that ship package-lock.json. Handling
# both keeps older sidecar pins (CI, require_min_sidecar_version) working.
#
# node-linker=hoisted gives npm's flat node_modules layout, so consumers that
# walk node_modules (scripts/generate-npm-attributions.mjs, the Playwright
# cleanup in the Dockerfiles) see the same tree shape either way.
#
# Single source for container/Dockerfile, Containers/anglesite-dev/Dockerfile
# (both staged into their build contexts like hydrate.sh) and CI.
#
# Usage: install-sidecar-deps.sh [--allow-drift] [--dry-run] <dir>
#   --allow-drift  if the frozen install fails (lockfile out of sync with
#                  package.json), warn and retry with a non-frozen install
#   --dry-run      print the install command instead of running it

set -euo pipefail

allow_drift=0
dry_run=0
dir=""
for arg in "$@"; do
    case "$arg" in
        --allow-drift) allow_drift=1 ;;
        --dry-run) dry_run=1 ;;
        -*) echo "install-sidecar-deps: unknown option $arg" >&2; exit 2 ;;
        *) dir="$arg" ;;
    esac
done
[[ -n "$dir" ]] || { echo "usage: install-sidecar-deps.sh [--allow-drift] [--dry-run] <dir>" >&2; exit 2; }
[[ -f "$dir/package.json" ]] || { echo "install-sidecar-deps: no package.json in $dir" >&2; exit 1; }

export NPM_CONFIG_FUND=false NPM_CONFIG_AUDIT=false

if [[ -f "$dir/pnpm-lock.yaml" ]]; then
    pm=$(node -p 'require(process.argv[1]).packageManager ?? ""' "$dir/package.json")
    [[ "$pm" == pnpm@* ]] || {
        echo "install-sidecar-deps: $dir has pnpm-lock.yaml but package.json packageManager is '$pm' (want pnpm@<version>)" >&2
        exit 1
    }
    # Strip any +sha512 integrity suffix corepack may append.
    pnpm_cmd=(npx --yes "${pm%%+*}")
    frozen=("${pnpm_cmd[@]}" install --prod --frozen-lockfile --config.node-linker=hoisted)
    drift=("${pnpm_cmd[@]}" install --prod --no-frozen-lockfile --config.node-linker=hoisted)
elif [[ -f "$dir/package-lock.json" ]]; then
    frozen=(npm ci --omit=dev)
    drift=(npm install --omit=dev)
else
    echo "install-sidecar-deps: $dir has neither pnpm-lock.yaml nor package-lock.json" >&2
    exit 1
fi

if [[ $dry_run -eq 1 ]]; then
    echo "${frozen[*]}"
    exit 0
fi

cd "$dir"
if ! "${frozen[@]}"; then
    [[ $allow_drift -eq 1 ]] || exit 1
    echo "WARN: sidecar lockfile out of sync — falling back to: ${drift[*]}" >&2
    "${drift[@]}"
fi
