import Foundation
import Synchronization
import AnglesiteCore

/// Owns the site lifecycle behind the Linux and Windows shells: open a `.anglesite` package, start
/// its runtime, and hand the UI everything it needs to render the preview. Each shell says which
/// runtime (`PodmanContainerControl` on Linux, per the cross-platform port design §7 and #647). One
/// site at a time, matching the one-window MVP — opening a second package stops the first site's
/// container.
///
/// An `actor`, not `@MainActor`: `current`/`inFlightStop` are mutated from GTK callbacks *and*
/// detached tasks, so they need real isolation — and on Linux `MainActor` rides the libdispatch
/// main queue, which a GTK app's `g_main_loop`-parked main thread never drains, so main-actor
/// work would starve. Actor isolation runs on the cooperative pool and is prompt regardless of
/// what the main thread is doing.
///
/// UI-free by design: state reaches the shell through ``preview(of:)``, which the app
/// layer drains and marshals onto the GTK main loop itself (`Idle`). That is also why this type
/// lives in `AnglesiteShellCore` rather than next to the GTK code (#1968): it needs nothing from
/// GTK/libadwaita/WebKitGTK, so keeping it out of the `ANGLESITE_LINUX_SHELL=1`-gated executable
/// lets `Tests/AnglesiteShellCoreTests` run on the plain `swift:*-noble` Linux CI leg, where the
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
        /// Routes the preview's apply-edit messages through the runtime's MCP client, and hands each edit
        /// back to the owner's files.
        public let router: MCPApplyEditRouter
        /// The folder with the site's source files. `nil` for a site on another computer.
        public let sourceDirectory: URL?

        /// A site that runs in `runtime`.
        public init(displayName: String, siteID: String, runtime: any SiteRuntime, sourceDirectory: URL?) {
            (self.displayName, self.siteID, self.runtime) = (displayName, siteID, runtime)
            self.sourceDirectory = sourceDirectory
            router = MCPApplyEditRouter(
                mcpClient: { [weak runtime] in await runtime?.mcpClient },
                persistEdit: MCPApplyEditRouter.persister(for: runtime))
        }
    }

    /// Builds the runtime each opened site runs in. Production on Linux is ``makePodmanRuntime(onImageDownload:)``; tests inject a recording fake so the open/switch/stop ordering
    /// is checked without podman. The factory's argument is ``open(packageURL:onImageDownload:)``'s
    /// `onImageDownload`, for the runtime to call.
    public typealias RuntimeFactory =
        @Sendable (_ onImageDownload: @escaping @Sendable (Bool) -> Void) -> any SiteRuntime

    private let makeRuntime: RuntimeFactory
    private let logCenter: LogCenter
    /// The site that is open now.
    public private(set) var current: OpenedSite?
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
    /// - Parameters:
    ///   - logCenter: The log that the runtimes write to.
    ///   - makeRuntime: The per-site runtime factory.
    public init(logCenter: LogCenter = .shared, makeRuntime: @escaping RuntimeFactory) {
        (self.logCenter, self.makeRuntime) = (logCenter, makeRuntime)
    }

    #if canImport(Glibc)
    /// Creates the model with the production Linux runtime.
    public init() { self.init(makeRuntime: { ShellModel.makePodmanRuntime(onImageDownload: $0) }) }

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
    #endif

    /// Opens a package, and says what the window shows from then on: the start, the preview, or why
    /// there is none. The technical text of a failure goes to the log, and never into a status (#2292).
    ///
    /// A shell opens the next site with another call, and ends the iteration of this stream.
    ///
    /// - Parameter packageURL: The `.anglesite` package to open.
    /// - Returns: The statuses, with the first one there at once. The stream goes on while the site is
    ///   open.
    public nonisolated func preview(of packageURL: URL) -> AsyncStream<PreviewStatus> {
        let (stream, continuation) = AsyncStream<PreviewStatus>.makeStream()
        let folderName = packageURL.deletingPathExtension().lastPathComponent
        typealias Start = (name: String, step: PreviewStatus.StartStep, runs: Bool)
        // The download and the runtime report from different tasks, in no fixed order.
        let start = Mutex<Start>((folderName, .boot, true))
        @Sendable func starting(_ change: (inout Start) -> Void) {
            start.withLock {
                change(&$0)
                if $0.runs { continuation.yield(.starting(name: $0.name, step: $0.step)) }
            }
        }
        starting { _ in }
        let task = Task {
            // Before the site starts, so that no line of its start is missed.
            let lines = await logCenter.subscribe()
            defer { lines.cancel() }
            let site: OpenedSite
            do {
                site = try await open(packageURL: packageURL) { downloading in
                    starting { $0.step = downloading ? .download(percent: nil) : .boot }
                }
            } catch is CancellationError {
                // The shell ended the iteration before the site was open.
                continuation.finish()
                return
            } catch {
                let failure = ShellFailureCopy.openFailed(error)
                await log(failure)
                continuation.yield(.failed(name: folderName, message: failure.summary))
                continuation.finish()
                return
            }
            let name = site.displayName
            starting { $0.name = name }
            let reader = Self.readDownload(from: lines.stream, source: "container:\(site.siteID)") { step in
                starting { $0.step = step }
            }
            defer { reader.cancel() }
            for await state in await site.runtime.observe() {
                switch state {
                case .idle:
                    break
                case .starting:
                    starting { $0.runs = true }
                case .ready(_, let url, _):
                    start.withLock { $0.runs = false }
                    continuation.yield(.ready(name: name, url: url))
                case .failed(_, let message):
                    start.withLock { $0.runs = false }
                    let failure = ShellFailureCopy.preview(message: message)
                    await log(failure)
                    continuation.yield(.failed(name: name, message: failure.summary))
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Reads the percentages of a download, which are in the log of the site's container, as on the Mac.
    private static func readDownload(
        from lines: AsyncStream<LogCenter.LogLine>, source: String,
        report: @escaping @Sendable (PreviewStatus.StartStep) -> Void
    ) -> Task<Void, Never> {
        Task {
            for await line in lines where line.source == source {
                switch ImagePreparationLog.event(in: line.text) {
                case .started: report(.download(percent: nil))
                case .progress(let percent): report(.download(percent: percent))
                case .finished: report(.boot)
                case nil: break
                }
            }
        }
    }

    private nonisolated func log(_ failure: ShellFailureCopy.Failure) async {
        guard let detail = failure.detail else { return }
        await logCenter.append(source: "shell", level: .error, text: detail)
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
    /// - Throws: `AnglesitePackage.PackageError` when the marker is missing or unreadable, and
    ///   `CancellationError` in a cancelled task — the previously-open site (if any) is left running
    ///   in both cases.
    public func open(
        packageURL: URL, onImageDownload: @escaping @Sendable (Bool) -> Void = { _ in }
    ) throws -> OpenedSite {
        // A shell that quits or opens another site cancels this open, and then nothing would stop the
        // runtime that it starts.
        try Task.checkCancellation()
        let package = AnglesitePackage(url: packageURL)
        let marker = try package.readMarker()

        retireCurrent()

        let runtime = makeRuntime(onImageDownload)
        let site = OpenedSite(
            displayName: marker.displayName,
            siteID: marker.siteID.uuidString,
            runtime: runtime,
            sourceDirectory: package.sourceURL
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
    /// separate from this one's file I/O so `Tests/AnglesiteShellCoreTests` can exercise it directly.
    ///
    /// On Windows it is in the program's own folder, which the app passes.
    ///
    /// - Parameters:
    ///   - environment: The process environment to consult (injectable for tests).
    ///   - programFolder: The folder with the program and its parts.
    /// - Returns: The engine source, or `nil` when no candidate file is readable.
    public static func engineSource(
        environment: [String: String] = ProcessInfo.processInfo.environment, programFolder: URL? = nil
    ) -> String? {
        for path in engineCandidates(environment: environment, programFolder: programFolder) {
            if let source = try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) {
                return source
            }
        }
        return nil
    }

    /// The list of CSS properties for the style editor, which is one of the program's parts.
    ///
    /// - Parameter programFolder: The folder with the program and its parts.
    /// - Returns: `nil` when the part is not there, and then there is no style editor.
    public static func cssProperties(programFolder: URL?) -> CSSPropertyCatalog? {
        part("CSSProperties/properties.json", of: programFolder).flatMap { try? CSSPropertyCatalog(data: $0) }
    }

    /// The themes of the template, so that a site can have its theme's own colors back.
    ///
    /// - Parameter programFolder: The folder with the program and its parts.
    public static func themes(programFolder: URL?) -> ThemeCatalog? {
        part("Template/scripts/themes.json", of: programFolder).flatMap { try? ThemeCatalog(themes: ThemeCatalog.parse(themesJSON: $0)) }
    }

    /// The template with the files that Anglesite maintains in each site. Without it the safety check can't
    /// run, and nothing is published.
    ///
    /// - Parameter programFolder: The folder with the program and its parts.
    public static func template(programFolder: URL?) -> URL? {
        [programFolder, URL(fileURLWithPath: "Resources")].compactMap { $0?.appending(path: "Template") }.first(where: TemplateRuntime.isTemplateDirectory)
    }

    /// The version of the app, such as "0.1.0". A site that several people edit has the version of the newest
    /// app in it.
    ///
    /// - Parameter programFolder: The folder with the program and its parts.
    public static func version(programFolder: URL?) -> String? {
        let file = programFolder?.appending(path: "version.txt")
        let text = file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    /// Where the safety check of the open site runs: in the site's own container. `nil` while that one isn't
    /// there.
    public func safetyCheck() async -> SourcePublishGate.Runtime? {
        guard let site = current, let source = site.sourceDirectory, let container = await site.runtime.containerCapability,
              let running = await container.containerSnapshot() else { return nil }
        return SourcePublishGate.containerRuntime(
            control: running.control, siteID: running.siteID, configDirectory: AnglesitePackage(url: source.deletingLastPathComponent()).configURL,
            syncFromHost: { try await container.syncFromHost() }, logCenter: logCenter)
    }

    /// A file that is next to the program, or in the repository when a developer starts it there.
    private static func part(_ path: String, of programFolder: URL?) -> Data? {
        [programFolder, URL(fileURLWithPath: "Resources")].lazy.compactMap { $0.flatMap { try? Data(contentsOf: $0.appending(path: path)) } }.first
    }

    /// The ordered, filtered candidate paths `engineSource` tries — see its doc comment for what
    /// each one is and why it's ordered that way. Split out as its own pure function (no file
    /// I/O) specifically so the ordering/gating logic is unit-testable without needing real files
    /// on disk at absolute paths like `/app/share/...`.
    ///
    /// - Parameters:
    ///   - environment: The process environment to consult.
    ///   - programFolder: The folder with the program and its parts.
    /// - Returns: Candidate paths, most specific first.
    public static func engineCandidates(environment: [String: String], programFolder: URL? = nil) -> [String] {
        [
            environment["ANGLESITE_WYSIWYG_ENGINE_JS"],
            environment["FLATPAK_ID"] != nil ? "/app/share/anglesite/wysiwyg-engine/engine.js" : nil,
            programFolder?.appending(path: "wysiwyg-engine/engine.js").path(percentEncoded: false),
            "Resources/wysiwyg-engine/engine.js",
        ].compactMap { $0 }
    }
}
