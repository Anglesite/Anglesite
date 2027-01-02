# Anglesite — Development Context

This is the **native macOS app**. The sibling repo at `../anglesite-skills` supplies the **MCP sidecar** (`server/`), which is staged into the container image at build time. Both repos are under the same `github.com/Anglesite/` parent directory.

## Contribution workflow (mandatory)

[`CONTRIBUTING.md`](CONTRIBUTING.md) is the source of truth for contribution workflow. **Read it from the current checkout before planning or making any repository change**, even if you have worked in this repo before; do not rely on this file, a prior session, or a cached summary as a substitute. Apply every requirement relevant to the task, including issue claiming, approval for large changes or new dependencies, generated-file handling, testing, commit format, and pull-request preparation.

Before handing work off, re-check the changed files against `CONTRIBUTING.md`, run the relevant test/build commands it specifies, and report any required check you could not run. When delegating work, explicitly instruct each agent to read `CONTRIBUTING.md` **in its assigned worktree before acting**; the delegating agent remains responsible for verifying compliance.

**Immediately before running the commit or `gh pr create` command**, re-check against `CONTRIBUTING.md` ▸ "Commits and pull requests" instead of falling back to a generic format: commit subject ≤72 characters, and a PR body built from `.github/PULL_REQUEST_TEMPLATE.md`'s actual headings — even for a docs-only or otherwise trivial change — not the generic Summary/Test-plan shape a general tool default falls back to, which silently drops the **Paired PR check** section. Put a short opener at the top of **Summary** and fold the full agent-written text into the template's `<details><summary>` block. For the summary text, use the model and effort level when you know them and the harness allows it; otherwise use `Agent write-up`, and never guess. Opening the PR with no human review first? End the opener with `_(agent draft — not yet reviewed)_` (`CONTRIBUTING.md` ▸ "Commits and pull requests").

## Two-repo coordination

| Repo | Role |
|---|---|
| `Anglesite/anglesite-skills` | MCP sidecar server (`server/`) — the app's edit/content backend inside the container |
| `Anglesite/Anglesite` *(this repo)* | macOS app: SwiftUI shell, website template, WKWebView preview, block editor |

The **website template** (Astro project skeleton, themes, scaffold script, pre-deploy check) lives in this repo at `Resources/Template/`. It is a committed, first-class app resource. `TemplateRuntime` resolves it from the app bundle (with a Settings override for development).

