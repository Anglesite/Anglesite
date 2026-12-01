#!/usr/bin/env bash
#
# Exercises container/install-sidecar-deps.sh's lockfile detection with
# --dry-run against throwaway sidecar fixtures, so no npm/pnpm install or
# network is needed:
#
#   * package-lock.json only            -> npm ci --omit=dev
#   * pnpm-lock.yaml + packageManager   -> npx pnpm@<version> install --prod --frozen-lockfile (hoisted)
#   * packageManager with +sha suffix   -> suffix stripped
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

expect_cmd() { # label, dir, expected
    local out
    if out=$(bash "$TARGET" --dry-run "$2" 2>&1) && [[ "$out" == "$3" ]]; then
        pass "$1"
    else
        fail "$1 (got: $out)"
    fi
}

expect_fail() { # label, dir
    if bash "$TARGET" --dry-run "$2" >/dev/null 2>&1; then
        fail "$1 (expected failure)"
    else
        pass "$1"
    fi
}

d=$(fixture npm '{"name":"anglesite"}' package-lock.json)
expect_cmd "npm lockfile → npm ci" "$d" "npm ci --omit=dev"

d=$(fixture pnpm '{"name":"anglesite","packageManager":"pnpm@12.25.1"}' pnpm-lock.yaml pnpm-workspace.yaml)
expect_cmd "pnpm lockfile → pinned pnpm" "$d" \
    "npx --yes pnpm@12.25.1 install --prod --frozen-lockfile --config.node-linker=hoisted"

d=$(fixture pnpm-sha '{"name":"anglesite","packageManager":"pnpm@12.25.1+sha512.abc"}' pnpm-lock.yaml)
expect_cmd "packageManager integrity suffix stripped" "$d" \
    "npx --yes pnpm@12.25.1 install --prod --frozen-lockfile --config.node-linker=hoisted"

d=$(fixture both '{"name":"anglesite","packageManager":"pnpm@12.25.1"}' pnpm-lock.yaml package-lock.json)
expect_cmd "pnpm lockfile wins over a stray package-lock.json" "$d" \
    "npx --yes pnpm@12.25.1 install --prod --frozen-lockfile --config.node-linker=hoisted"

d=$(fixture pnpm-nopm '{"name":"anglesite"}' pnpm-lock.yaml)
expect_fail "pnpm lockfile without packageManager fails" "$d"

d=$(fixture nolock '{"name":"anglesite"}')
expect_fail "no lockfile fails" "$d"

d=$(fixture nopkg '' package-lock.json)
expect_fail "no package.json fails" "$d"

exit $overall_status
