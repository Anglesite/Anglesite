#!/usr/bin/env bash
#
# Checks that a site made with an older template still builds after this app updates it (#2642).
#
# At each open the app replaces an existing site's scripts/, src/lib/ and worker/ and its packages
# with the template's, but the site keeps the rest as it was made: its pages, its config files and
# its npm scripts. On an EmDash site it also replaces the overlay's own pages, but not the layouts
# that they use. This is the one check that all of it still fits. It has two parts, because the
# update is Swift and the build is Node:
#
#   check-older-sites.sh make <dir>    Writes the files of a new site from each commit in COMMITS to
#                                      <dir>/<site>/files. OlderSitesUpdateTests, run with
#                                      ANGLESITE_OLDER_SITES=<dir>, then makes a site package of
#                                      each and opens it with the app's own code.
#   check-older-sites.sh build <dir>   Installs, builds and bundles each updated site.
#
# A <site> is the date of its template, and "emdash-" before the date makes it an EmDash site.
#
# When a template change breaks an older site, change the site at open (ExistingSiteMigration), or for
# an EmDash page, make the page work with an older layout. Don't remove a commit from the list: owners
# have such sites.

set -euo pipefail

# One commit for each large step in what a site's own files expect of the app's.
COMMITS=(
    2026-07-26:c87e110388ff39451a7c6429df999924fc9c99a3 # before utm-codes.json and the experiment and MCP files
    2026-09-14:e69b743e4f96a8245e529c51234dfcdb63726d41 # before the EmDash overlay
    2026-10-31:642c82de89aa2f206654d0fe6d4e08be3539ba65 # before worker/ had its own tsconfig.json
    emdash-2026-09-30:6b3415ebbf8aebe21e35e63b7e1898a97bcc23ba # the first EmDash overlay
    emdash-2026-12-21:6dcfb2d6c862fa8865b84b18ef1d808d27781224 # before BaseLayout took modifiedTime (#2768)
)

usage() { echo "usage: check-older-sites.sh make|build <dir>" >&2; exit 64; }
[[ $# -eq 2 ]] || usage
mkdir -p "$2"
DIR=$(cd "$2" && pwd)
cd "$(dirname "$0")/.."
SELF=$PWD/scripts/check-older-sites.sh

make_sites() {
    local entry site commit files entry_file collection
    for entry in "${COMMITS[@]}"; do
        site=${entry%%:*} commit=${entry#*:} files="$DIR/${entry%%:*}/files"
        # CI checks out one commit only.
        git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch -q --depth=1 origin "$commit"
        mkdir -p "$files"
        git archive --format=tar "$commit:Resources/Template" | tar -x -C "$files"
        # What scaffold.sh leaves out of a new site.
        [[ $site != emdash-* ]] || mv "$files/emdash" "$DIR/$site/overlay"
        rm -rf "$files"/{packs,emdash,integrations}
        rm -f "$files"/scripts/{scaffold.sh,themes.ts,themes.json,check-pack.ts,build-packs.sh} "$files"/scripts/*.test.ts
        printf 'ANGLESITE_VERSION=0.1.0\n' > "$files/.site-config"
        if [[ $site == emdash-* ]]; then
            # What SiteScaffolder does for an EmDash site (EmDashScaffold): no starter entries, and
            # the overlay on top.
            for collection in "$files"/src/content/*/; do
                find "$collection" -mindepth 1 -delete
                : > "$collection/.gitkeep"
            done
            mv "$files/astro.config.ts" "$files/astro.anglesite.config.ts"
            rm "$DIR/$site/overlay/README.md"
            cp -R "$DIR/$site/overlay/." "$files/"
            rm -rf "$DIR/$site/overlay"
            echo "made $site from ${commit:0:8}"
            continue
        fi
        # #2741, #2766: an entry of each type with the settings that the site's own
        # src/content.config.ts can refuse until the update.
        for entry_file in "$files"/src/content/*/*.md; do
            awk '{ print } NR == 1 { print "typography: false\nlang: de" }' "$entry_file" > "${entry_file%.md}-as-written.md"
        done
        # Events, reviews and announcements had no drafts then.
        for collection in events reviews announcements; do
            for entry_file in "$files/src/content/$collection"/*-as-written.md; do
                [[ -f $entry_file ]] || continue
                awk '{ print } NR == 1 { print "draft: true" }' "$entry_file" > "${entry_file%-as-written.md}-draft.md"
            done
        done
        echo "made $site from ${commit:0:8}"
    done
}

build_site() {
    cd "$1/Site.anglesite/Source"
    if [[ -f package-lock.json ]]; then npm ci --no-audit --no-fund; else npm install --no-audit --no-fund; fi
    if [[ $(basename "$1") == emdash-* ]]; then
        # A publish stages this file for the build (#2081), which makes the Worker too.
        cp "$(dirname "$SELF")/../Tests/AnglesiteCorePortableTests/Fixtures/EmDash/composed-cloudflare.config.ts" cloudflare.config.ts
        npm run build
        return
    fi
    npm run build
    # The drafts from `make` must not be in what visitors get.
    local drafts
    drafts=$(find dist -path '*-draft*')
    if [[ -n $drafts ]]; then
        echo "A published site has drafts: $drafts" >&2
        return 1
    fi
    # The Worker as a publish bundles it, with every social endpoint on.
    "$(dirname "$SELF")/check-static-worker.sh" "$PWD"
}

build_sites() {
    local entry site failed=()
    for entry in "${COMMITS[@]}"; do
        site=${entry%%:*}
        echo "::group::Site of $site"
        # A process of its own, because `set -e` does nothing in a condition.
        "$SELF" build-one "$DIR/$site" || failed+=("$site")
        echo "::endgroup::"
    done
    if [[ ${#failed[@]} -gt 0 ]]; then
        echo "::error::The site of ${failed[*]} doesn't build after this app updates it. See docs/ci-troubleshooting.md, older-sites."
        exit 1
    fi
    echo "✓ every older site builds after its update."
}

case "$1" in
    make) make_sites ;;
    build) build_sites ;;
    build-one) build_site "$DIR" ;;
    *) usage ;;
esac
