#!/usr/bin/env bash
#
# Exercises vendor-container-image.sh's build-context handling without the Apple `container` CLI:
# a stub `container` on PATH records the context `container build` gets and fakes `image save`.
# Checks that the build runs from a world-readable copy under /tmp (not from the checkout, where
# a real build once saw "transferring context: 2B"), that the copy holds every staged
# file even when a source file is mode 0600, and that both the copy and the staged files are gone
# afterwards. Runs against a throwaway copy of the files the script needs, never the real tree.
#
# It guards the mechanism only: the stub inspects mode bits and paths, and CI runs as root. It
# cannot show what the real builder reads or skips; only a real run on a Mac can show that.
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

# A sidecar checkout whose package.json other users cannot read.
sidecar="$WORK/sidecar"
mkdir -p "$sidecar/server"
echo 'console.log("mcp")' > "$sidecar/server/index.mjs"
echo '{"name":"anglesite","version":"9.8.7"}' > "$sidecar/package.json"
echo 'lockfileVersion: 9' > "$sidecar/pnpm-lock.yaml"
chmod 600 "$sidecar/package.json"

# --- Stubs ------------------------------------------------------------------------------------
stubs="$WORK/stubs"
mkdir -p "$stubs"
log="$WORK/container.log"
cat > "$stubs/container" <<STUB
#!/usr/bin/env bash
case "\$1" in
    system) exit 0 ;;
    build)
        ctx="\${!#}"
        echo "context=\$ctx" >> "$log"
        # Every staged file, with "other" read permission, as the builder would need them.
        (cd "\$ctx" && find . -type f -perm -o=r | sort) > "$WORK/readable.txt"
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
case "$ctx" in
    /tmp/anglesite-dev-context.*) pass "builds from a copy under /tmp ($ctx)" ;;
    *) fail "build context is '$ctx', want /tmp/anglesite-dev-context.*" ;;
esac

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
if [[ "$(cat "$WORK/readable.txt" 2>/dev/null)" == "$expected" ]]; then
    pass "every file in the build context is world-readable (source package.json was 0600)"
else
    fail "files the builder could not read:"; comm -23 <(echo "$expected") "$WORK/readable.txt" | sed 's/^/  | /'
fi

if [[ -n "$ctx" && ! -e "$ctx" ]]; then pass "temporary build context removed on exit"; else fail "temporary build context left at '$ctx'"; fi
left="$(cd "$root/Containers/anglesite-dev" && ls -A | grep -v '^Dockerfile$' || true)"
if [[ -z "$left" ]]; then pass "staged files removed from the checkout on exit"; else fail "staged files left in Containers/anglesite-dev: $left"; fi

if grep -q '"sidecarVersion": "9.8.7"' "$root/Resources/container-image/vendor-manifest.json" 2>/dev/null; then
    pass "vendor-manifest.json stamps the staged sidecar version"
else
    fail "vendor-manifest.json missing or wrong sidecarVersion"
fi

[[ $failures -eq 0 ]] || { echo "$failures failure(s)"; exit 1; }
echo "all passed"
