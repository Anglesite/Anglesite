#!/usr/bin/env bash
# Generates the container-image attributions manifest from the MCP sidecar's dependencies as the
# Linux container images install them, whatever platform this runs on.
#
# Usage: scripts/generate-container-attributions.sh <sidecar-src> <output.json>
#
# The images (Containers/anglesite-dev, container/) are linux/arm64 or linux/amd64, so a plain
# install on a macOS host — what the sidecar's own node_modules holds — lists the wrong native
# packages (darwin sharp/libvips, fsevents) and misses the Linux ones. This copies the sidecar's
# package manifest and lockfiles into a temp dir, installs them with
# `install-sidecar-deps.sh --linux-images` (linux, arm64 + x64), and generates from that tree.
# The sidecar's own node_modules is left alone (CI's e2e tests run the server from it).
#
# Playwright stays listed: Containers/anglesite-dev deletes it after install, but the container/
# image (Cloudflare Sandbox) ships it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

[[ $# -eq 2 ]] || { echo "usage: generate-container-attributions.sh <sidecar-src> <output.json>" >&2; exit 2; }
SRC="$1"
OUT="$2"
[[ -f "$SRC/package.json" ]] || { echo "generate-container-attributions: no package.json in $SRC" >&2; exit 1; }

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
for f in package.json pnpm-lock.yaml pnpm-workspace.yaml package-lock.json; do
    [[ ! -f "$SRC/$f" ]] || cp "$SRC/$f" "$stage/"
done

PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 "$ROOT/container/install-sidecar-deps.sh" --linux-images "$stage" >&2
node "$ROOT/scripts/generate-npm-attributions.mjs" "$stage/node_modules" "$OUT" "$ROOT/scripts/attributions-overrides.json"
