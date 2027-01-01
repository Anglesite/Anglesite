# Anglesite (Mac app)

A native macOS app that gives non-technical site owners a visual, edit-in-place experience for their website.

Scaffolding, deploys, and design flows are deterministic Swift; generative features run on Apple Intelligence (on-device Foundation Models). Edits and content operations go through the [Anglesite MCP sidecar](https://github.com/Anglesite/anglesite-skills) (`server/` in the sibling repo), which runs inside the app's container runtime. The former Claude Code dependency — the `claude --print` subprocess and the markdown-skill machinery — is fully retired (epic #459).

## Status

**Pre-release.** The v0 → v1 core is built (Phases 0–9): site plumbing, supervised subprocesses, the WKWebView live preview with the block editor (`JS/wysiwyg-engine`, edits routed through the MCP sidecar), deploy via `cf` (with the mandatory pre-deploy scan), Keychain/`gh` credentials, the per-site chat panel, multi-window, the deploy-readiness health badge, image-drop optimization, and per-edit undo.

In progress (Phase 10, v2 polish):
- **Mac App Store build.** `Anglesite` is the single sandboxed app target (`io.dwk.anglesite`). The old direct-download target has been retired. The host-side embedded Node runtime has been retired (#70); local Apple Containerization is the macOS runtime direction.
- **Apple Help Book** — shipped. 15 hand-authored HTML pages with `hiutil` search index, accessible via Help ▸ Anglesite Help.

Also landed since v1:
- **`SiteRuntime` protocol** (#65) — abstracts the execution substrate so `PreviewModel` is decoupled from how a site runs (in-process subprocess vs. local container vs. Cloudflare).
- **HTTP/Streamable MCP transport** (#64) — `MCPClient` can connect over HTTP in addition to stdio, enabling container-backed runtimes.
- **Containerization** — Apple Containerization is the macOS runtime direction. The active app-bundled image source is `Containers/anglesite-dev/`, exported by `scripts/vendor-container-image.sh` into `Resources/container-image/` and booted by the `AnglesiteContainer` target. Docker/buildx is only used to build that inert OCI root filesystem. The lowercase `container/` directory is the Cloudflare Sandbox / remote-runtime image pipeline for `RemoteSandboxSiteRuntime` and iOS work, not the macOS app image.
- **Xcode 27 migration** (#108) — macOS 27+ deployment target, `@State` macro audit, Swift 6.4 toolchain.
- **macOS 27 platform features** — the first platform wave has shipped: system-wide MCP (#101), Spotlight/App Intents (#102), native chat on Foundation Models (#105), and more.

See [`docs/build-plan.md`](docs/build-plan.md) for the full phased status.

## Documentation

- [Build plan](docs/build-plan.md) — phased implementation roadmap
- [High-level design](https://github.com/Anglesite/anglesite-skills/blob/main/docs/dev/mac-app-design.md) — companion design doc in the sidecar repo

## Requirements

These are the requirements for building the macOS app — the primary development flow. For working on the portable core from a Linux machine, see [Developing on Linux](#developing-on-linux).

On either platform, `scripts/setup-dev-env.sh` checks the prerequisites below, fixes what it safely can (generating the Xcode project, enabling git hooks, the Linux libxml2 shim), and prints instructions for the rest.

- macOS 27+
- Xcode 27+ (Swift 6.4; required for the SwiftUI 27 `@State` macro semantics audited in [`docs/specs/2026-06-10-xcode27-state-macro-audit-notes.md`](docs/specs/2026-06-10-xcode27-state-macro-audit-notes.md))
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) — the `.xcodeproj` is generated from [`project.yml`](project.yml)
- The host-side embedded Node runtime has been retired (#70) — dev-server, build, and deploy commands run in a container runtime instead, so users do not need Node installed.

## Building

```sh
# Clone alongside the sidecar repo
git clone https://github.com/Anglesite/Anglesite.git
cd Anglesite

# One-shot environment check/bootstrap (generates the Xcode project, enables the
# git hooks below, and reports anything missing) — or follow the steps manually:
scripts/setup-dev-env.sh

# Generate the Xcode project
xcodegen generate

# (Recommended) Enable git hooks: auto-regenerate the .xcodeproj after
# `git pull` / branch switches / rebases (keeps Xcode in sync with project.yml
# and Sources/ without manual `xcodegen generate` calls), and auto-restore the
# trailing newline Xcode's String Catalog build phase strips from *.xcstrings.
git config core.hooksPath scripts/git-hooks

# (Optional one-time verification) Confirm project.yml hasn't drifted from the
# source tree — regenerates the .xcodeproj and checks every app target compiles all
# of Sources/AnglesiteApp. CI runs this too, so it's not a required setup step.
scripts/check-xcodeproj-sync.sh

# Build via CLI (ad-hoc signed; no Apple account required). Use scripts/build-app.sh
# instead of a raw `xcodebuild` — it regenerates the project first, so a checkout
# that went stale without tripping the git hooks above never builds a stale one (#123).
scripts/build-app.sh -project Anglesite.xcodeproj -scheme Anglesite -configuration Debug build

# Or open in Xcode (note: `open Anglesite.xcodeproj`, NOT `xed .`)
open Anglesite.xcodeproj
```

There is one app target, ad-hoc-signed in Debug so it builds without an Apple account:

| Scheme | Bundle id | Distribution | Sandbox |
|---|---|---|---|
| `Anglesite` | `io.dwk.anglesite` | Mac App Store | on (App Sandbox) |

> **Don't `xed .`** — this repo contains both a `Package.swift` and an `Anglesite.xcodeproj`. `xed .` opens the package, whose scheme picker only shows `Anglesite-Package` (libraries only, no runnable target). Open the `.xcodeproj` explicitly; the scheme picker should then show `Anglesite`, `AnglesiteCore`, `AnglesiteBridge`, `AnglesiteSiteModel`, `AnglesiteIntents`, and `AnglesiteContainer`, and ⌘R should run the app.

The Debug configuration uses ad-hoc signing so contributors can build and run locally without any Apple Developer enrollment. App Store Release builds require a paid Apple Developer account and a provisioning profile with the app's restricted entitlements; see [`docs/release.md`](docs/release.md).

### Rebuilding with a modified libgit2

Anglesite builds libgit2, including its bundled LibXDiff (LGPL-2.1-or-later), from source through [`Anglesite/SwiftGit2`](https://github.com/Anglesite/SwiftGit2), which carries libgit2 as a git submodule. To rebuild a released version against your own copy:

```sh
# The source of a released version: its tag, or the revision linked from the app's
# Acknowledgments window (Anglesite ▸ Open Source Acknowledgments…).
git clone https://github.com/Anglesite/Anglesite.git && cd Anglesite
git checkout v<version>-<build>

# SwiftGit2 at the revision that version pins (the SwiftGit2 entry in Package.resolved), with
# its libgit2 submodule. Make your changes under libgit2/.
git clone --recurse-submodules https://github.com/Anglesite/SwiftGit2.git ../SwiftGit2
git -C ../SwiftGit2 checkout <SwiftGit2 revision from Package.resolved>
git -C ../SwiftGit2 submodule update --init

# Point Package.swift at your copy: replace the SwiftGit2 entry's
# `.package(url: "https://github.com/Anglesite/SwiftGit2.git", revision: "…")` with
# `.package(path: "../SwiftGit2")`, then build as above.
scripts/build-app.sh -project Anglesite.xcodeproj -scheme Anglesite -configuration Debug build
```

See [`docs/release.md`](docs/release.md#source-availability-2231) for how each release is tied to its tagged source.

## Developing on Linux

The app shell is macOS-only today, but Anglesite is going multi-platform — Linux first — per the [cross-platform port design](docs/superpowers/specs/2026-07-08-cross-platform-swift-port-design.md). On Linux, `Package.swift` exposes only the **portable SwiftPM targets** (currently `AnglesiteSiteModel`; the set grows as the "purity phase" lands seam by seam), and CI runs `swift build && swift test` on Ubuntu to enforce that boundary.

```sh
git clone https://github.com/Anglesite/Anglesite.git
cd Anglesite

# Checks for a Swift 6.3+ toolchain (installable via swiftly: https://www.swift.org/install/linux/),
# creates the libxml2 soname shim if your distro needs it (see below), enables git hooks,
# and runs a smoke build of the portable targets.
scripts/setup-dev-env.sh

swift build   # portable targets only
swift test
```

Notes:

- **Toolchain:** Swift 6.3+ (via [swiftly](https://www.swift.org/install/linux/)). No Xcode, XcodeGen, or Node needed on Linux.
- **libxml2 on newer distros:** distros shipping libxml2 ≥ 2.15 (e.g. Ubuntu 26.04) provide `libxml2.so.16`, but the swift.org toolchain links `libxml2.so.2`. The setup script creates a user-level symlink shim and prints the `LD_LIBRARY_PATH` export to activate it; loader warnings about "no version information" are expected and harmless. (CI is unaffected — the `swift:*` container images ship a matching libxml2.)
- **Working on the port itself:** `ANGLESITE_PORT_WIP=1 swift build --target AnglesiteCore` opts the not-yet-portable core into the manifest so in-flight seam work can be compile-checked locally. Apple-only targets (`AnglesiteBridge`, `AnglesiteIntents`, `AnglesiteContainer`, …) never build off-Darwin.
- **Containers:** `podman` is not needed for the purity phase; it becomes relevant with the Linux MVP's `PodmanSiteRuntime`.

### Claude Code cloud sessions

Claude Code's cloud session containers (claude.ai/code) are Linux and ship no Swift toolchain, so agents there need the same swiftly install as any Linux contributor. Two pieces make that work, and both need a one-time tweak to the repo's cloud **environment settings** on claude.ai/code:

1. **Setup script** (preferred): the setup script runs before the session's repo clone is in place, so it can't invoke `scripts/install-swift-linux.sh` by a repo-relative path (`./scripts/install-swift-linux.sh` fails with "No such file or directory", exit 127) — fetch it from GitHub instead:
   ```sh
   #!/bin/bash
   curl -fsSL https://raw.githubusercontent.com/Anglesite/Anglesite/main/scripts/install-swift-linux.sh | bash || true
   ```
   `raw.githubusercontent.com` is in Claude Code's default Trusted allowlist, so this works even with **Custom** network access as long as "Also include default list of common package managers" stays checked. The trailing `|| true` keeps an intermittent install failure from blocking session startup (see "Script requirements" in [Claude Code's cloud environment docs](https://code.claude.com/docs/en/cloud-environments#setup-scripts)) — the `SessionStart` hook below retries idempotently if the toolchain didn't end up installed. The setup script runs once per environment and its result is cached, so every later session starts with Swift ready instead of re-downloading it.
2. **Network access:** the install also downloads the Swift toolchain itself from swift.org, which is not in the default package-registry allowlist. If the environment restricts network access, allowlist `swift.org`, `www.swift.org`, and `download.swift.org`.

The checked-in `SessionStart` hook ([`.claude/hooks/session-start.sh`](.claude/hooks/session-start.sh)) remains as a per-session fallback: it runs the same install script when no cached toolchain is present (needing the same allowlist), and persists the toolchain's `PATH` and the libxml2-shim `LD_LIBRARY_PATH` into each session via `$CLAUDE_ENV_FILE` — something a setup script can't do.

## Developing on Windows

The portable SwiftPM targets also build and test on Windows. The [`Windows` workflow](.github/workflows/windows.yml) builds and tests these targets on each pull request that changes them; [its runbook](docs/ci-troubleshooting.md) says what a red run means. It does not build the app below.

You need [Swift 6.4+](https://www.swift.org/install/windows/) and [Git for Windows](https://gitforwindows.org) on `PATH`, with `git config --global core.longpaths true`. Some tests that publish a site fail if git changes line ends, so also use `git config --global core.autocrlf false`. Then use `swift build` and `swift test` as on Linux. The app will bring a small git of its own; to use it in a build from source, run `packaging\windows\get-git.ps1 -Output .build\debug`. Tests that start `/bin/sh` need `\bin` and `\usr` on the checkout's drive to point at Git for Windows' `usr\bin` and `usr`.

A build on Windows changes `Package.resolved`, because the MCP SDK has another pin there. Don't commit that change: `git restore Package.resolved` takes it back.

The Windows app is in work ([#569](https://github.com/Anglesite/Anglesite/issues/569)). It opens a site, with its list of pages and its preview, and it can't edit yet. Its controls come from Microsoft's Windows App SDK, and the preview runs in [WSL containers](https://learn.microsoft.com/windows/wsl/). Make the Swift code for the controls one time, get the other parts, and start the app:

```powershell
packaging\windows\WindowsUI\generate.ps1
packaging\windows\install-runtime.ps1
packaging\windows\get-wslc-sdk.ps1
$env:ANGLESITE_WINDOWS_SHELL = '1'
swift build --product anglesite-windows
packaging\windows\add-parts.ps1 -Output .build\debug
.build\debug\anglesite-windows.exe D:\Example.anglesite
```

Without a path, the app shows the sites that were open last. `packaging\windows\make-test-site.ps1` makes a site from the template.

If you have Visual Studio 2026 and not 2022, its C++ library refuses the clang in Swift 6.4. Then add `-Xcxx -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH` to the build command.

### The Windows app in a virtual machine on a Mac

Windows can't run its Linux containers in a virtual machine on a Mac with Apple silicon. So the app has an option for developers: it shows the preview of a site that the Mac serves. It tests only the window. It does not test the container on a PC, the speed, or files and Git on Windows.

1. Start the virtual machine. In Windows, download the `windows-window-arm64` file from a run of the [`Windows window` workflow](https://github.com/Anglesite/Anglesite/actions/workflows/windows-window.yml), and extract it.
2. On the Mac, in this folder, with the sidecar repo next to it and the site closed in Anglesite:

   ```sh
   swift run anglesite-lan-host serve --site ~/Sites/Example.anglesite --bind 10.211.55.2
   ```

   `10.211.55.2` is the Mac's address in Parallels' Shared network. Don't leave `--bind` out: the host has no password, so each computer on your network could then open and change the site.
3. In Windows, open a terminal in the extracted folder:

   ```bat
   .\Start.cmd 10.211.55.2
   ```

   It installs Microsoft's window parts the first time. Windows can warn about a program that it does not know.

With no address, `Start.cmd` opens the window with its own test page.

## Relationship to the sidecar repo

This repo expects a sibling checkout of the sidecar repo, [`Anglesite/anglesite-skills`](https://github.com/Anglesite/anglesite-skills), in a directory named `anglesite-skills` next to this one (both under the same parent directory) — or set `ANGLESITE_SIDECAR_SRC` to point elsewhere (`ANGLESITE_PLUGIN_SRC` remains a compatibility alias). Do not name it `anglesite`: on macOS's case-insensitive file system that is this app checkout itself. The sibling repo supplies the **MCP sidecar** (`server/`), which the container-image scripts (`scripts/vendor-container-image.sh`, `scripts/build-podman-image.sh`) stage into the dev-server image; the MCP end-to-end tests also spawn it directly from the checkout (`ANGLESITE_PLUGIN_PATH`). Nothing from the sibling repo is bundled into the app itself anymore (#466).

`Resources/container-image/` is a gitignored local build artifact, so it's never rebuilt automatically — if your sidecar checkout was already vendored before pulling an app change that bumps the required MCP protocol version, the image quietly keeps serving the old one. `scripts/lib/stage-dev-image-context.sh` guards against the current known case (the MCP 2026-07-28 stateless spec, #1277): both vendor scripts refuse to stage a sidecar checkout older than the pinned minimum version and tell you how to update it. When in doubt, `git -C ../anglesite-skills pull` and re-run the vendor script before debugging an MCP failure.

## Privacy

Anglesite collects no telemetry, analytics, or crash reports, and contacts no tracking domains. This is declared, not just asserted: [`Resources/PrivacyInfo.xcprivacy`](Resources/PrivacyInfo.xcprivacy) sets `NSPrivacyTracking` to `false` with empty tracking-domain and collected-data-type lists, and lists the required-reason APIs the app does use (`UserDefaults` for its own settings, file timestamps for internal conflict detection and content indexing, and on-device elapsed-time measurement for the startup progress bar) with Apple's approved reason codes for each.

## License

ISC. See [LICENSE](LICENSE).
