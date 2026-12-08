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
# pnpm itself is fetched with `npm pack` into a throwaway directory. When
# packageManager carries corepack's integrity suffix (pnpm@X+sha512.<hex>),
# the tarball's digest must match it or the install is refused; without a
# suffix, npm's registry-metadata integrity check is all there is. (Corepack
# would do the same check, but the corepack bundled with Node 24 can't launch
# pnpm ≥ 11, and Node 25 drops corepack.) The pnpm binary and its package
# store live in that directory and are deleted afterwards, so the image layer
# keeps only <dir>/node_modules.
#
# Single source for container/Dockerfile, Containers/anglesite-dev/Dockerfile
# (both staged into their build contexts like hydrate.sh) and CI.
#
# Usage: install-sidecar-deps.sh [--allow-drift] [--dry-run] [--linux-images] <dir>
#   --allow-drift  if the frozen install fails (lockfile out of sync with
#                  package.json), warn and retry with a non-frozen install
#   --linux-images install the packages the Linux container images get
#                  (linux, arm64 + x64) instead of the host's, with install
#                  scripts off. For the container-image attributions manifest
#                  only (scripts/generate-container-attributions.sh) — the
#                  result can't run on a macOS host. pnpm lockfiles only: npm
#                  can't target two CPUs in one install.
#   --dry-run      print the install command (and, with --allow-drift, the
#                  fallback) instead of running it. The pnpm integrity check
#                  still runs, against $INSTALL_SIDECAR_PNPM_TARBALL when set
#                  (tests) — otherwise it's skipped, since nothing is fetched.

set -euo pipefail

usage() { echo "usage: install-sidecar-deps.sh [--allow-drift] [--dry-run] [--linux-images] <dir>" >&2; exit 2; }

allow_drift=0
dry_run=0
linux_images=0
dir=""
for arg in "$@"; do
    case "$arg" in
        --allow-drift) allow_drift=1 ;;
        --dry-run) dry_run=1 ;;
        --linux-images) linux_images=1 ;;
        -*) echo "install-sidecar-deps: unknown option $arg" >&2; usage ;;
        *) [[ -z "$dir" ]] || usage; dir="$arg" ;;
    esac
done
[[ -n "$dir" ]] || usage
[[ -f "$dir/package.json" ]] || { echo "install-sidecar-deps: no package.json in $dir" >&2; exit 1; }
dir=$(cd "$dir" && pwd)

export NPM_CONFIG_FUND=false NPM_CONFIG_AUDIT=false

# verify_integrity <file> <algo.hex> — corepack's packageManager suffix format.
# shellcheck disable=SC2016 # the node script is single-quoted on purpose
verify_integrity() {
    node -e '
        const [file, spec] = process.argv.slice(1);
        const dot = spec.indexOf(".");
        const algo = spec.slice(0, dot), want = spec.slice(dot + 1).toLowerCase();
        let got;
        try {
            got = require("crypto").createHash(algo).update(require("fs").readFileSync(file)).digest("hex");
        } catch (e) {
            console.error(`install-sidecar-deps: cannot check integrity "${spec}": ${e.message}`);
            process.exit(1);
        }
        if (dot < 1 || got !== want) {
            console.error(`install-sidecar-deps: pnpm tarball ${algo} digest ${got} does not match packageManager (${want})`);
            process.exit(1);
        }
    ' "$1" "$2"
}

work=""
trap '[[ -z "$work" ]] || rm -rf "$work"' EXIT

if [[ -f "$dir/pnpm-lock.yaml" ]]; then
    pm=$(node -p 'require(process.argv[1]).packageManager ?? ""' "$dir/package.json")
    [[ "$pm" == pnpm@* ]] || {
        echo "install-sidecar-deps: $dir has pnpm-lock.yaml but package.json packageManager is '$pm' (want pnpm@<version>)" >&2
        exit 1
    }
    pnpm_spec=${pm%%+*}
    integrity=""
    [[ "$pm" != *+* ]] || integrity=${pm#*+}

    tarball=${INSTALL_SIDECAR_PNPM_TARBALL:-}
    if [[ $dry_run -eq 1 ]]; then
        store="<tmp>/store"
        pnpm_bin="$pnpm_spec"
    else
        work=$(mktemp -d)
        store="$work/store"
        [[ -n "$tarball" ]] || tarball="$work/$(npm pack --silent --pack-destination "$work" "$pnpm_spec" | tail -n1)"
    fi
    if [[ -n "$integrity" && -n "$tarball" ]]; then
        verify_integrity "$tarball" "$integrity"
    fi
    if [[ $dry_run -eq 0 ]]; then
        npm install --global --silent --prefix "$work/pnpm" "$tarball"
        pnpm_bin="$work/pnpm/bin/pnpm"
    fi
    pnpm_args=(--prod --config.node-linker=hoisted --config.store-dir="$store")
    # --libc=glibc: both images are Debian (glibc). pnpm only applies it on a Linux host —
    # elsewhere it still installs the musl builds, which generate-container-attributions.sh
    # then prunes.
    [[ $linux_images -eq 0 ]] || pnpm_args+=(--os=linux --cpu=arm64 --cpu=x64 --libc=glibc --ignore-scripts)
    frozen=("$pnpm_bin" install --frozen-lockfile "${pnpm_args[@]}")
    drift=("$pnpm_bin" install --no-frozen-lockfile "${pnpm_args[@]}")
elif [[ -f "$dir/package-lock.json" ]]; then
    if [[ $linux_images -eq 1 ]]; then
        echo "install-sidecar-deps: --linux-images needs a pnpm-lock.yaml sidecar (npm can't target two CPUs at once)" >&2
        exit 1
    fi
    frozen=(npm ci --omit=dev)
    drift=(npm install --omit=dev)
else
    echo "install-sidecar-deps: $dir has neither pnpm-lock.yaml nor package-lock.json" >&2
    exit 1
fi

if [[ $dry_run -eq 1 ]]; then
    echo "${frozen[*]}"
    [[ $allow_drift -eq 0 ]] || echo "fallback: ${drift[*]}"
    exit 0
fi

cd "$dir"
if ! "${frozen[@]}"; then
    [[ $allow_drift -eq 1 ]] || exit 1
    echo "WARN: sidecar lockfile out of sync — falling back to: ${drift[*]}" >&2
    "${drift[@]}"
fi
