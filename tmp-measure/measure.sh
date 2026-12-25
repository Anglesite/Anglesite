#!/bin/bash
# Usage: measure.sh <variant> <derived-data>
set -uxo pipefail
variant=$1; dd=$2
appex=$(find "$dd/Build/Products/Release" -maxdepth 1 -name AnglesiteShareExtension.appex)
out="$RUNNER_TEMP/m"; rm -rf "$out"; mkdir -p "$out"; cp -R "$appex" "$out/"
appex="$out/AnglesiteShareExtension.appex"; bin="$appex/Contents/MacOS/AnglesiteShareExtension"
sz() { stat -f %z "$1"; }
echo "archs: $(lipo -archs "$bin")"
linked=$(sz "$bin")
xcrun strip -S -T -x "$bin" 2>&1 | tail -3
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
map=$(find "$dd" -name "*LinkMap*" | grep AnglesiteShareExtension | grep -v ShareExtensionCore | head -1); find "$dd" -name "*LinkMap*" | head
echo "map: $map"
python3 tmp-measure/linkmap.py "$variant" "$map"
