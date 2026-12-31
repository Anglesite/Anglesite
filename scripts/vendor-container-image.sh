#!/usr/bin/env bash
# Build the active macOS Apple Containerization image and export it as an OCI layout into
# Resources/container-image/.
#
# Apple's `container` CLI is the image builder. At runtime Anglesite imports this OCI layout
# and boots it with Apple's Containerization framework — builder and runtime share the same
# OCI implementation. Docker is not used anywhere on this path.
#
# Produces a gitignored, bundled app resource. Requires the Apple `container` CLI (≥ 1.7.1,
# https://github.com/apple/container) on an Apple-Silicon Mac.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib/container-cli.sh"
source "$ROOT/scripts/lib/stage-dev-image-context.sh"
source "$ROOT/scripts/lib/mcp-protocol-version.sh"
source "$ROOT/scripts/lib/artifact-lock.sh"
source "$ROOT/scripts/lib/image-source.sh"
# Fail fast, before staging work: no point copying the sidecar/template if the CLI is missing.
ensure_container_cli
# CLI 1.1.0 (builder shim 0.12.0) could send an empty build context from a checkout, so every COPY
# of a staged file failed with "not found" (#2444). 1.7.1 is the oldest version verified to build
# from the checkout; versions in between are untested.
MIN_CONTAINER_CLI="1.7.1"
CLI_VERSION="$(container --version | sed -nE 's/.*version ([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' || true)" # || true: report a failing CLI below
if ! _version_ge "$CLI_VERSION" "$MIN_CONTAINER_CLI"; then
    echo "ERROR: 'container' CLI is ${CLI_VERSION:-an unknown version}, but this script needs >= $MIN_CONTAINER_CLI." >&2
    echo "       Update it from https://github.com/apple/container/releases and re-run." >&2
    exit 1
fi
CTX="$ROOT/Containers/anglesite-dev"
OUT="$ROOT/Resources/container-image"

stage_dev_image_context "$CTX"

# Captured now, before stage_dev_image_context's EXIT trap removes the staged sidecar copy — used
# below to stamp vendor-manifest.json once the image itself is built.
SIDECAR_VERSION="$(grep -m1 '"version"' "$CTX/mcp-sidecar/package.json" | sed -E 's/.*"version"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/')"

echo "Building anglesite-dev:latest (linux/arm64)…"

echo "Exporting OCI layout → $OUT"
# Wipe any stale layout contents but preserve the committed .gitkeep placeholder so
# git does not report a deletion (the gitignore rules exclude everything else in the dir).
find "$OUT" -mindepth 1 -not -name '.gitkeep' -delete 2>/dev/null || true
mkdir -p "$OUT"

# Build into the CLI's local image store, then export with `container image save`, which emits
# a spec-compliant OCI image layout (index.json + oci-layout + blobs/sha256/) as a tar archive.
# Two steps instead of `container build --output type=oci,dest=…` because that flag is broken in
# container CLI 1.1.0 and still in 1.7.1 (the build completes, then the CLI errors "image.tar doesn't exist" —
# the tarball never lands at dest; reproduced with a trivial FROM-alpine build). Side benefit:
# the store keeps anglesite-dev:latest between runs, so rebuilds are incremental — the same role
# the old docker-container buildx builder's cache played.
ARCHIVE="$OUT/image.tar"
# Pass only the arm64 base digest. Apple container 1.1 tries to resolve every declared FROM stage,
# including an unused amd64 stage, against the requested platform.
ARM64_BASE="node:24-bookworm-slim@sha256:e9b5516b06baeaea9a8e65a7aec6a85fbb960a30b52b66968f2c8092b3e2a3eb"
# Stamped into vendor-manifest.json below so check-container-resources.sh can catch this pin
# drifting from scripts/node-version.txt (#1815) — this image's Node base is pinned
# independently of container/Dockerfile's NODE_VERSION build-arg (which reads that file
# directly), and nothing else would catch the two guest images landing on different majors.
NODE_MAJOR="$(sed -E 's#^node:([0-9]+)-.*#\1#' <<< "$ARM64_BASE")"
IMAGE_SOURCE="$(image_source "$SIDECAR_VERSION" "$CTX" "$ARM64_BASE")"
# The name is fully qualified in both commands. The CLI stores a build under its qualified name, but
# `image save anglesite-dev:latest` prefers an image stored under exactly that short name, which an
# earlier CLI version can have left behind. The export then holds the old image.
IMAGE_NAME="docker.io/library/anglesite-dev:latest"
container build \
    --os linux --arch arm64 \
    --build-arg "BASE_IMAGE=$ARM64_BASE" \
    --label "$IMAGE_SOURCE_LABEL=$IMAGE_SOURCE" \
    --tag "$IMAGE_NAME" \
    "$CTX"
container image save --platform linux/arm64 --output "$ARCHIVE" "$IMAGE_NAME"

tar -xf "$ARCHIVE" -C "$OUT"
rm -f "$ARCHIVE"

# Verify the layout is valid before reporting success.
for f in oci-layout index.json blobs/sha256; do
    [[ -e "$OUT/$f" ]] || { echo "ERROR: OCI layout missing $f" >&2; exit 1; }
done

# The app looks the image up as anglesite-dev:latest (BundledImage.imageReference), so record that
# name. Only index.json changes, which no digest covers. The CLI may write "/" as "\/".
sed -E 's#docker\.io\\?/library\\?/anglesite-dev:latest#anglesite-dev:latest#g' "$OUT/index.json" > "$OUT/index.json.tmp"
mv "$OUT/index.json.tmp" "$OUT/index.json"
# sed succeeds even if it matched nothing, as when a later CLI records the name in another form. The
# app would then load the new image under that name and still start an old one that has this name.
if ! grep -qF '"anglesite-dev:latest"' "$OUT/index.json"; then
    echo "ERROR: the exported layout does not name the image anglesite-dev:latest:" >&2
    cat "$OUT/index.json" >&2
    find "$OUT" -mindepth 1 -not -name '.gitkeep' -delete
    exit 1
fi

# Another checkout can also replace the shared name between the build and the export.
if ! layout_has_image_source "$OUT" "$IMAGE_SOURCE"; then
    find "$OUT" -mindepth 1 -not -name '.gitkeep' -delete
    echo "ERROR: the exported image is not the one just built (no $IMAGE_SOURCE_LABEL=$IMAGE_SOURCE)." >&2
    echo "       Another image build may have finished at the same time. Re-run this script." >&2
    exit 1
fi

# Stamp the vendored image with the MCP protocol version this app build expects, the sidecar
# version it was built from, and the Node base it was built on — scripts/check-container-resources.sh
# compares the protocol version against the app's current expectation and the Node major version
# against scripts/node-version.txt on every build, so a sidecar/app protocol drift (e.g. a later
# `git pull` that bumps MCPClient.protocolVersion) or a Node pin drift (#1815) is caught before it
# surfaces as an opaque MCP-connect HTTP error, or an inconsistent in-container dev-server
# failure, at preview time (#1407).
cat > "$OUT/vendor-manifest.json" <<EOF
{
  "mcpProtocolVersion": "$(mcp_protocol_version)",
  "sidecarVersion": "$SIDECAR_VERSION",
  "imageSource": "$IMAGE_SOURCE",
  "nodeBaseImage": "$ARM64_BASE",
  "nodeMajorVersion": "$NODE_MAJOR",
  "vendoredAt": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF

echo "Done. Resources/container-image/ now holds an OCI layout."
echo "Contents:"
ls -la "$OUT"
