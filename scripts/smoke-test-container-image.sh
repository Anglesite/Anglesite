#!/usr/bin/env bash
#
# Runs a site from this checkout's template in a dev-server image, the way the Linux app does
# (PodmanContainerControl), and fails unless the image serves it. The image is built for one
# platform, so run this on a computer with that processor. publish-container-image.yml runs it on
# each platform's image before it pushes one (#1291).
#
# Checks that:
#   * the site starts with the image's own packages ("zero install", no download),
#   * the preview serves a page,
#   * the edit service (MCP) lists its tools.
#
# Usage: scripts/smoke-test-container-image.sh <image>   (needs docker, git and curl)

set -euo pipefail

IMAGE="${1:?usage: $0 <image>}"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d)
NAME="anglesite-smoke-$$"
cleanup() {
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    rm -rf "$WORK"
}
trap cleanup EXIT

fail() {
    echo "FAILED: $1" >&2
    for log in astro mcp; do
        echo "--- $log" >&2
        docker exec "$NAME" cat "/tmp/$log.log" >&2 || true
    done
    exit 1
}

# wait_for <what> <command…>: tries once a second for two minutes.
wait_for() {
    local what="$1"
    shift
    for _ in $(seq 120); do
        if "$@"; then
            echo "ok   $what"
            return
        fi
        sleep 1
    done
    fail "$what"
}

# Only tracked files: a developer's own node_modules would skip the image's packages.
mkdir "$WORK/site"
git -C "$ROOT" archive HEAD:Resources/Template | tar -x -C "$WORK/site"
git -C "$WORK/site" init -q
git -C "$WORK/site" add -A
git -C "$WORK/site" -c user.name=Test -c user.email=test@example.com commit -q -m initial
chmod -R a+rX "$WORK"

docker run -d --rm --pull=never --name "$NAME" -v "$WORK/site:/mnt/site:ro" \
    -p 127.0.0.1::4321 -p 127.0.0.1::4399 --entrypoint sleep "$IMAGE" infinity >/dev/null
docker exec "$NAME" git config --global --add safe.directory '*'
docker exec "$NAME" git clone -q /mnt/site /workspace/site

# The same two commands as PodmanContainerControl.defaultAstroCommand and defaultMCPCommand.
docker exec -d "$NAME" sh -lc '{ /usr/local/bin/anglesite-hydrate /workspace/site && cd /workspace/site && npx astro dev --port 4321 --host 0.0.0.0; } >/tmp/astro.log 2>&1'
docker exec -d "$NAME" sh -lc 'ANGLESITE_MCP_TRANSPORT=http ANGLESITE_MCP_HOST=0.0.0.0 ANGLESITE_MCP_PORT=4399 ANGLESITE_PROJECT_ROOT=/workspace/site node /usr/local/lib/anglesite-mcp/server/index.mjs >/tmp/mcp.log 2>&1'

PREVIEW="http://$(docker port "$NAME" 4321/tcp | head -n1)/"
MCP="http://$(docker port "$NAME" 4399/tcp | head -n1)/mcp"

preview_serves() { curl -fsS --max-time 20 "$PREVIEW" 2>/dev/null | grep -q '<html'; }
mcp_lists_tools() {
    curl -fsS --max-time 20 -X POST "$MCP" \
        -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
        -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}' 2>/dev/null \
        | grep -q '"inputSchema"'
}

wait_for "the preview serves a page" preview_serves
docker exec "$NAME" grep -q 'zero install' /tmp/astro.log || fail "the site starts with the image's own packages"
echo "ok   the site starts with the image's own packages"
wait_for "the edit service lists its tools" mcp_lists_tools
echo "$IMAGE works on $(docker image inspect --format '{{.Os}}/{{.Architecture}}' "$IMAGE")"
