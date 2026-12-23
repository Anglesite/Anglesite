import Foundation
import AnglesiteCore

/// Owns the site lifecycle behind the Linux shell: open a `.anglesite` package, compose the
/// Linux runtime stack (`LocalContainerSiteRuntime` over `PodmanContainerControl`, per the
/// cross-platform port design §7 and #647), and hand the UI everything it needs to render the
/// preview. One site at a time, matching the one-window MVP — opening
/// a second package stops the first site's container.
///
/// An `actor`, not `@MainActor`: `current`/`inFlightStop` are mutated from GTK callbacks *and*
/// detached tasks, so they need real isolation — and on Linux `MainActor` rides the libdispatch
/// main queue, which a GTK app's `g_main_loop`-parked main thread never drains, so main-actor
/// work would starve. Actor isolation runs on the cooperative pool and is prompt regardless of
/// what the main thread is doing.
///
/// UI-free by design: state reaches the shell through `SiteRuntime.observe()`, which the app
/// layer drains and marshals onto the GTK main loop itself (`Idle`). That is also why this type
/// lives in `AnglesiteLinuxCore` rather than next to the GTK code (#1968): it needs nothing from
/// GTK/libadwaita/WebKitGTK, so keeping it out of the `ANGLESITE_LINUX_SHELL=1`-gated executable
/// lets `Tests/AnglesiteLinuxTests` run on the plain `swift:*-noble` Linux CI leg, where the
/// GTK toolchain the executable needs isn't installed.
public actor ShellModel {
    /// What ``open(packageURL:onImageDownload:)`` hands the shell: the site's identity, the runtime
    /// whose `observe()` stream the shell renders, and the edit router for the preview bridge.
    public struct OpenedSite: Sendable {
        /// The site's user-visible name, from the package marker.
        public let displayName: String
        /// The site's stable package UUID (uppercase string form — what `SiteRuntime.start`
        /// and the container naming key on).
        public let siteID: String
        /// The site's runtime; the shell watches `observe()` for `.starting` → `.ready`/`.failed`.
        public let runtime: any SiteRuntime
        /// Routes the preview's apply-edit messages through the runtime's MCP client.
        public let router: MCPApplyEditRouter
    }

    /// Builds the runtime each opened site runs in. Production is
    /// ``makePodmanRuntime()``; tests inject a recording fake so the open/switch/stop ordering
    /// is checked without podman. The factory's argument is ``open(packageURL:onImageDownload:)``'s
    /// `onImageDownload`, for the runtime to call.
    public typealias RuntimeFactory =
        @Sendable (_ onImageDownload: @escaping @Sendable (Bool) -> Void) -> any SiteRuntime

    private let makeRuntime: RuntimeFactory
    private var current: OpenedSite?
    /// The task booting `current`. ``retireCurrent()`` cancels it, which also stops an image
    /// download it is waiting for (#1291).
    private var startTask: Task<Void, Never>?

    /// The chain of not-yet-finished teardowns from previous opens. Kept (rather
    /// than fire-and-forgotten) for two reasons: `stopCurrent()` awaits it so process exit
    /// can't race past an in-flight teardown and leak that container, and each new site's
    /// `start()` is gated on it so re-opening the *same* package can't hit a podman
    /// container-name collision with its own not-yet-removed predecessor.
    private var inFlightStop: Task<Void, Never>?

    /// Creates the model.
    ///
    /// - Parameter makeRuntime: The per-site runtime factory; defaults to the production
    ///   podman-backed stack.
    public init(makeRuntime: @escaping RuntimeFactory = { ShellModel.makePodmanRuntime(onImageDownload: $0) }) {
        self.makeRuntime = makeRuntime
    }

    /// The production Linux runtime stack: a `LocalContainerSiteRuntime` driving rootless podman
    /// through `PodmanContainerControl`, with a fresh `MCPClient` per site (the runtime connects
    /// it to the container's published MCP port once the guest is up).
    ///
    /// - Parameter onImageDownload: Called with `true` while the container image downloads
    ///   (first start, or first start after an update) and with `false` when that ends.
    /// - Returns: A runtime ready for `start(siteID:siteDirectory:)`.
    public static func makePodmanRuntime(
        onImageDownload: @escaping @Sendable (Bool) -> Void = { _ in }
    ) -> any SiteRuntime {
        LocalContainerSiteRuntime(
            ref: "HEAD",
            control: PodmanContainerControl(onImageDownload: onImageDownload),
            mcpClient: MCPClient(supervisor: .shared)
        )
    }

    /// Reads the package marker (site identity, #242), stops any previously-open site, and
    /// kicks off the container boot. Returns as soon as identity is known — `start()` runs
    /// detached (gated on the previous teardown) and the caller watches `runtime.observe()`
    /// for `.starting` → `.ready`/`.failed`.
    ///
    /// - Parameters:
    ///   - packageURL: The `.anglesite` package to open.
    ///   - onImageDownload: Called with `true` while this open waits for the container image to
    ///     download and with `false` when that ends. Not called when nothing needs downloading.
    /// - Returns: The opened site's identity, runtime, and edit router.
    /// - Throws: `AnglesitePackage.PackageError` when the marker is missing or unreadable — the
    ///   previously-open site (if any) is left running in that case.
    public func open(
        packageURL: URL, onImageDownload: @escaping @Sendable (Bool) -> Void = { _ in }
    ) throws -> OpenedSite {
        let package = AnglesitePackage(url: packageURL)
        let marker = try package.readMarker()

        retireCurrent()

        let runtime = makeRuntime(onImageDownload)
        let site = OpenedSite(
            displayName: marker.displayName,
            siteID: marker.siteID.uuidString,
            runtime: runtime,
            router: MCPApplyEditRouter(mcpClient: { await runtime.mcpClient })
        )
        current = site

        let sourceURL = package.sourceURL
        let stopGate = inFlightStop
        startTask = Task {
            await stopGate?.value
            await startIfStillCurrent(site, sourceURL: sourceURL)
        }
        return site
    }

    /// Adds the open site's teardown to the `inFlightStop` chain: cancel its boot, wait for the
    /// boot to end, then stop its runtime. The wait matters because a boot that is still running
    /// has a container `runtime.stop()` can't see yet: quitting would leave it running, and the
    /// same site's next open would find its container name taken (#1291).
    private func retireCurrent() {
        guard let previous = current else { return }
        current = nil
        let cancelledStart = startTask
        cancelledStart?.cancel()
        startTask = nil
        let priorStops = inFlightStop
        inFlightStop = Task {
            await priorStops?.value
            await cancelledStart?.value
            await previous.runtime.stop()
        }
    }

    /// The deferred half of `open`: boots `site` only if nothing superseded it while it waited
    /// on the previous teardown. Actor-isolated on purpose — the `current` check and the
    /// `start()` call are back to back with no suspension between them, so a `stopCurrent()`
    /// (or a further `open`) that lands while the start is parked on the stop gate can't slip
    /// in between and leave a container booting after the shell already gave up on it.
    /// `LocalContainerSiteRuntime` orders a `stop()` against a start it has already begun; this
    /// closes the only remaining window, the start that hasn't begun yet.
    private func startIfStillCurrent(_ site: OpenedSite, sourceURL: URL) async {
        guard let current, current.runtime === site.runtime else { return }
        await site.runtime.start(siteID: site.siteID, siteDirectory: sourceURL)
    }

    /// Stops the open site's container, if any, after draining any earlier in-flight
    /// teardowns. Called on window close and on SIGINT/SIGTERM so quitting the shell never
    /// leaks a running podman container (`podman stop` on a `--rm` container tears the whole
    /// guest down, astro/MCP included) — even when the quit lands mid-site-switch. Idempotent:
    /// a second call with nothing open returns without touching any runtime.
    public func stopCurrent() async {
        retireCurrent()
        await inFlightStop?.value
    }

    /// The engine JS (block editor + page bridge, `JS/wysiwyg-engine`) to inject into the
    /// preview. On macOS this rides the app bundle (`AnglesiteWysiwygEngineBundle`); on Linux
    /// resolution tries, in order: `ANGLESITE_WYSIWYG_ENGINE_JS` env override (dev loop);
    /// `/app/share/anglesite/wysiwyg-engine/engine.js`, the path the Flatpak manifest installs
    /// it to (`packaging/flatpak/io.dwk.anglesite.linux.yml` — see
    /// docs/superpowers/specs/2026-08-06-flatpak-packaging-investigation.md §7), tried only when
    /// `FLATPAK_ID` indicates a Flatpak sandbox — same detection
    /// `PodmanContainerControl.flatpakHostSpawn` uses, so a stray `/app` directory on a
    /// non-Flatpak Linux box can't silently shadow the dev-relative fallback below it; then the
    /// repo-relative `scripts/build-wysiwyg-engine.sh` output beside the binary's cwd, for an
    /// unpackaged dev build run from the repo root. A missing bundle is non-fatal — the preview
    /// loads without it, matching `WebViewBridge`'s behavior when the bundle wasn't produced. The
    /// ordering/gating itself lives in `engineCandidates(environment:)`, a pure function kept
    /// separate from this one's file I/O so `Tests/AnglesiteLinuxTests` can exercise it directly.
    ///
    /// - Parameter environment: The process environment to consult (injectable for tests).
    /// - Returns: The engine source, or `nil` when no candidate file is readable.
    public static func engineSource(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        for path in engineCandidates(environment: environment) {
            if let source = try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) {
                return source
            }
        }
        return nil
    }

    /// The ordered, filtered candidate paths `engineSource` tries — see its doc comment for what
    /// each one is and why it's ordered that way. Split out as its own pure function (no file
    /// I/O) specifically so the ordering/gating logic is unit-testable without needing real files
    /// on disk at absolute paths like `/app/share/...`.
    ///
    /// - Parameter environment: The process environment to consult.
    /// - Returns: Candidate paths, most specific first.
    public static func engineCandidates(environment: [String: String]) -> [String] {
        [
            environment["ANGLESITE_WYSIWYG_ENGINE_JS"],
            environment["FLATPAK_ID"] != nil ? "/app/share/anglesite/wysiwyg-engine/engine.js" : nil,
            "Resources/wysiwyg-engine/engine.js",
        ].compactMap { $0 }
    }
}
