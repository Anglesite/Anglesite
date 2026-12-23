#!/usr/bin/env bash
#
# Exercises vendor-container-image.sh's build-context handling without the Apple `container` CLI:
# a stub `container` on PATH records the context `container build` gets and fakes `image save`.
# Checks that the build runs from Containers/anglesite-dev itself, that it holds every staged file,
# that the staged files and the lock are gone afterwards, that a second run is refused while the
# lock is held, and that a CLI too old to build from the checkout is refused before staging. Runs against a throwaway copy of the files the script needs,
# never the real tree.
#
# It guards the mechanism only: it cannot show what the real builder reads or skips; only a real
# run on a Mac can show that.
# `rsync` is stubbed too (the staging helper uses it), so the swift-image Linux lane needs nothing.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; failures=$((failures + 1)); }

# --- A minimal tree with the real script and its libraries -----------------------------------
root="$WORK/root"
mkdir -p "$root/scripts/lib" "$root/container" "$root/Containers/anglesite-dev" \
    "$root/Resources/Template" "$root/Resources/container-image" "$root/Sources/AnglesiteCore/AI"
cp "$REPO/scripts/vendor-container-image.sh" "$root/scripts/"
for lib in container-cli.sh stage-dev-image-context.sh mcp-protocol-version.sh sidecar-manifests.sh; do
    cp "$REPO/scripts/lib/$lib" "$root/scripts/lib/"
done
cp "$REPO/container/hydrate.sh" "$REPO/container/install-sidecar-deps.sh" "$root/container/"
printf 'FROM scratch\n' > "$root/Containers/anglesite-dev/Dockerfile"
echo '{"name":"template"}' > "$root/Resources/Template/package.json"
echo '{"lockfileVersion":3}' > "$root/Resources/Template/package-lock.json"
touch "$root/Resources/container-image/.gitkeep"
echo '    public static let protocolVersion = "2026-07-28"' > "$root/Sources/AnglesiteCore/AI/MCPClient.swift"

# A minimal sidecar checkout.
sidecar="$WORK/sidecar"
mkdir -p "$sidecar/server"
echo 'console.log("mcp")' > "$sidecar/server/index.mjs"
echo '{"name":"anglesite","version":"9.8.7"}' > "$sidecar/package.json"
echo 'lockfileVersion: 9' > "$sidecar/pnpm-lock.yaml"

