#!/bin/bash
#
# Exercises check_vminit_layout() in check-container-resources.sh (#2445): the build-time guard
# must accept both initfs layout shapes vendor-container-kernel.sh accepts — index.json naming
# the pinned arm64 manifest directly, and container CLI >= 1.1's nested layout (index.json ->
# multi-arch index blob -> manifest) — and still reject a layout that reaches neither, or a
# nested layout whose index blob doesn't hash to the pinned index digest.
#
# Also exercises check_image_source(): the image must carry the source label that its
# vendor-manifest.json claims, so an old image under a new version stamp is caught.
#
# Runs the whole script against fixture layouts via the ANGLESITE_CONTAINER_* overrides and
# asserts only on the line of the check under test, so the other checks' warnings don't matter.
#
# Runs in CI's linux-build-test lane (ci.yml). The swift:6.3.3-noble image has no jq, so `jq` is
# stubbed on PATH: it answers the two `.vminit.*` lock paths from the fixture digests and "null"
# for everything else (so the kernel digest check is skipped). Reproduce the CI userland with
# `podman run --rm -v "$PWD:/work:ro" -w /work swift:6.3.3-noble bash scripts/check-container-resources.test.sh`.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="$SCRIPT_DIR/check-container-resources.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi
}

# Fixture digests. The manifest digest is just a fixed hex string: the guard only searches for it.
manifest_hex="976264a8b126bb4cb16bdbcf60d8f9c1b20a18ed6b232be8c75236a3a2be721f"
index_blob_content="{\"manifests\":[{\"digest\":\"sha256:$manifest_hex\",\"platform\":{\"architecture\":\"arm64\"}}]}"
printf '%s' "$index_blob_content" > "$tmp/index-blob"
index_hex="$(sha256 "$tmp/index-blob")"

mkdir -p "$tmp/bin"
cat > "$tmp/bin/jq" <<EOF
#!/bin/bash
case "\$2" in
  *.vminit.arm64_manifest_digest*) echo "sha256:$manifest_hex" ;;
  *.vminit.index_digest*) echo "sha256:$index_hex" ;;
  *) echo "null" ;;
esac
EOF
chmod +x "$tmp/bin/jq"

# Image + kernel fixtures only need to exist; their own warnings are ignored below.
mkdir -p "$tmp/image"
echo '{}' > "$tmp/image/index.json"
echo 'kernel' > "$tmp/vmlinux"

overall_status=0

# $1 case name, $2 initfs layout dir, $3 "accept" or "reject".
run_case() {
  local name="$1" layout="$2" want="$3"
  local out got status=0
  out="$(PATH="$tmp/bin:$PATH" \
    ANGLESITE_CONTAINER_IMAGE="$tmp/image" \
    ANGLESITE_CONTAINER_KERNEL="$tmp/vmlinux" \
    ANGLESITE_CONTAINER_INITFS="$layout" \
    CONFIGURATION=Debug \
    bash "$TARGET" 2>&1)" || status=$?
  # A Debug run always exits 0, so a non-zero status means the script died before it finished.
  # Count that as its own failure: without this, "no vminit line" would read as an accept.
  if [ "$status" -ne 0 ]; then
    got="aborted (exit $status)"
  elif grep -q "ANGLESITE_CONTAINER_INITFS layout does not reference" <<<"$out"; then
    got="reject"
  else
    got="accept"
  fi
  if [ "$got" = "$want" ]; then
    echo "PASS [$name]: $got"
  else
    echo "FAIL [$name]: got $got, want $want"
    echo "$out" | sed 's/^/    /'
    overall_status=1
  fi
}

# 1. Flat layout: index.json names the manifest directly.
mkdir -p "$tmp/flat"
echo "{\"manifests\":[{\"digest\":\"sha256:$manifest_hex\"}]}" > "$tmp/flat/index.json"
run_case "flat layout names the manifest" "$tmp/flat" accept

