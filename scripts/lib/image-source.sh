#!/usr/bin/env bash
# Ties an exported container image to the sources it was built from. vendor-container-image.sh
# labels each image with its source and stamps the same value into vendor-manifest.json;
# check-container-resources.sh compares the two. The stamp alone proves nothing about the image: an
# older image was once exported under a new version stamp, because the container CLI's store held
# two images with nearly the same name. Source this file after artifact-lock.sh (for sha256_of).

IMAGE_SOURCE_LABEL="io.dwk.anglesite.source"

# image_source <sidecar version> <build context> <base image> -> "<version>-<sha256 of the inputs>".
image_source() {
    local version="$1" ctx="$2" base="$3" list f
    list="$(mktemp)"
    echo "$base" > "$list"
    while IFS= read -r f; do
        echo "$(sha256_of "$ctx/$f") $f" >> "$list"
    done < <(cd "$ctx" && find . -type f | LC_ALL=C sort)
    echo "$version-$(sha256_of "$list")"
    rm -f "$list"
}

# True if the OCI layout $1 holds an image labelled with the source $2. The label is in the image's
# config, a small JSON blob, so the large layer blobs are skipped.
layout_has_image_source() {
    local found
    found="$(find "$1/blobs/sha256" -type f -size -256k -exec grep -lF "\"$2\"" {} + 2>/dev/null || true)"
    [[ -n "$found" ]]
}
