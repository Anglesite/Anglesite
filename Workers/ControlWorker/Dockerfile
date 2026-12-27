# syntax=docker/dockerfile:1
#
# The container of the ControlWorker: Anglesite's dev-server image (container/Dockerfile in
# https://github.com/Anglesite/Anglesite) plus the two servers of in-guest/. `cf deploy` builds it
# and pushes it to the registry of the Cloudflare account that it deploys to.
#
# This folder is deployable by itself, so nothing here may COPY from outside of it.

# Pinned by scripts/pin-cloudflare-canonical-image.sh.
ARG CANONICAL_IMAGE=ghcr.io/anglesite/anglesite-devserver@sha256:5c44df7b388643a2faefd019c031a23e805bb27061fa21ce22a8a31a5b1c381f
FROM ${CANONICAL_IMAGE}

# Node runs these TypeScript files as they are: they only use syntax that it can strip.
COPY in-guest/ /opt/anglesite/in-guest/

# src/sandbox.ts starts everything else.
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["sleep", "infinity"]
