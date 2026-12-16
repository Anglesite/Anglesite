#!/usr/bin/env bash
# Regenerates the checked-in OSS attribution manifests under Resources/Attributions/ from the
# app's three dependency sources. See
# docs/superpowers/specs/2026-07-31-oss-attributions-design.md.
#
# Usage:
#   scripts/generate-attributions.sh          # regenerate and overwrite Resources/Attributions/*.json
#   scripts/generate-attributions.sh --check  # regenerate into a temp dir and diff against the
#                                              # committed files; exits non-zero on any drift (CI mode).
#
# Requires: `swift package resolve` already run (app-binary), `npm ci` in Resources/Template
# (website-template) and in Resources/Template/emdash (emdash-site — the EmDash overlay's own
# lockfile, #2088), and — only for the container-image bucket — a sidecar checkout at
# $ANGLESITE_SIDECAR_SRC (falls back to ../anglesite-skills, same convention as
# scripts/lib/stage-dev-image-context.sh), which scripts/generate-container-attributions.sh
# installs for the Linux images in a temp dir. Missing sidecar is a warning, not a failure: this
# script must still succeed for contributors who don't have the sidecar checked out.
#
# The two npm buckets must be generated from a darwin-arm64 install: `npm ci` resolves
# platform-specific optional packages (@esbuild/darwin-arm64, workerd-darwin-arm64, …), so a
# manifest generated on another platform never matches the committed one, and CI diffs both on
# macOS. On another platform, `npm ci --os=darwin --cpu=arm64` installs the same tree.
# Use the npm that CI's Node (scripts/node-version.txt) ships: npm 11 skips a lockfile entry
# marked "extraneous", npm 10 still installs it, and the manifests must match CI's tree.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OVERRIDES="$ROOT/scripts/attributions-overrides.json"
OUT_DIR="$ROOT/Resources/Attributions"

CHECK=0
if [[ "${1:-}" == "--check" ]]; then
    CHECK=1
elif [[ $# -gt 0 ]]; then
    echo "unknown argument: $1" >&2
    exit 2
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

echo "==> app-binary (Package.resolved)"
"$ROOT/scripts/generate-swift-attributions.sh" "$ROOT" "$WORK_DIR/app-binary.json" "$OVERRIDES"

echo "==> website-template (Resources/Template/node_modules)"
if [[ ! -d "$ROOT/Resources/Template/node_modules" ]]; then
    echo "error: Resources/Template/node_modules not found — run 'npm ci' in Resources/Template first." >&2
    exit 1
fi
node "$ROOT/scripts/generate-npm-attributions.mjs" "$ROOT/Resources/Template/node_modules" "$WORK_DIR/website-template.json" "$OVERRIDES"

# An EmDash site installs the overlay's lockfile — the template's dependencies plus EmDash's,
# resolved independently — so its notice needs its own manifest (#2088).
echo "==> emdash-site (Resources/Template/emdash/node_modules)"
if [[ ! -d "$ROOT/Resources/Template/emdash/node_modules" ]]; then
    echo "error: Resources/Template/emdash/node_modules not found — run 'npm ci' in Resources/Template/emdash first." >&2
    exit 1
fi
node "$ROOT/scripts/generate-npm-attributions.mjs" "$ROOT/Resources/Template/emdash/node_modules" "$WORK_DIR/emdash-site.json" "$OVERRIDES"

SIDECAR_SRC="${ANGLESITE_SIDECAR_SRC:-${ANGLESITE_PLUGIN_SRC:-$(cd "$ROOT/.." && pwd)/anglesite-skills}}"
if [[ -f "$SIDECAR_SRC/pnpm-lock.yaml" ]]; then
    echo "==> container-image ($SIDECAR_SRC, Linux install)"
    if ! "$ROOT/scripts/generate-container-attributions.sh" "$SIDECAR_SRC" "$WORK_DIR/container-image.json"; then
        rm -f "$WORK_DIR/container-image.json"
        echo "warning: Linux install of $SIDECAR_SRC failed — skipping container-image attributions." >&2
    fi
elif [[ -f "$SIDECAR_SRC/package.json" ]]; then
    echo "warning: $SIDECAR_SRC has no pnpm-lock.yaml (npm-era sidecar, ≤ v1.13.0) — skipping container-image attributions." >&2
else
    echo "warning: $SIDECAR_SRC/package.json not found — skipping container-image attributions." >&2
    echo "         Set ANGLESITE_SIDECAR_SRC to a sidecar checkout to include it." >&2
fi

if [[ $CHECK -eq 1 ]]; then
    STATUS=0
    shopt -s nullglob
    for f in "$WORK_DIR"/*.json; do
        name="$(basename "$f")"
        if [[ ! -f "$OUT_DIR/$name" ]]; then
            echo "missing committed manifest: Resources/Attributions/$name" >&2
            STATUS=1
        elif ! diff -u "$OUT_DIR/$name" "$f"; then
            echo "stale committed manifest: Resources/Attributions/$name (run scripts/generate-attributions.sh to refresh)" >&2
            STATUS=1
        fi
    done
    exit $STATUS
else
    mkdir -p "$OUT_DIR"
    cp "$WORK_DIR"/*.json "$OUT_DIR/"
    echo "Wrote manifests to $OUT_DIR"
fi
