#!/usr/bin/env bash
# Bundles a built static site's Worker with the site's own `cf`, as a publish does (#2081), with
# every social endpoint on. It checks that `cf` accepts the result and that the files it would
# upload are the ones in dist/, which the pre-deploy check scans. Nothing is uploaded, and no
# Cloudflare account is needed.
#
#   check-static-worker.sh <site>   <site> has its packages installed and dist/ built.
#
# Tests/AnglesiteCorePortableTests/Fixtures/StaticSite/ holds what the app stages into the site;
# StaticSiteCloudflareConfigTests and StaticSiteDeployTests check that it is what the app writes.
set -euo pipefail

[[ $# -eq 1 ]] || { echo "usage: check-static-worker.sh <site>" >&2; exit 64; }
FIXTURE=$(cd "$(dirname "$0")/.." && pwd)/Tests/AnglesiteCorePortableTests/Fixtures/StaticSite
SITE=$(cd "$1" && pwd)
PROJECT=$SITE/.cloudflare/worker
CF=$SITE/node_modules/.bin/cf

trap 'rm -rf "$PROJECT"' EXIT
rm -rf "$PROJECT"
mkdir -p "$PROJECT"
cp "$FIXTURE"/{package.json,vite.config.ts} "$PROJECT/"
cp "$FIXTURE/worker-cloudflare.config.ts" "$PROJECT/cloudflare.config.ts"
ln -s ../../node_modules "$PROJECT/node_modules"
cd "$PROJECT"

"$CF" build </dev/null
diff -r "$SITE/dist" .cloudflare/output/v1/workers/default/assets
"$CF" deploy --prebuilt --no-provision --dry-run </dev/null

# A site whose Worker replaced one with other Durable Object classes, which stay declared (#2685).
rm -rf .cloudflare
cp "$FIXTURE/kept-classes.ts" .
sed -e 's|entrypoint: ".*"|entrypoint: "./kept-classes.ts"|' \
    -e 's|^    exports: {$|& RemoteStorageObject: exports.durableObject({ storage: "sqlite" }), WebAuthnObject: exports.durableObject({ storage: "sqlite" }),|' \
    "$FIXTURE/worker-cloudflare.config.ts" > cloudflare.config.ts
"$CF" build </dev/null
grep -Eq '^export \{.*ActivityPubObject.*RemoteStorageObject.*WebAuthnObject' .cloudflare/output/v1/workers/default/bundle/index.js
"$CF" deploy --prebuilt --no-provision --dry-run </dev/null

# A site with only files, which has no Worker to bundle.
rm -rf .cloudflare package.json vite.config.ts kept-classes.ts
cat > cloudflare.config.ts <<'TS'
import { defineConfig } from "cf/config";

export default defineConfig({ worker: { name: "anglesite-check", compatibilityDate: "2026-07-15" } });
TS
"$CF" deploy ../../dist --no-provision --dry-run </dev/null
echo "✓ cf bundles the site's Worker and would upload dist/ as built."
