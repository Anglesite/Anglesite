#!/usr/bin/env bash
# Shared by scripts/build-container-image.sh and scripts/lib/stage-dev-image-context.sh: copy the
# MCP sidecar's package manifest and lockfile(s) into an image build context. Source this file,
# then call stage_sidecar_manifests <sidecar-src> <dest>.
#
# The sidecar (Anglesite/anglesite-skills) moved from npm to pnpm after v1.13.0, so a checkout
# ships either package-lock.json (older releases) or pnpm-lock.yaml + pnpm-workspace.yaml (the
# workspace file carries pnpm overrides and build approvals the frozen install checks against).
# Copy whichever exist; container/install-sidecar-deps.sh picks the package manager from them.

stage_sidecar_manifests() {
    local src="$1" dest="$2" f copied_lock=0
    cp "$src/package.json" "$dest/"
    for f in package-lock.json pnpm-lock.yaml pnpm-workspace.yaml; do
        if [[ -f "$src/$f" ]]; then
            cp "$src/$f" "$dest/"
            [[ "$f" == *lock* ]] && copied_lock=1
        fi
    done
    if [[ $copied_lock -eq 0 ]]; then
        echo "MCP sidecar at $src has neither package-lock.json nor pnpm-lock.yaml" >&2
        return 1
    fi
}
