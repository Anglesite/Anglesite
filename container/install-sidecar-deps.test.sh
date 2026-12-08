#!/usr/bin/env bash
#
# Exercises container/install-sidecar-deps.sh's lockfile detection with
# --dry-run against throwaway sidecar fixtures, so no npm/pnpm install or
# network is needed:
#
#   * package-lock.json only            -> npm ci --omit=dev
#   * pnpm-lock.yaml + packageManager   -> pnpm@<version> install --frozen-lockfile --prod (hoisted)
#   * packageManager integrity suffix   -> enforced against the pnpm tarball
#   * --allow-drift                     -> fallback command printed too
#   * --linux-images                    -> linux arm64+x64 target flags (pnpm), refused (npm)
#   * two directory arguments           -> usage error
#   * pnpm-lock.yaml, no packageManager -> fails
#   * no lockfile                       -> fails
#   * no package.json                   -> fails
#
# Needs node on PATH. Runs in CI's build-test lane (ci.yml). Run it locally after changing
# install-sidecar-deps.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="$SCRIPT_DIR/install-sidecar-deps.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

overall_status=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; overall_status=1; }

fixture() { # name, package.json contents, lockfiles...
    local d="$tmp/$1"; shift
    mkdir -p "$d"
    [[ -n "$1" ]] && printf '%s\n' "$1" > "$d/package.json"
    shift
    for f in "$@"; do : > "$d/$f"; done
    echo "$d"
}

expect_cmd() { # label, dir, expected, [extra args...]
    local out label="$1" d="$2" want="$3"; shift 3
    if out=$(bash "$TARGET" --dry-run "$@" "$d" 2>&1) && [[ "$out" == "$want" ]]; then
        pass "$label"
    else
        fail "$label (got: $out)"
    fi
}

expect_fail() { # label, args...
    local label="$1"; shift
    if bash "$TARGET" --dry-run "$@" >/dev/null 2>&1; then
        fail "$label (expected failure)"
    else
        pass "$label"
    fi
}

PNPM_CMD="pnpm@12.25.1 install --frozen-lockfile --prod --config.node-linker=hoisted --config.store-dir=<tmp>/store"
PNPM_DRIFT="pnpm@12.25.1 install --no-frozen-lockfile --prod --config.node-linker=hoisted --config.store-dir=<tmp>/store"

# A stand-in pnpm tarball and its corepack-style digest, for the integrity cases.
tgz="$tmp/pnpm-12.25.1.tgz"
printf 'not really pnpm\n' > "$tgz"
good_sha=$(node -p 'require("crypto").createHash("sha512").update(require("fs").readFileSync(process.argv[1])).digest("hex")' "$tgz")
bad_sha=$(printf '0%.0s' {1..128})

d=$(fixture npm '{"name":"anglesite"}' package-lock.json)
expect_cmd "npm lockfile → npm ci" "$d" "npm ci --omit=dev"
expect_cmd "npm --allow-drift → fallback printed" "$d" $'npm ci --omit=dev\nfallback: npm install --omit=dev' --allow-drift
expect_fail "npm --linux-images → refused" --linux-images "$d"

d=$(fixture pnpm '{"name":"anglesite","packageManager":"pnpm@12.25.1"}' pnpm-lock.yaml pnpm-workspace.yaml)
expect_cmd "pnpm lockfile → pinned pnpm" "$d" "$PNPM_CMD"
expect_cmd "pnpm --allow-drift → fallback printed" "$d" "$PNPM_CMD"$'\n'"fallback: $PNPM_DRIFT" --allow-drift

expect_cmd "pnpm --linux-images → linux arm64+x64 targets" "$d" "$PNPM_CMD --os=linux --cpu=arm64 --cpu=x64 --libc=glibc --ignore-scripts" --linux-images

d=$(fixture both '{"name":"anglesite","packageManager":"pnpm@12.25.1"}' pnpm-lock.yaml package-lock.json)
expect_cmd "pnpm lockfile wins over a stray package-lock.json" "$d" "$PNPM_CMD"

d=$(fixture pnpm-good "{\"name\":\"anglesite\",\"packageManager\":\"pnpm@12.25.1+sha512.$good_sha\"}" pnpm-lock.yaml)
INSTALL_SIDECAR_PNPM_TARBALL="$tgz" expect_cmd "integrity suffix matches tarball → accepted" "$d" "$PNPM_CMD"

d=$(fixture pnpm-bad "{\"name\":\"anglesite\",\"packageManager\":\"pnpm@12.25.1+sha512.$bad_sha\"}" pnpm-lock.yaml)
INSTALL_SIDECAR_PNPM_TARBALL="$tgz" expect_fail "integrity suffix mismatch → refused" "$d"

d=$(fixture pnpm-algo '{"name":"anglesite","packageManager":"pnpm@12.25.1+nope.abc"}' pnpm-lock.yaml)
INSTALL_SIDECAR_PNPM_TARBALL="$tgz" expect_fail "unknown integrity algorithm → refused" "$d"

d=$(fixture pnpm-nopm '{"name":"anglesite"}' pnpm-lock.yaml)
expect_fail "pnpm lockfile without packageManager fails" "$d"

d=$(fixture nolock '{"name":"anglesite"}')
expect_fail "no lockfile fails" "$d"

d=$(fixture nopkg '' package-lock.json)
expect_fail "no package.json fails" "$d"

expect_fail "two directory arguments → usage error" "$tmp/npm" "$tmp/pnpm"

exit $overall_status
