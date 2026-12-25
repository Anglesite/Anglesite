#!/bin/bash
# Usage: measure.sh <variant> <derived-data>
set -euo pipefail
variant=$1; dd=$2
appex=$(find "$dd/Build/Products/Release" -maxdepth 1 -name AnglesiteShareExtension.appex)
out="$RUNNER_TEMP/m"; rm -rf "$out"; mkdir -p "$out"; cp -R "$appex" "$out/"
appex="$out/AnglesiteShareExtension.appex"; bin="$appex/Contents/MacOS/AnglesiteShareExtension"
sz() { stat -f %z "$1"; }
echo "archs: $(lipo -archs "$bin")"
linked=$(sz "$bin")
xcrun strip -T "$bin"
codesign --force -s - "$appex"
stripped=$(sz "$bin")
bundle=$(find "$appex" -type f -print0 | xargs -0 stat -f %z | awk '{s+=$1} END {print s}')
ditto -c -k --keepParent "$appex" "$out/a.zip"; zip=$(sz "$out/a.zip")
aa archive -a lzfse -d "$appex" -o "$out/a.aar"; aar=$(sz "$out/a.aar")
echo "::notice title=size $variant::linked=$linked stripped=$stripped bundle=$bundle zip=$zip lzfse=$aar"
seg=$(size -m "$bin" | awk '/^Segment/{printf "%s%s ", $2, $3}')
echo "::notice title=segments $variant::$seg"
echo "--- files"; find "$appex" -type f -exec stat -f '%z %N' {} \; | sed "s|$out/||" | sort -rn
echo "--- dylibs"; otool -L "$bin"
map=$(find "$dd/Build/Intermediates.noindex" -name '*LinkMap*AnglesiteShareExtension*' -o -name 'AnglesiteShareExtension-LinkMap*' | head -1)
echo "map: $map"
python3 tmp-measure/linkmap.py "$variant" "$map"