# --- Stubs ------------------------------------------------------------------------------------
stubs="$WORK/stubs"
mkdir -p "$stubs"
log="$WORK/container.log"
cat > "$stubs/container" <<STUB
#!/usr/bin/env bash
case "\$1" in
    --version) [[ -z "\${STUB_VERSION_FAILS:-}" ]] || exit 3
        echo "container CLI version \${STUB_CLI_VERSION:-1.7.1} (build: release, commit: 0000000)"; exit 0 ;;
    system) exit 0 ;;
    build)
        ctx="\${!#}"
        echo "context=\$ctx" >> "$log"
        [[ -z "\${STUB_BUILD_FAILS:-}" ]] || exit 1
        readlink "$root/Containers/.anglesite-dev.lock" > "$WORK/lock-during-build.txt"
        (cd "\$ctx" && find . -type f | sort) > "$WORK/all.txt"
        exit 0 ;;
    image)
        out=""
        while [[ \$# -gt 0 ]]; do [[ "\$1" == --output ]] && out="\$2"; shift; done
        d="\$(mktemp -d)"; mkdir -p "\$d/blobs/sha256"; echo '{}' > "\$d/index.json"; echo '{}' > "\$d/oci-layout"
        tar -cf "\$out" -C "\$d" . ; rm -rf "\$d"
        exit 0 ;;
esac
exit 1
STUB
# rsync -a --delete --exclude=… SRC/ DST/  →  copy SRC/. into DST/ (the fixture has nothing to exclude).
cat > "$stubs/rsync" <<'STUB'
#!/usr/bin/env bash
args=(); for a in "$@"; do [[ "$a" == -* ]] || args+=("$a"); done
mkdir -p "${args[1]}" && cp -R "${args[0]}." "${args[1]}"
STUB
chmod +x "$stubs/container" "$stubs/rsync"

# --- Run ------------------------------------------------------------------------------------------
out="$WORK/out.log"
if PATH="$stubs:$PATH" ANGLESITE_SIDECAR_SRC="$sidecar" bash "$root/scripts/vendor-container-image.sh" > "$out" 2>&1; then
    pass "vendor-container-image.sh succeeds with stubbed container CLI"
else
    fail "vendor-container-image.sh failed:"; sed 's/^/  | /' "$out"
fi

ctx="$(sed -n 's/^context=//p' "$log" 2>/dev/null | head -1)"
if [[ -n "$ctx" && "$ctx" -ef "$root/Containers/anglesite-dev" ]]; then
    pass "builds from Containers/anglesite-dev"
else
    fail "build context is '$ctx', want $root/Containers/anglesite-dev"
fi

expected="./Dockerfile
./hydrate.sh
./install-sidecar-deps.sh
./mcp-sidecar/package.json
./mcp-sidecar/pnpm-lock.yaml
./mcp-sidecar/server/index.mjs
./template/package-lock.json
./template/package.json"
if [[ "$(cat "$WORK/all.txt" 2>/dev/null)" == "$expected" ]]; then
    pass "build context holds every staged file"
else
    fail "build context files differ:"; diff <(echo "$expected") "$WORK/all.txt" | sed 's/^/  | /' || true
fi
left="$(cd "$root/Containers/anglesite-dev" && ls -A | grep -v '^Dockerfile$' || true)"
if [[ -z "$left" ]]; then pass "staged files removed from the checkout on exit"; else fail "staged files left in Containers/anglesite-dev: $left"; fi

if grep -q '"sidecarVersion": "9.8.7"' "$root/Resources/container-image/vendor-manifest.json" 2>/dev/null; then
    pass "vendor-manifest.json stamps the staged sidecar version"
else
    fail "vendor-manifest.json missing or wrong sidecarVersion"
fi

# --- A CLI that cannot build from the checkout is refused --------------------------------------
: > "$log"
if PATH="$stubs:$PATH" STUB_CLI_VERSION=1.1.0 ANGLESITE_SIDECAR_SRC="$sidecar" \
    bash "$root/scripts/vendor-container-image.sh" > "$out" 2>&1; then
    fail "accepted container CLI 1.1.0"
elif grep -q 'needs >= 1.7.1' "$out" && [[ ! -s "$log" ]] && ! grep -q Staging "$out"; then
    pass "refuses container CLI 1.1.0 before staging or building"
else
    fail "container CLI 1.1.0 failed for another reason:"; sed 's/^/  | /' "$out"
fi

if PATH="$stubs:$PATH" STUB_VERSION_FAILS=1 ANGLESITE_SIDECAR_SRC="$sidecar" \
    bash "$root/scripts/vendor-container-image.sh" > "$out" 2>&1; then
    fail "accepted a container CLI whose --version fails"
elif grep -q 'an unknown version' "$out"; then
    pass "explains a container CLI whose --version fails"
else
    fail "no explanation when container --version fails:"; sed 's/^/  | /' "$out"
fi

# --- One build at a time per checkout -----------------------------------------------------------
lock="$root/Containers/.anglesite-dev.lock"
if [[ -s "$WORK/lock-during-build.txt" && ! -L "$lock" ]]; then
    pass "holds the lock during the build and releases it on exit"
else
    fail "lock not held during the build, or left behind"
fi

# run_locked <name> <holder pid> <message>: the lock is already taken, so the run must exit 75
# without building, and leave the lock and the holder's staged files alone.
run_locked() {
    local status=0 staged="$root/Containers/anglesite-dev/hydrate.sh"
    : > "$log"; ln -s "$2" "$lock"; echo holder > "$staged"
    PATH="$stubs:$PATH" ANGLESITE_SIDECAR_SRC="$sidecar" \
        bash "$root/scripts/vendor-container-image.sh" > "$out" 2>&1 || status=$?
    if [[ $status -eq 75 && ! -s "$log" && "$(readlink "$lock")" == "$2" && "$(cat "$staged")" == holder ]] \
        && grep -qF "$3" "$out"; then
        pass "$1"
    else
        fail "$1: exit $status"; sed 's/^/  | /' "$out"
    fi
    rm -f "$lock" "$staged"
}
run_locked "refuses to run while another build holds the lock" "$$" "another image build (pid $$) is running"
run_locked "explains how to remove a lock left by a dead run" "$(bash -c 'echo $$')" "rm '$lock'"

if PATH="$stubs:$PATH" STUB_BUILD_FAILS=1 ANGLESITE_SIDECAR_SRC="$sidecar" \
    bash "$root/scripts/vendor-container-image.sh" > "$out" 2>&1; then
    fail "succeeded although the build failed"
elif [[ -L "$lock" || -e "$root/Containers/anglesite-dev/hydrate.sh" ]]; then
    fail "a failed build left the lock or staged files behind"
else
    pass "a failed build releases the lock and cleans up"
fi

[[ $failures -eq 0 ]] || { echo "$failures failure(s)"; exit 1; }
echo "all passed"
