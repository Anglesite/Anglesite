#!/usr/bin/env bash
# Shared staging step for scripts that build Containers/anglesite-dev/Dockerfile (the app's
# local dev-server image), whichever tool builds it (Apple `container` CLI or podman).
#
# Stages the MCP sidecar (from the sibling Anglesite plugin repo) and the website template's dependency
# manifests into the build context, and registers a cleanup trap so the staged, gitignored
# copies don't linger after the build. It also holds a per-checkout lock until the caller exits, so
# a second build in the same checkout stops with an error. Source this file, then call stage_dev_image_context "$CTX".
#
# The EXIT trap it registers runs in the *caller's* shell (this function is sourced, not
# subshelled) and overwrites any EXIT trap already set there.

# shellcheck source=SCRIPTDIR/sidecar-manifests.sh
source "$(dirname "${BASH_SOURCE[0]}")/sidecar-manifests.sh"

# Dependency-free "x.y.z" >= "x.y.z" compare — no jq, no `sort -V` (BSD sort on macOS, this
# script's only supported platform, doesn't have it). Non-numeric/missing components read as 0,
# which is fine for the plain release-tag versions this repo's sidecar actually publishes.
_version_ge() {
    local IFS=.
    local -a a=($1) b=($2)
    local i ai bi
    for i in 0 1 2; do
        ai="${a[i]:-0}"; bi="${b[i]:-0}"
        [[ "$ai" =~ ^[0-9]+$ ]] || ai=0
        [[ "$bi" =~ ^[0-9]+$ ]] || bi=0
        (( ai > bi )) && return 0
        (( ai < bi )) && return 1
    done
    return 0
}

# The oldest sidecar the app works with. Shared with scripts/build-container-image.sh.
#
# MCPClient/HTTPTransport dropped the initialize/Mcp-Session-Id handshake for the MCP
# 2026-07-28 stateless spec (#1277, PR #1377) and now send every request session-free. A
# sidecar older than v1.9.0 (sidecar #432) still runs the sessionful StreamableHTTPServerTransport,
# which 400s a client that never sends `initialize` — the container boots and previews fine,
# only the MCP path silently breaks. Since this staged image is a gitignored local build
# artifact (never rebuilt automatically), a checkout that predates this requirement would
# otherwise bake that mismatch into the image with no signal until a `tools/call` fails at
# runtime. v1.15.0 is the first release with the `duplicateBlock` op (sidecar #476) that the
# canvas's Duplicate sends for a block with child blocks (#2351), and with the editText fixes
# and editable text runs (sidecar #477-#480) that the block editor's in-canvas text editing
# (#2393) needs. v1.15.2 (sidecar #484) raises the floor again: it is the first to accept the
# `audio`/`video`/`captions` prop editors the template's blocks.manifest.json declares (#2366).
# An older sidecar rejects the whole manifest, so the block editor would offer no blocks.
# v1.16.0 (sidecar #487) adds the `get_node_source` read tool that block and outline Copy use
# (#2316); with an older sidecar, Copy can't give block Paste anything. v1.16.2 (sidecar #492)
# refuses an insert that would put a component inside itself through another component
# (#2625); with an older sidecar, Paste writes a component that never finishes rendering.
# v1.17.0 (sidecar #494 to #498) adds the `replaceBlocks` op that Return, Backspace, lists and
# Markdown shortcuts in the block editor send (#2831); an older sidecar refuses it, and the page
# loads again without the new paragraph. #498 also keeps the spaces at the start of a code block,
# so the release must have it.
# v1.18.0 (sidecar #507) lets a text have inline elements such as `sub` and `kbd`, which the Format
# menu adds; an older sidecar refuses an edit with one, and the page shows the old text again.
# v1.19.0 (sidecar #510) does the same for `b`, `i`, `time`, `ruby`, `bdi`, `bdo` and `wbr`.
# v1.21.0 (sidecar #513) keeps a reading for each character in one `ruby`; an older sidecar writes
# a `ruby` for each, and makes one of two with the same reading.
# v1.22.0 (sidecar #514) keeps a formula in a text that the owner edits; an older sidecar writes its
# LaTeX as text in place of it.
# This is the oldest sidecar the app fully works with, not the CI sidecar pin in
# .github/workflows/ci.yml: CI can pin a newer release without a change here. Raise it
# only when an app feature stops working with an older sidecar.
MIN_SIDECAR_VERSION="1.22.0"

# Fails loud if the sidecar checkout at $1's package.json declares a version older than $2
# ("x.y.z"). Without this, a too-old sidecar checkout bakes a broken MCP path into the staged
# image — the container still boots and serves the preview, so nothing else here would catch
# the mismatch before a `tools/call` 400s at runtime.
require_min_sidecar_version() {
    local sidecar_src="$1" min_version="$2" pkg_json="$1/package.json" found
    # sed -n prints nothing (and still exits 0) when the pattern doesn't match, unlike a
    # grep|sed pipeline: under this file's callers' `set -euo pipefail`, a no-match grep exits
    # 1, pipefail propagates that to the pipeline, and — because this is a plain assignment, not
    # `local`-combined — errexit fires right here, skipping the `-z "$found"` message below
    # entirely and aborting with no explanation on stderr. Confirmed the hard way in review.
    found="$(sed -nE 's/.*"version"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' "$pkg_json" | head -n1)"
    if [[ -z "$found" ]]; then
        echo "ERROR: could not read a \"version\" field from $pkg_json" >&2
        exit 1
    fi
    if ! _version_ge "$found" "$min_version"; then
        echo "ERROR: MCP sidecar checkout at $sidecar_src is v$found, but the app requires >= v$min_version." >&2
        echo "       (MCP 2026-07-28 stateless protocol, #1277 — an older sidecar 400s every tools/call.)" >&2
        echo "       Update the checkout, e.g.:" >&2
        echo "         git -C '$sidecar_src' fetch --tags && git -C '$sidecar_src' checkout v$min_version" >&2
        exit 1
    fi
}

