# Cloudflare Sandbox Image Pipeline

This lowercase `container/` directory is **not** the active macOS runtime image
source.

The active Apple Containerization image lives in
[`../Containers/anglesite-dev/`](../Containers/anglesite-dev/) and is vendored
into the app bundle by [`../scripts/vendor-container-image.sh`](../scripts/vendor-container-image.sh).
Docker/buildx is used there only to manufacture an OCI root filesystem; macOS
runtime execution is Apple's Containerization framework, not Docker.

For the full build → vendor → verify loop (including the kernel/initfs lock
bump and which builder script applies to which runtime), see
[`docs/container-image-vendoring.md`](../docs/container-image-vendoring.md).

This directory builds the one image Anglesite publishes. Two things run it: the
Cloudflare Sandbox / remote runtime (issue [#62](https://github.com/Anglesite/Anglesite/issues/62),
through the wrapper [`Dockerfile.cloudflare`](Dockerfile.cloudflare)) and the packaged
Linux app, which downloads it the first time it starts a preview
([#1291](https://github.com/Anglesite/Anglesite/issues/1291)). It is not the source of
`Resources/container-image/`.

Original design intent: one behavior-defining OCI image, with substrate-specific
packaging where needed. The Astro dev server and the MCP sidecar run
inside the Linux container so the dev server behaves consistently:

| Substrate | Current source |
|---|---|
| **Apple Containerization** (local macOS) | `../Containers/anglesite-dev/`, vendored into the app bundle |
| **Cloudflare Sandbox** (remote / iOS) | this directory, extended via [`Dockerfile.cloudflare`](Dockerfile.cloudflare) |
| **Podman** (packaged Linux app) | this directory, downloaded by digest (`LinuxDevImagePin.swift`) |
| **Podman** (Linux developer build) | `../Containers/anglesite-dev/`, built by `../scripts/build-podman-image.sh` |

This realizes the [design doc](../docs/specs/2026-05-30-cloudflare-sandbox-dev-server-design.md) §0 ("platform-split, one container image") and answers follow-up **Q-D** (image distribution).

## What's in the image

- **Node**, pinned to [`scripts/node-version.txt`](../scripts/node-version.txt) (passed as `NODE_VERSION` at build).
- **`git`** — Git is the source of truth (design §3.1 option A); the container clones the site on start, edits commit/push. No host-share, no embedded Node.
- **The Astro / site toolchain**, pre-installed from the app template's lockfile (`@opt/anglesite/baked`).
- **The MCP sidecar runtime** — `server/*.mjs` plus its production deps, baked at `/opt/anglesite/mcp-sidecar` (`ANGLESITE_MCP_ENTRY`).
- **`tini`** as PID 1 for signal/zombie reaping.

A local build defaults to **`linux/arm64`**. `--push` defaults to **both
`linux/amd64` and `linux/arm64`**, because Cloudflare Sandbox is amd64-only and
Linux desktops are either.

## Pre-baked dependencies (skip `npm ci` on cold start)

Design decision **#5b**: cold starts must not pay for `npm ci`. At build time the template's full dependency closure is installed once, which:

1. **warms the npm cache** (`/opt/anglesite/npm-cache`) for any cloned site, and
2. keeps the resolved **`node_modules`** at `/opt/anglesite/baked`.

On start, [`hydrate.sh`](hydrate.sh) installs the cloned site's deps the fastest way available:

- lockfile **identical** to the baked template → hardlink the baked `node_modules` (**zero install** — the common case for template-derived sites);
- otherwise → `npm ci --prefer-offline` against the warm cache.

## Build

```sh
# Build + load the Cloudflare/shared image locally. This is not the app-bundled
# macOS image; use ../scripts/vendor-container-image.sh for that.
scripts/build-container-image.sh

# Build + push to the registry by digest, and print the digest to pin.
scripts/build-container-image.sh --push
```

Env overrides: `IMAGE_REPO` (default `ghcr.io/anglesite/anglesite-devserver`), `IMAGE_TAG` (default `dev`), and `ANGLESITE_SIDECAR_SRC` (default `../anglesite-skills`; `ANGLESITE_PLUGIN_SRC` remains a compatibility alias).

The script stages a clean build context (MCP sidecar + template manifests + helper scripts), so the `Dockerfile` is **not** buildable on its own — build through the script.

## Runtime contract

The default `ENTRYPOINT` ([`entrypoint.sh`](entrypoint.sh)) hydrates then execs the CMD; substrates may override either:

| Variable | Purpose |
|---|---|
| `ANGLESITE_GIT_URL` | repo to clone into `$SITE_DIR` when it's empty |
| `ANGLESITE_GIT_REF` | branch/tag/sha to check out after clone |
| `SITE_DIR` | working tree (default `/workspace`) |
| `PORT` | Astro dev port (default `4321`) |
| `ANGLESITE_MCP_ENTRY` | path to the baked MCP server entry |

The default CMD ([`start-dev-server.sh`](start-dev-server.sh)) runs `astro dev` bound to `0.0.0.0`. The network-reachable MCP server starts here once the sidecar grows an HTTP/SSE transport and the remote runtime wires its matching HTTP transport; until then the MCP runtime is baked in and started over stdio by the runtime layer.

## Distribution decision (Q-D)

**Build and push by digest for the Cloudflare remote path.**

- The Cloudflare/shared image is pushed to a registry (default GHCR). For reproducibility, pin the **base image by digest** and consume the **resulting image by digest** — not by floating tag.
- **Apple Containerization** no longer consumes this lowercase path in the app. It uses the vendored OCI layout produced from `../Containers/anglesite-dev/`.
- **Cloudflare Sandbox** can't run the base image entirely unmodified: the Sandbox SDK needs its standalone init binary in the image. [`Dockerfile.cloudflare`](Dockerfile.cloudflare) `FROM`s the base image (by digest) and adds **only** that binary. Cloudflare builds/pushes this thin wrapper to its own registry at `cf deploy`; the exact init source pin is finalized by the Cloudflare spike (#61).

This keeps the *behavior-defining* layers (Node, git, Astro toolchain, MCP sidecar, baked deps) reusable for the remote substrate while keeping the active macOS image source unambiguous.

### Pinning the digest

`Dockerfile.cloudflare`'s `ARG CANONICAL_IMAGE` default starts out on a floating
tag (`ghcr.io/anglesite/anglesite-devserver:dev`), and the Linux app starts out with
no pin at all. To pin both by digest (#1644, #1291):

```sh
# 1. Build and push the canonical image; this also writes the resulting
#    "repo@sha256:..." reference to container/CANONICAL_IMAGE_DIGEST.
scripts/build-container-image.sh --push

# 2. Rewrite Dockerfile.cloudflare's ARG CANONICAL_IMAGE and LinuxDevImagePin.swift
#    from that file.
scripts/pin-cloudflare-canonical-image.sh
```

Review the diff to all three files and commit them together. This is a manual,
two-step flow on purpose — it isn't run automatically in CI or on every
canonical-image rebuild (see #1644's non-goals); re-run it when the pin
drifts enough to matter.

### One digest per app release

Each release of the Linux app runs exactly one image: the digest compiled into it
from `LinuxDevImagePin.swift` (owner decision, 2026-12-22, #1291). There is no
"latest" for the app to follow, so an image can't change under a released app, and
a new image reaches people only with a new release. To prepare a Linux release:

1. On GitHub, start the **Publish container image** workflow on `main` (Actions ▸ Publish
   container image ▸ Run workflow). It builds each platform on its own kind of processor,
   runs a template site in it (`scripts/smoke-test-container-image.sh`), and only then
   pushes. Its summary shows the commands that pin the new digest. Run them and commit the
   result. The two steps above do the same from a computer with Docker, but without the
   test. For those, set `ANGLESITE_SIDECAR_SRC` to the sidecar release that this app
   version ships with.
2. Run `scripts/pin-cloudflare-canonical-image.sh --verify-public`. It fails unless
   anyone can download the pinned image, for both amd64 and arm64. A new GitHub
   package starts out **private**: after the very first push, make it public in the
   package's settings.
3. On a Linux computer with podman, run the real image once:
   `ANGLESITE_PODMAN_PINNED_IMAGE_TEST=1 swift test --filter pinnedImageServesATemplateSite`.

Never delete a pushed version that a release pins, because that release's new users
could no longer start a preview. Each push gets its own `app-<commit>-<time>` tag. The
workflow also tags the two platform images inside it, `build-<run>-<arch>`; keep those
too, because the pinned digest points to them. After a push from a computer they have no
tag, so never clean up untagged versions of this package. An update downloads the new image
and leaves the old one in the owner's podman storage.
