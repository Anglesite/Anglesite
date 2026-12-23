#!/usr/bin/env bash
#
# Exercises scripts/pin-cloudflare-canonical-image.sh against a throwaway
# container/ fixture (#1644), so the digest-file -> Dockerfile.cloudflare and
# LinuxDevImagePin.swift (#1291) rewrites are checked without touching this repo's real files:
#
#   * missing CANONICAL_IMAGE_DIGEST       -> fails, Dockerfile unchanged
#   * empty CANONICAL_IMAGE_DIGEST         -> fails, Dockerfile unchanged
#   * malformed reference (no sha256)      -> fails, Dockerfile unchanged
#   * valid "repo@sha256:<digest>"         -> ARG CANONICAL_IMAGE rewritten,
#                                              rest of the Dockerfile untouched
#   * already pinned to the same value     -> no-op, exits 0
#   * --check                              -> agrees after a pin, fails on a hand edit
#   * --verify-public (stubbed curl)       -> private, one-platform and unpinned images fail
#
# Then runs --check on this repo's own files, so a hand-edited Swift pin fails here. (A PR that
# changes only container/CANONICAL_IMAGE_DIGEST doesn't trigger this lane.)
#
# Runs in CI's linux-build-test lane (ci.yml). No docker/network dependency — the one command
# that uses the network runs against a stub `curl`. Run it locally after changing
# pin-cloudflare-canonical-image.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="$SCRIPT_DIR/pin-cloudflare-canonical-image.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

overall_status=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; overall_status=1; }

DIGEST="sha256:$(printf 'a%.0s' $(seq 1 64))"
REPO_REF="ghcr.io/anglesite/anglesite-devserver@${DIGEST}"

dockerfile_fixture() {
    cat <<'EOF'
ARG CANONICAL_IMAGE=ghcr.io/anglesite/anglesite-devserver:dev
ARG SANDBOX_IMAGE=docker.io/cloudflare/sandbox:0.12.1

FROM ${SANDBOX_IMAGE} AS sandbox
FROM ${CANONICAL_IMAGE}
EOF
}

# Sets up a fresh container/ fixture under $1 and returns its path components
# via the DOCKERFILE / DIGEST_FILE globals the caller reads afterward.
setup_case() {
    local case_dir="$tmp/$1"
    mkdir -p "$case_dir/container"
    dockerfile_fixture > "$case_dir/container/Dockerfile.cloudflare"
    DOCKERFILE="$case_dir/container/Dockerfile.cloudflare"
    DIGEST_FILE="$case_dir/container/CANONICAL_IMAGE_DIGEST"
    REPO_ROOT="$case_dir"
    PIN_SWIFT="$case_dir/Sources/AnglesiteCore/Platform/LinuxDevImagePin.swift"
}

run_target() {
    # The script derives REPO_ROOT/CONTAINER_DIR from its own location, so run
    # a copy staged inside each fixture's tree.
    mkdir -p "$REPO_ROOT/scripts"
    cp "$TARGET" "$REPO_ROOT/scripts/pin-cloudflare-canonical-image.sh"
    (cd "$REPO_ROOT" && bash scripts/pin-cloudflare-canonical-image.sh "$@")
}

# ---- missing digest file -----------------------------------------------------
setup_case missing
if out=$(run_target 2>&1); then
    fail "missing digest file should exit non-zero"
else
    echo "$out" | grep -qF "missing" && pass "missing digest file: fails with a clear message" \
        || fail "missing digest file: error message unclear: $out"
fi
grep -q '^ARG CANONICAL_IMAGE=ghcr.io/anglesite/anglesite-devserver:dev$' "$DOCKERFILE" \
    && pass "missing digest file: Dockerfile untouched" || fail "missing digest file: Dockerfile was modified"

# ---- empty digest file --------------------------------------------------------
setup_case empty
: > "$DIGEST_FILE"
if out=$(run_target 2>&1); then
    fail "empty digest file should exit non-zero"
else
    pass "empty digest file: fails"
fi
grep -q '^ARG CANONICAL_IMAGE=ghcr.io/anglesite/anglesite-devserver:dev$' "$DOCKERFILE" \
    && pass "empty digest file: Dockerfile untouched" || fail "empty digest file: Dockerfile was modified"

# ---- malformed reference -------------------------------------------------------
setup_case malformed
echo "ghcr.io/anglesite/anglesite-devserver:dev" > "$DIGEST_FILE"
if out=$(run_target 2>&1); then
    fail "malformed reference should exit non-zero"
else
    echo "$out" | grep -qF "does not look like" && pass "malformed reference: fails with a clear message" \
        || fail "malformed reference: error message unclear: $out"
