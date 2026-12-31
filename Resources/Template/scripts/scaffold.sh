#!/usr/bin/env zsh
#
# Scaffold a new Anglesite site by copying the template into the target directory.
#
# Usage: scaffold.sh [--yes] <target-dir>
#
# --yes  Skip interactive confirmation (used by the app's SiteScaffolder).

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${(%):-%x}")" && pwd)
TEMPLATE_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)

YES=false
TARGET=""

for arg in "$@"; do
    case "$arg" in
        --yes) YES=true ;;
        *) TARGET="$arg" ;;
    esac
done

if [[ -z "$TARGET" ]]; then
    echo "Usage: scaffold.sh [--yes] <target-dir>" >&2
    exit 1
fi

if [[ "$YES" != true ]]; then
    echo "Will scaffold a new Anglesite site in: $TARGET"
    echo -n "Continue? [y/N] "
    read -r reply
    [[ "$reply" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 1; }
fi

mkdir -p "$TARGET"

# Copy the template tree, excluding scaffold infrastructure, dev-only files, the EmDash
# overlay (emdash/, which the app applies only to an EmDash site — #2050), and
# gitignored build and test output (dist/, .astro/, .cloudflare/, reports/, coverage/ — see
# ../.gitignore).
# A new site must never inherit the template's stale build artifacts, and in
# `swift test` the render-smoke suites build into and `rm -rf` Resources/Template/dist/
# concurrently — rsync walking into a directory being deleted fails with exit 23 (#1955).
#
# The `/src/pages/` and `/src/content/` lines keep a new site small: home, About, the blog with one
# post, and the IndieWeb page. The template keeps the other pages, and the app copies one from
# here when the site has content for it (`SitePageSets` in AnglesiteCore, whose list must match
# this one; `SitePageSetsTests` compares them).
#
# `looks/`, `public/fonts/` and `public/images/theme/` hold each theme's style file, fonts and
# pictures. The app copies those of the site's own theme (`ThemeFiles` in AnglesiteCore).
rsync -a \
    --exclude='scripts/scaffold.sh' \
    --exclude='scripts/themes.ts' \
    --exclude='scripts/themes.json' \
    --exclude='packs/' \
    --exclude='/looks/' \
    --exclude='/public/fonts/' \
    --exclude='/public/images/theme/' \
    --exclude='emdash/' \
    --exclude='scripts/check-pack.ts' \
    --exclude='scripts/build-packs.sh' \
    --exclude='scripts/*.test.ts' \
    --exclude='integrations/' \
    --exclude='node_modules/' \
    --exclude='dist/' \
    --exclude='.astro/' \
    --exclude='.cloudflare/' \
    --exclude='reports/' \
    --exclude='coverage/' \
    --exclude='.DS_Store' \
    --exclude='/src/pages/albums/' \
    --exclude='/src/pages/articles/' \
    --exclude='/src/pages/blogroll/' \
    --exclude='/src/pages/bookmarks/' \
    --exclude='/src/pages/checkins/' \
    --exclude='/src/pages/community/' \
    --exclude='/src/pages/events/' \
    --exclude='/src/pages/items/index.astro' \
    --exclude='/src/pages/likes/' \
    --exclude='/src/pages/notes/' \
    --exclude='/src/pages/photos/' \
    --exclude='/src/pages/replies/' \
    --exclude='/src/pages/reposts/' \
    --exclude='/src/pages/rsvps/' \
    --exclude='/src/pages/tags/' \
    --exclude='/src/pages/timeline/' \
    --exclude='/src/pages/blogroll.opml.ts' \
    --exclude='/src/pages/resume.astro' \
    --exclude='/src/pages/search.astro' \
    --exclude='/src/content/*/hello-*.md' \
    "$TEMPLATE_ROOT/" "$TARGET/"

# A folder for each collection, so an owner sees where the entries of a type go, also in git.
if [[ -d "$TARGET/src/content" ]]; then
    mkdir -p "$TARGET/src/content/blogroll" "$TARGET/src/content/members"
    for collection in "$TARGET"/src/content/*(/N); do
        [[ -n "$(ls -A "$collection")" ]] || : > "$collection/.gitkeep"
    done
fi

# Stamp the scaffolded site with the Anglesite version and document config keys.
#
# Written with printf (not a heredoc): zsh implements heredocs via a scratch
# file in the process's Darwin temp dir, which can fail to create in some
# sandboxed/subprocess-spawned environments (#501). printf redirection writes
# straight to $TARGET/.site-config with no intermediate temp file.
VERSION="1.0.0"
printf '%s\n' \
    "ANGLESITE_VERSION=$VERSION" \
    "# SITE_URL=https://example.com        — site domain (used in feeds, sitemap, security.txt)" \
    "# SECURITY_CONTACT=security@example.com — RFC 9116 security.txt contact (email or URI)" \
    "# SECURITY_TXT_MODE=generated          — generated|manual|disabled (default: inferred from SECURITY_CONTACT)" \
    "# MTA_STS_MODE=testing                 — disabled|testing|enforce (start with testing)" \
    "# MTA_STS_DOMAIN=example.com           — recipient domain (not necessarily the website host)" \
    "# MTA_STS_MX=mx1.example.com,mx2.example.com — allowed receiving MX hosts (RFC 8461)" \
    "# TLS_RPT_RUA=tls-reports@example.com  — optional RFC 8460 report mailbox" \
    "# HSTS_PRELOAD=true                    — opt-in HSTS preload submission (hard to reverse)" \
    "# SCRIPT_ALLOW=example.com             — additional CSP script-src domains (comma-separated)" \
    "# FRAME_ALLOW=calendar.example.com     — services that an Embed block may show in a frame (comma-separated)" \
    "# PAGE_SETS: the lists and pages that Anglesite added to this site. It adds each one only once." \
    "PAGE_SETS=blog" \
    > "$TARGET/.site-config"

echo "==> Scaffolded Anglesite site in $TARGET"
