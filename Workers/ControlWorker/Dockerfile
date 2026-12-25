# syntax=docker/dockerfile:1
#
# The container of the ControlWorker: Anglesite's dev-server image (container/Dockerfile in
# https://github.com/Anglesite/Anglesite) plus the two servers of in-guest/. `cf deploy` builds it
# and pushes it to the registry of the Cloudflare account that it deploys to.
#
# This folder is deployable by itself, so nothing here may COPY from outside of it.

# Pinned by scripts/pin-cloudflare-canonical-image.sh.
ARG CANONICAL_IMAGE=ghcr.io/anglesite/anglesite-devserver@sha256:136b6e8bbd74cfb426cccc10d49ddb24cd18f5e6a6acc97f40ef8da16095c24f
FROM ${CANONICAL_IMAGE}

# Node runs these TypeScript files as they are: they only use syntax that it can strip.
COPY in-guest/ /opt/anglesite/in-guest/

# src/sandbox.ts starts everything else.
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["sleep", "infinity"]