fi
grep -q '^ARG CANONICAL_IMAGE=ghcr.io/anglesite/anglesite-devserver:dev$' "$DOCKERFILE" \
    && pass "malformed reference: Dockerfile untouched" || fail "malformed reference: Dockerfile was modified"

# ---- valid digest --------------------------------------------------------------
setup_case valid
echo "$REPO_REF" > "$DIGEST_FILE"
if out=$(run_target 2>&1); then
    pass "valid digest: exits 0"
else
    fail "valid digest: exited non-zero: $out"
fi
grep -qF "ARG CANONICAL_IMAGE=${REPO_REF}" "$DOCKERFILE" \
    && pass "valid digest: ARG CANONICAL_IMAGE rewritten" || fail "valid digest: ARG CANONICAL_IMAGE not rewritten"
grep -q '^ARG SANDBOX_IMAGE=docker.io/cloudflare/sandbox:0.12.1$' "$DOCKERFILE" \
    && pass "valid digest: unrelated ARG line untouched" || fail "valid digest: unrelated ARG line was modified"
grep -qF "public static let reference: String? = \"${REPO_REF}\"" "$PIN_SWIFT" \
    && pass "valid digest: Linux app pin written" || fail "valid digest: Linux app pin not written"
[[ ! -f "${DOCKERFILE}.bak" ]] && pass "valid digest: no leftover .bak file" || fail "valid digest: leftover ${DOCKERFILE}.bak"

# ---- already pinned to the same value ------------------------------------------
setup_case idempotent
echo "$REPO_REF" > "$DIGEST_FILE"
sed -i.tmp "s|^ARG CANONICAL_IMAGE=.*|ARG CANONICAL_IMAGE=${REPO_REF}|" "$DOCKERFILE" && rm -f "${DOCKERFILE}.tmp"
if out=$(run_target 2>&1); then
    echo "$out" | grep -qF "already pins" && pass "already pinned: no-op with a clear message" \
        || fail "already pinned: unexpected message: $out"
else
    fail "already pinned: exited non-zero: $out"
fi

# ---- --check -------------------------------------------------------------------
if out=$(run_target --check 2>&1); then
    pass "--check: agrees right after a pin"
else
    fail "--check: failed right after a pin: $out"
fi
sed -i.tmp 's/@sha256:a/@sha256:b/' "$PIN_SWIFT" && rm -f "${PIN_SWIFT}.tmp"
if out=$(run_target --check 2>&1); then
    fail "--check: accepted a hand-edited pin"
else
    grep -qF "does not match" <<<"$out" && pass "--check: rejects a hand-edited pin" \
        || fail "--check: error message unclear: $out"
fi

# ---- --verify-public -------------------------------------------------------------
# Stub curl: the token request answers from $STUB_TOKEN, the manifest request from $STUB_MANIFEST.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/curl" <<'EOF'
#!/bin/sh
case "$*" in
    */token*) printf '%s\n' "$STUB_TOKEN" ;;
    *) printf '%s\n' "$STUB_MANIFEST" ;;
esac
EOF
chmod +x "$tmp/bin/curl"

both='{"manifests":[{"platform":{"architecture": "amd64","os":"linux"}},{"platform":{"architecture": "arm64","os":"linux"}}]}'
one='{"manifests":[{"platform":{"architecture": "arm64","os":"linux"}}]}'

# verify_case <name> <expected exit> <expected text> <token answer> <manifest answer>
verify_case() {
    local out status=0
    out=$(PATH="$tmp/bin:$PATH" STUB_TOKEN="$4" STUB_MANIFEST="$5" run_target --verify-public 2>&1) || status=$?
    if [[ "$status" -eq "$2" ]] && grep -qF "$3" <<<"$out"; then
        pass "--verify-public: $1"
    else
        fail "--verify-public: $1 (exit $status): $out"
    fi
}

setup_case verify
echo "$REPO_REF" > "$DIGEST_FILE"
run_target >/dev/null
verify_case "a public image for both platforms passes" 0 "amd64 + arm64" '{"token":"t"}' "$both"
verify_case "a private image fails" 1 "make the package public" '{"errors":[{"code":"DENIED"}]}' "$both"
verify_case "a one-platform image fails" 1 "no linux/amd64 image" '{"token":"t"}' "$one"

setup_case verify-unpinned
mkdir -p "$(dirname "$PIN_SWIFT")"
sed 's/= "ghcr[^"]*"$/= nil/' "$tmp/verify/Sources/AnglesiteCore/Platform/LinuxDevImagePin.swift" > "$PIN_SWIFT"
verify_case "an app with no pinned image fails" 1 "no image is pinned" '{"token":"t"}' "$both"

# ---- this repo's own files -------------------------------------------------------
if out=$(bash "$TARGET" --check 2>&1); then
    pass "this repo: $out"
else
    fail "this repo: $out"
fi

exit $overall_status