# Takes the staging lock $1 for this script, or exits 75 (EX_TEMPFAIL) if it is held. Two runs in
# one checkout share the staged files and the vendored output, so each would delete the other's.
# The lock is a symlink whose target is the holder's pid: `ln -s` creates it and records the holder
# in one atomic step. A lock left by a killed run is reported, not reclaimed: two runs reclaiming
# at once could each remove the other's fresh lock.
_acquire_staging_lock() {
    local lock="$1" holder
    ln -s "$$" "$lock" 2>/dev/null && return 0
    holder="$(readlink "$lock" || true)"
    if [[ -z "$holder" ]]; then
        echo "ERROR: could not create the staging lock $lock" >&2
        echo "       If another image build just finished, re-run." >&2
    elif kill -0 "$holder" 2>/dev/null; then
        echo "ERROR: another image build (pid $holder) is running in this checkout." >&2
        echo "       Wait for it to finish, then re-run." >&2
    else
        echo "ERROR: an image build in this checkout (pid $holder) ended without removing its lock." >&2
        echo "       If no image build is running, remove the lock and re-run:" >&2
        echo "         rm '$lock'" >&2
    fi
    exit 75
}

stage_dev_image_context() {
    local ctx="$1"
    local root
    root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

    # Honor $ANGLESITE_SIDECAR_SRC for the MCP-server source boundary. ANGLESITE_PLUGIN_SRC
    # remains a compatibility alias for existing local development environments. The default is
    # the sibling anglesite-skills checkout. It is not ../anglesite: the sidecar repo was renamed
    # from Anglesite/anglesite (#1059), and on macOS's case-insensitive file system ../anglesite
    # is this app checkout (…/Anglesite) itself.
    local default_sidecar_src="$(cd "$root/.." && pwd)/anglesite-skills"
    local sidecar_src="${ANGLESITE_SIDECAR_SRC:-${ANGLESITE_PLUGIN_SRC:-$default_sidecar_src}}"

    if [[ ! -d "$sidecar_src" ]]; then
        echo "ERROR: MCP sidecar source not found at $sidecar_src" >&2
        echo "       Set ANGLESITE_SIDECAR_SRC or clone github.com/Anglesite/anglesite-skills as a sibling directory named 'anglesite-skills'." >&2
        exit 1
    fi
    # -ef compares device and inode, so this also catches ../anglesite on a case-insensitive
    # file system, where it is the same directory as this checkout.
    if [[ "$sidecar_src" -ef "$root" ]]; then
        echo "ERROR: $sidecar_src is this app checkout, not the MCP sidecar" >&2
        echo "       Point ANGLESITE_SIDECAR_SRC at a checkout of github.com/Anglesite/anglesite-skills." >&2
        exit 1
    fi
    if [[ ! -f "$sidecar_src/server/index.mjs" || ! -f "$sidecar_src/package.json" ]]; then
        echo "ERROR: $sidecar_src does not look like an Anglesite MCP sidecar" >&2
        echo "       Expected server/index.mjs and package.json." >&2
        exit 1
    fi

    require_min_sidecar_version "$sidecar_src" "$MIN_SIDECAR_VERSION"

    local sidecar_stage="$ctx/mcp-sidecar"
    local template_stage="$ctx/template"
    # Next to the context, not in it, so it is never sent to the builder.
    local lock="$(dirname "$ctx")/.$(basename "$ctx").lock"
    _acquire_staging_lock "$lock"

    # Clean up the staged sidecar + template + hydrate script on exit (success or failure) so
    # they don't accumulate in the build context, then release the lock. These are gitignored.
    # Set before staging starts, so a failure part-way is cleaned up too. The trap body is built
    # as a string with the paths substituted now — `local`s go out of scope with this function's
    # stack frame, so a trap naming them by variable (rather than value) would see them unbound
    # by the time EXIT actually fires.
    trap "rm -rf '$sidecar_stage' '$template_stage' '$ctx/hydrate.sh' '$ctx/install-sidecar-deps.sh'; rm -f '$lock'" EXIT

    echo "Staging MCP sidecar from $sidecar_src → $sidecar_stage"
    rm -rf "$sidecar_stage"
    mkdir -p "$sidecar_stage"

    # Copy the sidecar's server/ directory + package manifest and lockfile(s) (no node_modules,
    # no .git). container/install-sidecar-deps.sh installs from whichever lockfile it ships.
    rsync -a --delete \
        --exclude='node_modules/' \
        --exclude='.git/' \
        "$sidecar_src/server/" "$sidecar_stage/server/"
    stage_sidecar_manifests "$sidecar_src" "$sidecar_stage"

    echo "Sidecar staged: $(ls "$sidecar_stage")"

    # Stage the website template's dependency manifests + the hydrate script into the build
    # context, so the image can bake the template's full node_modules (design §5b, same pattern
    # as container/Dockerfile). hydrate.sh is shared with the Cloudflare image —
    # container/hydrate.sh is the single source.
    echo "Staging template manifests from $root/Resources/Template → $template_stage"
    rm -rf "$template_stage"
    mkdir -p "$template_stage"
    cp "$root/Resources/Template/package.json" "$template_stage/"
    cp "$root/Resources/Template/package-lock.json" "$template_stage/"
    cp "$root/container/hydrate.sh" "$ctx/hydrate.sh"
    cp "$root/container/install-sidecar-deps.sh" "$ctx/install-sidecar-deps.sh"
}
