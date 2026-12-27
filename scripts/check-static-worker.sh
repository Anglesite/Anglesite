#!/usr/bin/env bash
# Bundles a built static site's Worker with the site's own `cf` and deploys it with the app's, as a
# publish does (#2081), with every social endpoint on. It checks that `cf` accepts the result, that
# the files it would upload are the ones in dist/, which the pre-deploy check scans, and that the
# app's `cf` works without the site's. Nothing is uploaded, and no Cloudflare account is needed.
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
AWAY=

cleanup() {
    if [[ -n $AWAY ]]; then mv "$AWAY" "$SITE/node_modules/cf"; fi
    rm -rf "$PROJECT" "$WORK"
}
trap cleanup EXIT
WORK=$(mktemp -d)

# The app's own `cf`, taken as a publish takes it, from what the container image holds. Here the
# site's packages stand in for the image's, by the lockfile that npm keeps with them.
export ANGLESITE_HOME=$WORK/home CF_DELEGATION=1
mkdir -p "$ANGLESITE_HOME/baked"
cp "$SITE/node_modules/.package-lock.json" "$ANGLESITE_HOME/baked/package-lock.json"
tar -cf "$ANGLESITE_HOME/baked-node-modules.tar" -C "$SITE" node_modules
# shellcheck source=/dev/null
. "$FIXTURE/prepare-tool.sh"
rm "$ANGLESITE_HOME/baked-node-modules.tar"

# Deploys with that `cf`, while the site's own is out of reach.
app_cf() {
    AWAY=$SITE/node_modules/.cf-away
    mv "$SITE/node_modules/cf" "$AWAY"
    "$cf" "$@" --dry-run </dev/null
    mv "$AWAY" "$SITE/node_modules/cf"
    AWAY=
}

# A deploy of what `cf build` left, in a directory with nothing else.
deploy_prebuilt() {
    rm -rf "$WORK/publish"
    mkdir -p "$WORK/publish/.cloudflare"
    cp -R .cloudflare/output "$WORK/publish/.cloudflare/output"
    # Not in a subshell: `cleanup` puts the site's `cf` back after a failure, and has to see AWAY.
    pushd "$WORK/publish" >/dev/null
    app_cf deploy --prebuilt --no-provision
    popd >/dev/null
}

rm -rf "$PROJECT"
mkdir -p "$PROJECT"
cp "$FIXTURE"/{package.json,vite.config.ts} "$PROJECT/"
cp "$FIXTURE/worker-cloudflare.config.ts" "$PROJECT/cloudflare.config.ts"
ln -s ../../node_modules "$PROJECT/node_modules"
cd "$PROJECT"

node_modules/.bin/cf build </dev/null
diff -r "$SITE/dist" .cloudflare/output/v1/workers/default/assets
deploy_prebuilt

# A site whose Worker replaced one with other Durable Object classes, which stay declared (#2685).
rm -rf .cloudflare
cp "$FIXTURE/kept-classes.ts" .
sed -e 's|entrypoint: ".*"|entrypoint: "./kept-classes.ts"|' \
    -e 's|^    exports: {$|& RemoteStorageObject: exports.durableObject({ storage: "sqlite" }), WebAuthnObject: exports.durableObject({ storage: "sqlite" }),|' \
    "$FIXTURE/worker-cloudflare.config.ts" > cloudflare.config.ts
node_modules/.bin/cf build </dev/null
grep -Eq '^export \{.*ActivityPubObject.*RemoteStorageObject.*WebAuthnObject' .cloudflare/output/v1/workers/default/bundle/index.js
deploy_prebuilt

# A site with only files, which has no Worker to bundle.
rm -rf .cloudflare package.json vite.config.ts kept-classes.ts
cat > cloudflare.config.ts <<'TS'
import { defineConfig } from "cf/config";

export default defineConfig({ worker: { name: "anglesite-check", compatibilityDate: "2026-07-15" } });
TS
ln -sfn "$tool/node_modules" node_modules
app_cf deploy ../../dist --no-provision
echo "✓ cf bundles the site's Worker and would upload dist/ as built."