The sibling `Anglesite/anglesite-skills` repo (renamed from `Anglesite/anglesite`; the old slug now redirects to *this* repo instead — see #1059) continues to publish Anglesite as a Claude Skill and standalone project. Its Claude-plugin machinery (markdown skills, `hooks.json`, `.claude-plugin/` manifest) is retired **on the app side** (#466): the app no longer bundles or loads it — `scripts/copy-plugin.sh`, `Resources/plugin/`, and `PluginRuntime` are gone. What the app consumes from that checkout is only `server/` (+ its npm manifests), staged into the container image by `scripts/lib/stage-dev-image-context.sh`. The staging scripts identify that MCP-server boundary by `server/index.mjs` and `package.json`, rather than by the plugin manifest. The one plugin file in this repo is `.claude-plugin/marketplace.json` (#2256): a forwarding marketplace so anyone who still adds the old `Anglesite/anglesite` slug gets the `anglesite` plugin installed from `Anglesite/anglesite-skills`. It holds no plugin code; keep it a pointer. It follows the skills repo's default branch, so it breaks silently if that repo stops shipping `.claude-plugin/plugin.json` (the planned plain-MCP-sidecar conversion, #459): update or delete this file in the same change.

Cross-cutting work (e.g. extending the MCP server with new messages) still lands as paired PRs:

1. Sidecar PR adds the server-side support and ships in a tagged release.
2. App PR consumes it (and re-vendors the container image).

Paired PRs are only needed for MCP schema changes — template changes are app-only. The sidecar repo is the source of truth for the MCP message schema; the app owns the template and everything else.

> **Direction note:** the Claude Code dependency is retired app-side (epic #459, slice 7 #466). New feature journeys land as deterministic Swift/TypeScript or Apple Intelligence paths — there is no `claude --print` / markdown-skill path to extend.
>
> **Product direction (owner decisions, 2026-09-08 — [`docs/specs/2026-09-08-product-direction-review-decisions.md`](docs/specs/2026-09-08-product-direction-review-decisions.md)):** the audience is individuals and small businesses owning their social web, and Anglesite manages the technical details (Worker configuration, provisioning, deployment) for them — the owner never adjudicates git, npm, file layout, or infrastructure. The block editor (`JS/wysiwyg-engine`, #1221) is the only editing surface; the click-to-edit overlay (`JS/edit-overlay`) was removed in #1957. Windows/Linux is a shared-code port (#571). The app pins the hash of its own `scripts/` (incl. the pre-deploy gate) and restores on mismatch. The Worker config and deploy markers belong in `Config/`, not `Source/`; every site uses `cloudflare.config.ts` and `cf`, and nothing uses Wrangler ([decision](docs/specs/2026-12-22-plain-site-cf-migration-decision.md), #2081). Anglesite operates everything under `anglesite.dwk.io` (OAuth callback, catalog) as an accepted first-party dependency.
>
> **Cloudflare first (owner decision, 2026-12-22 — [`docs/specs/2026-12-22-cloudflare-first-providers-decision.md`](docs/specs/2026-12-22-cloudflare-first-providers-decision.md)):** for any service, offer Cloudflare's free service first, then its paid one with the price shown before it starts. GitHub and every other provider are advanced options, in Settings or under a closed disclosure. A site that already uses another provider keeps it.

## Stack

- **Swift / SwiftUI** — app shell. Targets macOS 27+.
- **Plain SwiftUI + actors** for v0. No TCA, no third-party state libraries.
- **WKWebView** — live preview of the Astro dev server.
- **No host-side Node runtime** — retired (#70). Dev-server, build, and deploy commands run inside a container runtime (local Apple Containerization or the remote Cloudflare sandbox) instead of a bundled host Node.
- **MCP** — talks to the sidecar server (the sibling repo's `server/`) over stdio (local subprocess) or HTTP/Streamable transport (for container-backed runtimes). `MCPClient` runs on the Swift MCP SDK's `Client` (#2548), with the transport behind the SDK's `Transport` protocol (`StdioTransport`, `WebRTCTransport`; `HTTPTransport` and test fakes still speak the app's `MCPTransport` and reach the SDK through `MCPTransportBridge`); `SiteRuntime` (protocol) abstracts the execution substrate so `PreviewModel` doesn't know whether a site runs in-process or in a container.

## Site identity — the `.anglesite` package

A site is a self-contained `.anglesite` **package** (#242) — a directory with the
`io.dwk.anglesite.site` package UTI (`LSTypeIsPackage`). Layout:

- `Info.plist` — marker: format version + **stable site UUID** + display name + created date. Identity is the UUID (path-independent), so moving/renaming a package keeps its identity.
- `Source/` — the Astro project, a git repo. The externally-editable, clonable unit; `cd`/git/VS Code/CLI descend into it.
- `Config/` — app-owned per-site state (`settings.plist` via `SiteConfigStore`, `chat-history.jsonl`, caches). **Never** in git. `.site-config` stays in `Source/` (template-owned).

`AnglesitePackage` (AnglesiteSiteModel, re-exported by AnglesiteCore) is the single source of truth for this layout. The app opens packages explicitly — Finder double-click / `onOpenURL`, **File ▸ Open Site…** (an `NSOpenPanel` filtering on the `io.dwk.anglesite.site` UTI via `UTType.anglesiteSite`), **Open Recent** — and discovers them via a **recents registry** (`SiteStore`, `recents.json`), not by scanning a folder. `SiteStore.Site` carries `packageURL` + computed `sourceDirectory`/`configDirectory` (there is no `path`).

Operationally: **File ▸ Import** copies a plain Anglesite directory into a new package (migrating any legacy `.anglesite/` into `Config/`); **File ▸ Export** copies `Source/` back out. New sites scaffold into `Source/` (with `git init`); the dev server, deploy, and `pre-deploy-check` all run with cwd = `Source/`. On MAS, one security-scoped bookmark per package covers both `Source/` and `Config/`. The iCloud Drive "Anglesite" folder (the app's ubiquity container) is the default save location for new/imported packages (#865) — not a discovery root. `~/Sites/` is now only a fallback used when iCloud is unavailable (not signed in, iCloud Drive off, or an ad-hoc-signed Debug build with no provisioning for the container); there is no migration of existing `~/Sites/` packages into iCloud (pre-1.0 owner decision, 2026-07-21) and no legacy `sites.json` migration, so Import remains the upgrade path for pre-package sites.

## Build target

`Anglesite` is the primary app target. It sets `ANGLESITE_MAS` via `SWIFT_ACTIVE_COMPILATION_CONDITIONS`, is sandboxed, holds a per-`SiteWindow` security-scoped bookmark grant, and links `AnglesiteContainer` for the local Apple Containerization runtime. Direct-download distribution is retired.

A second, embedded app target — `AnglesiteRemote`
(#1208 P1, "Anywhere runtime") — is a faceless (`LSUIElement`) login-item helper living in
`Anglesite.app/Contents/Library/LoginItems/`, registered via `SMAppService.loginItem` when the owner
turns on **Settings ▸ iPhone/iPad ▸ Let your devices connect to this Mac**. It has no UI of its own,
links `AnglesiteContainer` + `AnglesiteP2P`, and exists to serve P2P sessions (container boot +
MCP/preview bridging) when the main app is closed. It is never launched directly by the user or
Finder.

A third embedded target, `AnglesiteSafariExtension` (#1098), is a standalone Manifest V3 Safari
Web Extension that detects IndieWeb features (h-cards, feeds, webmentions, ActivityPub,
microformats2) on the page open in Safari. It does not talk to `Anglesite.app` or link
`AnglesiteCore` — all logic lives in `JS/safari-extension/`, built by
`scripts/build-safari-extension.sh` into `Resources/SafariExtension/`.

## Editing guidelines

- **No frameworks beyond Apple's** unless explicitly approved.
- **Read an outside web address with `WebAddress`** (`AnglesiteCore/WebAddress`) or `URL(webAddress:relativeTo:)`, never `URL(string:)` or `URLComponents(string:)`: an address that comes from an owner, an import or another site must mean the same in the app as in a browser. Both follow the [URL Standard](https://url.spec.whatwg.org), as `new URL()` in the template does. Constants in the code, and identifiers that others compare as text (an ActivityPub `id`, a webmention target), stay as they are.
- **No upgrade code before 1.0.** Version 1.0 has not shipped, so the only sites from an earlier version are the maintainer's test sites. Write no code, test, check or warning for a site that an earlier version made, and do not raise it in a review or a PR: change the template and its tests only. A script outside the app (`scripts/update-test-site.py`) updates the test sites. Three things are not upgrade code and stay: the update of a site's packages and app-owned files (`scripts/`, `src/lib/`, `worker/`), which releases after 1.0 need, the import of a site (from another system, or from a plain Anglesite folder, as File ▸ Import does), and the work that turns on a feature.
- **Process spawning is centralized** in `AnglesiteCore/Container/ProcessSupervisor` — never call `Process()` from a view.
- **Logs are sacred** — every spawned subprocess streams stdout+stderr into the debug pane. Do not silently `>/dev/null`.
- **The app cannot bypass the pre-deploy security gate** — the template's `scripts/pre-deploy-check.ts` runs directly before every deploy (`PreDeployCheck`), and the app surfaces failures rather than allowing override. This is the native replacement for the old plugin `PreToolUse` hook (roadmap §7) — a non-LLM gate can't be prompt-injected or talked out of running. On an EmDash site (server-rendered, no full `dist/`), the same pinned checks also run at publish (the `anglesite-gate` EmDash plugin) and as a render backstop — see [`docs/specs/2026-09-28-external-cms-content-source-decision.md`](docs/specs/2026-09-28-external-cms-content-source-decision.md).
- **The app advises; it does not delegate the decision.** Anglesite's users are not people who will adjudicate a three-way merge or a conflict marker — they came here to publish a website. Where the app knows the right answer (e.g. app-owned build/security machinery under `scripts/` — see #1053), it applies it without asking. Where it genuinely doesn't, ask a question phrased about consequences to the owner's site, never about git, diffs, or file layout.
- **Git is the source of truth** (#72) — the app must never become the only way to edit a site. A site's canonical, externally-editable copy is its `Source/` **git repo**, clonable anywhere. A site is an `.anglesite` **package** (#242): Finder treats it as opaque (double-click opens it in Anglesite), but `cd`, `git`, VS Code, and the Codex CLI all still descend into `Foo.anglesite/Source/` and keep working, and that repo can be cloned and edited outside the app entirely. The one exception is content on an **EmDash site** (a separate site kind, never a hybrid): its articles and media are canonical in EmDash, and git holds only code/theme — see [`docs/specs/2026-09-28-external-cms-content-source-decision.md`](docs/specs/2026-09-28-external-cms-content-source-decision.md). App-owned per-site state lives beside it in `Foo.anglesite/Config/`, outside the repo (never in git). The app's own local working copy is not canonical: it lives **inside the site runtime/container** (#66/#69), hydrated from the repo when a site opens and pushed back to it — so any clone of the repo, not the app's working tree, is the unit everything else derives from. See [`docs/superpowers/specs/2026-06-19-anglesite-package-model-design.md`](docs/superpowers/specs/2026-06-19-anglesite-package-model-design.md) §8 (the #72 reconciliation) and the [containerization notes](docs/specs/2026-06-09-containerization-mas-subspike-notes.md).
- **Edits are minimal and never destructive** (#2361, #2362) — because every edit becomes a commit in the owner's `Source/` repo, an edit changes only the node or value the owner edited, plus the minimum structure that edit needs (for example, a missing frontmatter key, a missing script zone, or a Props interface removed together with its `Astro.props` destructure). Every other byte of the file stays the same. That includes markup the block editor does not model (components, `{expressions}`, comments, free HTML): the editor never rewrites or drops it. When the editor cannot change a region safely, it refuses the edit and shows the region as locked (the sidecar's `editText` returns `unsupported-content`; the canvas shows an owner-worded line — #2393), rather than rewriting it. No reformatting, and no reordering of declarations, attributes or frontmatter keys. Style edits go to the theme or stylesheet that owns the token or rule, never a new inline `style=` attribute. Each writer has golden tests that check an edit changes only its own lines: in the sidecar for `apply_edit` ops (`Anglesite/anglesite-skills#477`–`#479`), and in `Tests/AnglesiteCoreTests` for app-side writers that re-serialize `Source/` files in Swift (`PageMetadataEditor`, `TypedContentEditor`, the design-token and theme writers). A new edit path adds a golden test next to its writer.

## Platform UX standards

Every user-facing design and implementation must follow the standard for its target platform. Treat the applicable release acceptance checklist as part of feature definition and QA—not as optional polish—and do not flatten platform behavior into a lowest-common-denominator cross-platform UI.

- **macOS:** [`docs/mac-assed-app-spec.md`](docs/mac-assed-app-spec.md). Current app work must preserve Mac conventions, including menus, keyboard commands, windows, files, Undo/Redo, VoiceOver, and system integration.
- **iOS and iPadOS:** [`docs/ios-ipados-assed-app-spec.md`](docs/ios-ipados-assed-app-spec.md). Mobile work must distinguish the focused iPhone experience from iPad's adaptive multitasking, keyboard, pointer, Apple Pencil, and drag-and-drop context.
- **Android:** [`docs/android-assed-app-spec.md`](docs/android-assed-app-spec.md). Android work must distinguish touch-first phone use from adaptive tablet, foldable, keyboard, pointer, and windowed contexts while preserving Android Back, intents, lifecycle, and accessibility behavior.
- **Windows:** [`docs/windows-assed-app-spec.md`](docs/windows-assed-app-spec.md). Future Windows work must use Windows-native commands, shell integration, accessibility, DPI/multi-monitor behavior, and packaging.
- **Linux (Ubuntu GNOME baseline):** [`docs/linux-assed-app-spec.md`](docs/linux-assed-app-spec.md). Future Linux work must follow Ubuntu GNOME patterns while respecting freedesktop.org interoperability, Wayland, portals, XDG data locations, accessibility, and the shipped package format.

When shared-core constraints conflict with a platform convention, keep the shared behavior deterministic and introduce a thin platform-shell adaptation rather than weakening the native experience on every platform. Document any intentional convention departure in the feature design and verify that it is clearer, accessible, reversible, and justified for the task.

## Worktrees (default for feature/agent work)

Do feature work — and **all** dispatched-agent work — in a git worktree, never directly on the main checkout. Multiple agents run in parallel here, so the main tree must stay clean. Worktrees live under `.claude/worktrees/<name>/`.

- **Run `xcodegen generate` first** — `Anglesite.xcodeproj` is gitignored and regenerated from `project.yml`, so a fresh worktree has no project file until you generate it.
- **Set `ANGLESITE_SIDECAR_SRC`** — its default (`../anglesite-skills`) resolves wrong from inside a worktree; point it at the real sidecar checkout (`…/github.com/Anglesite/anglesite-skills` — not `…/anglesite`, which on macOS's case-insensitive file system is this app checkout) so the container-image scripts (`vendor-container-image.sh` / `build-podman-image.sh` / `build-container-image.sh`) can stage the MCP sidecar. `ANGLESITE_PLUGIN_SRC` remains a compatibility alias.
- **Dispatched subagents must `cd` to the worktree** — give them a hard `cd <worktree>` guard before any git op, or they run against the main checkout.
- **Remove your worktree the moment its PR merges or the work is abandoned** — `git worktree remove <path>` deletes the checkout and its `.build` in one step. Left in place, a worktree's `.build` alone commonly grows past 5GB, and since each worktree has its own `Anglesite.xcodeproj` path, each also leaves Xcode a distinct `~/Library/Developer/Xcode/DerivedData/Anglesite-*` folder that nothing ever reclaims. Confirmed the hard way: a machine with a few dozen stale worktrees had burned 250GB+ this way before anyone noticed (2026-08). `DerivedData` itself is disposable — safe to `rm -rf ~/Library/Developer/Xcode/DerivedData/*` wholesale when reclaiming space — but not mid-`sync` of the localization catalog (see `CONTRIBUTING.md` ▸ the `.stringsdata`/`sync` recipe), which reads from whatever DerivedData your machine already accumulated.
- **Before removing a worktree you didn't create this session, verify it's actually safe**: `git status --short` inside it must be clean (or its changes are already captured in the merged/closed PR), *and* no live process has it as a cwd — `lsof -p <pid> -a -d cwd` for any `claude`/agent/build process, since another agent can be using a worktree between commits even while its git state looks quiet. If `git worktree remove` refuses with "contains modified or untracked files," that's the safety check doing its job — look at what changed before ever reaching for `--force`. Confirmed the hard way: force-removing a worktree that only *looked* idle pulled the working directory out from under a live agent session mid-task.
- **`.claude/worktrees/` on disk and `git worktree list` can drift out of sync** — a directory rename, a repo relocation, or an interrupted removal can leave a worktree directory whose `.git` file points at a `gitdir` that no longer resolves to anything. `comm -23 <(ls .claude/worktrees | sort) <(git worktree list --porcelain | awk '/^worktree/{n=$2; sub(/.*worktrees\//,"",n); print n}' | sort)` surfaces these. Anything it lists isn't a valid worktree — `git worktree remove` won't touch it — so it's a plain leftover directory; apply the same live-process check above, then `rm -rf` it directly.

## Build

**Building, testing, or smoke-testing from a CLI-only/agent session: follow [`docs/testing-macos-app.md`](docs/testing-macos-app.md).** It has the toolchain preflight (run it before ever concluding "the tooling is not there" — the `SessionStart` hook prints it automatically on macOS), the fresh-worktree build steps, how to launch and smoke-test the built app, and the optional Xcode 27 MCP (`xcrun mcpbridge`) integration.

Toolchain: **Xcode 27+ / Swift 6.4** (required for SwiftUI 27's `@State` macro semantics — see [`docs/specs/2026-06-10-xcode27-state-macro-audit-notes.md`](docs/specs/2026-06-10-xcode27-state-macro-audit-notes.md)).

```sh
# Open the app project (not `xed .` — that opens Package.swift, which only
# has the library scheme `Anglesite-Package` and no runnable target).
open Anglesite.xcodeproj
# Anglesite.xcodeproj is gitignored and generated from project.yml — after a
# fresh clone or in a new worktree, run `xcodegen generate` first.
# ⌘B in Xcode, or use scripts/build-app.sh instead of a raw `xcodebuild` — it
# regenerates the project first, so a checkout that went stale without
# tripping scripts/git-hooks (e.g. synced via fetch+reset) never builds a
# stale project (#123):
scripts/build-app.sh -project Anglesite.xcodeproj -scheme Anglesite -configuration Debug build
```

Tests: `swift test --package-path .` runs the SwiftPM test targets (`AnglesiteSiteModelTests`, `AnglesiteCoreTests`, `AnglesiteBridgeTests`, `AnglesiteIntentsTests`, `AnglesiteAppTests`). The non-Mac app and extension targets are covered the same way (#1968, D2): each keeps its views/entry points in the Xcode target and its logic in a thin SwiftPM library with a test target beside it — `AnglesiteMobileCore`/`AnglesiteMobileCoreTests` (iOS shell), `AnglesiteQuickLookUI`/`AnglesiteQuickLookUITests` (Quick Look preview + thumbnail, rendered against the committed `Tests/AnglesiteQuickLookUITests/Fixtures/Fixture.anglesite`), `AnglesiteShareExtensionCore`/`AnglesiteShareExtensionCoreTests`, and, for the Linux and Windows shells, `AnglesiteShellCore`/`AnglesiteShellCoreTests` (run in the `linux-build-test` and Windows lanes, or locally in the `swift:6.3.3-noble` podman container per `CONTRIBUTING.md`). Put new iOS/extension/Linux-shell logic in those libraries, not in the Xcode targets. `AnglesiteContainerLocalTests` is opt-in with `ANGLESITE_CONTAINER_TESTS=1`; its end-to-end cases also require `ANGLESITE_CONTAINER_E2E=1`. All suites are Swift Testing (#74, #1812). The MCP / apply-edit e2e tests (`AppliesEditEndToEndTests`, `MCPClientHTTPEndToEndTests`) need the sibling sidecar checkout + node; they're gated with Swift Testing's `.enabled(if:)` trait, so they skip cleanly when the checkout is absent — set `ANGLESITE_PLUGIN_PATH` to the sidecar checkout to make them run. If `swift build`/`swift test` seems to hang with no output, a stale SwiftPM process is likely holding the `.build` lock — check `pgrep -fl swift-test` and kill the orphan rather than assuming a bad test. **Run local full suites through `scripts/swift-test.sh`** (same arguments as `swift test`): it holds a machine-scoped lock (`/tmp/anglesite-swift-test.lock`, a `mkdir` directory) so two agents' full runs on one Mac serialize instead of colliding — on-device FoundationModels inference is a system-wide FIFO queue across all processes (#1594), so concurrent runs multiply each live-model turn's wall clock past the suites' timeouts. Compilation and `--filter` runs of non-model suites don't need the lock.

Note: every macOS lane in CI runs Xcode 27 on macOS 27, on the self-hosted Mac or on GitHub's `xcode-27` image. The one exception is the nightly CodeQL scan, which can't use Xcode 27 yet (`.github/workflows/codeql.yml`). The macOS code has no `#if compiler(>=6.4)` guards any more (#128), so don't add one: an older Xcode can't build it. Linux CI still uses Swift 6.3.3, so code in the portable targets must compile there; put code that needs an Apple framework behind `#if canImport(…)`. No lane runs **hosted** app tests (`xcodebuild test` with `Anglesite.app` as the test host). So app-target logic that needs CI coverage (e.g. `DeployModel`'s token orchestration) is kept thin and pushed into a testable `AnglesiteCore` type (`TokenOnboarding`) rather than tested through a hosted app target.

## Plan

`gh issue list` is the source of truth for what to work on, with [`docs/build-plan.md`](docs/build-plan.md) for the phased roadmap and the per-epic status snapshot (Containerization, Claude Code removal, Component Editor, Personal Publishing OS, cross-platform port, and the rest). Issue numbers in that snapshot are illustrative and may be stale (many are already closed) — confirm against gh before picking up work. Current phase: **Phase 10** — v2 polish (tracking: #34). Phases 0–9 are complete. v1.0 is gated on App Store submission (#617) *and* the software-factory (#1256) and WYSIWYG (#1221) epics, plus overlay removal (#1957) and the gate-hash pin (#1958) (decision D8). The `v0.5.0-Alpha` and `v1.0.0-Beta` milestones were closed on 2026-09-08 and their open items folded into `v1.0` (#1967); `v1.0` and `Future` are the only open milestones.

**Design docs are indexed.** [`docs/specs/README.md`](docs/specs/README.md) and [`docs/superpowers/README.md`](docs/superpowers/README.md) list every spec, plan and decision record with its date, issue and status (generated by `scripts/generate-docs-index.py`; CI fails when stale). Check the **Status** column before treating a spec as current — `superseded by …` names the replacement — and give every new design doc the one-line `Status:` header described in `CONTRIBUTING.md` ▸ "Design docs" (#1816).

**Issue-in-flight signaling.** Multiple agents work this repo concurrently (see "Worktrees" above), so before starting work on a tracked issue, check it isn't already claimed and mark that you're taking it: `gh issue list --label "🛠️ In Progress"` to check, then `gh issue edit <n> --add-label "🛠️ In Progress"` to claim it. Leave the label in place once the PR is open — don't remove it. A PR body with a closing keyword (`Closes #<n>` / `Fixes #<n>` — see `CONTRIBUTING.md` ▸ "Commits and pull requests") closes the issue on merge, and `gh issue list` only shows open issues by default, so a closed issue naturally drops out of the claimed-issue check without any manual label cleanup. If you find an issue already fixed/merged before you could start (as happens — two agents can pick the same issue in the same window), don't silently redo the work: check for an existing PR/commit first, and if one already landed, close the issue referencing it rather than duplicating the fix.