# 2. Nested layout (container CLI >= 1.1): index.json -> index blob -> manifest.
mkdir -p "$tmp/nested/blobs/sha256"
echo "{\"manifests\":[{\"digest\":\"sha256:$index_hex\"}]}" > "$tmp/nested/index.json"
cp "$tmp/index-blob" "$tmp/nested/blobs/sha256/$index_hex"
run_case "nested layout via the pinned index blob" "$tmp/nested" accept

# 3. Nested layout whose index blob is missing.
mkdir -p "$tmp/no-blob"
echo "{\"manifests\":[{\"digest\":\"sha256:$index_hex\"}]}" > "$tmp/no-blob/index.json"
run_case "nested layout with no index blob" "$tmp/no-blob" reject

# 4. Nested layout whose index blob was altered (no longer hashes to the pinned digest).
mkdir -p "$tmp/tampered/blobs/sha256"
echo "{\"manifests\":[{\"digest\":\"sha256:$index_hex\"}]}" > "$tmp/tampered/index.json"
printf '%s ' "$index_blob_content" > "$tmp/tampered/blobs/sha256/$index_hex"
run_case "nested layout with an altered index blob" "$tmp/tampered" reject

# 5. Neither digest anywhere.
mkdir -p "$tmp/other"
echo '{"manifests":[{"digest":"sha256:0000000000000000000000000000000000000000000000000000000000000000"}]}' > "$tmp/other/index.json"
run_case "layout for some other image" "$tmp/other" reject

# --- The image is the one its stamp claims ----------------------------------------------------
# $1 case name, $2 stamped sidecar version, $3 stamped source ("" = no stamp), $4 source label in
# the image, $5 configuration, $6 "accept" or "reject".
run_image_case() {
  local name="$1" version="$2" stamp="$3" actual="$4" configuration="$5" want="$6"
  local dir="$tmp/image-source" out got status=0
  rm -rf "$dir"; mkdir -p "$dir/blobs/sha256"
  echo '{}' > "$dir/index.json"
  printf '{"config":{"Labels":{"io.dwk.anglesite.source":"%s"}}}' "$actual" > "$dir/blobs/sha256/config"
  {
    echo '{'
    [ -z "$stamp" ] || echo "  \"imageSource\": \"$stamp\","
    echo "  \"sidecarVersion\": \"$version\""
    echo '}'
  } > "$dir/vendor-manifest.json"
  out="$(PATH="$tmp/bin:$PATH" \
    ANGLESITE_CONTAINER_IMAGE="$dir" \
    ANGLESITE_CONTAINER_KERNEL="$tmp/vmlinux" \
    ANGLESITE_CONTAINER_INITFS="$tmp/flat" \
    CONFIGURATION="$configuration" \
    bash "$TARGET" 2>&1)" || status=$?
  if grep -q "ANGLESITE_CONTAINER_IMAGE.*imageSource" <<<"$out"; then got="reject"; else got="accept"; fi
  # The fixture has no protocol stamp, so a Release run always fails and a Debug run never does.
  if [ "$configuration" = Debug ] && [ "$status" -ne 0 ]; then got="aborted (exit $status)"; fi
  if [ "$configuration" = Release ] && ! grep -q "^error: ANGLESITE_CONTAINER_IMAGE.*imageSource" <<<"$out"; then
    got="$got without an error line"
  fi
  if [ "$got" = "$want" ]; then
    echo "PASS [$name]: $got"
  else
    echo "FAIL [$name]: got $got, want $want"
    echo "$out" | sed 's/^/    /'
    overall_status=1
  fi
}

run_image_case "image matches its stamp" 1.17.0 1.17.0-aaa 1.17.0-aaa Debug accept
run_image_case "old image under a new stamp" 1.17.0 1.17.0-aaa 1.16.0-bbb Debug reject
run_image_case "old image under a new stamp, Release" 1.17.0 1.17.0-aaa 1.16.0-bbb Release reject
run_image_case "same version from other sources" 1.17.0 1.17.0-aaa 1.17.0-bbb Debug reject
run_image_case "version stamp disagrees with the source stamp" 1.17.0 1.16.0-bbb 1.16.0-bbb Debug reject
run_image_case "vendored before the source stamp existed" 1.17.0 "" 1.17.0-aaa Debug reject

exit "$overall_status"
