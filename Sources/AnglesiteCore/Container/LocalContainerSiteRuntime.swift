// The iOS thin client is remote-only (#71): it must never link the local container runtime, so
// the whole file compiles out there. macOS (Apple Containerization) and Linux (Podman control)
// both keep it.
#if !os(iOS)
import Foundation

/// `SiteRuntime` over a local Apple-Containerization VM (macOS 26+/Apple Silicon; see design
/// 2026-06-25). Drives a `LocalContainerControl`: boot the container, hydrate it from the site's `Source/` git
/// repo, connect the MCP client to the returned MCP endpoint, settle to `.ready`/`.failed`.
/// Spawns nothing in-process.
public actor LocalContainerSiteRuntime: SiteRuntime, SiteRuntimeContainerCapability {
    private let ref: String
    private let control: any LocalContainerControl
    /// The `SiteRuntime` MCP seam: `start` connects this client to the booted container's
    /// sidecar endpoint, `teardown` stops it. Public (unlike every other collaborator here)
    /// because the edit pipeline reaches the sidecar's tools through it.
    public let mcpClient: MCPClient
    private let knowledgeIndex: SiteKnowledgeIndex?
    private let semanticRanker: SemanticRanker?
    private let conventionsEngine: ProjectConventionsEngine?
    private let logCenter: LogCenter
    private let connect: @Sendable (MCPClient, URL) async throws -> Void
    private let makeFileWatcher: @Sendable () -> any SiteFileWatching
    private let importBundle: @Sendable (URL, String, URL) async throws -> Void
    private let suddenTerminationController: SuddenTerminationController
    private let beginActivity: @Sendable (String) -> ActivityAssertion.Lease
    private let workerCatalog: @Sendable () async -> [WorkerDescriptor]
    private let statusCenter: WorkersDevStatusCenter
    /// Local `cf dev` URLs learned per site — lets a supervisor-driven post-restart
    /// `.running` re-attach the URL `startWorkersDev` returned (#699).
    private var workersDevURLs: [String: URL] = [:]
    /// Sites whose local Worker URL is the preview, because `astro dev` runs the site's own
    /// Worker (#2081 slice 5). No `cf dev` session belongs to them, so a state event that
    /// still arrives for one comes from a superseded session and is ignored.
    private var previewRunsWorker: Set<String> = []
    private var fileWatcher: (any SiteFileWatching)?
    /// What `HostSourceSync` last wrote into the guest, per path (#2242) — so a guest file that
    /// differs from its `HEAD` only because of an earlier sync still counts as untouched. Reset on
    /// every boot, when the guest is cloned fresh.
    private var hostSyncHashes: [String: String] = [:]
    /// The editor's last commit in the guest that the host got, or set aside.
    private var lastSavedEdit: String?
    /// Paths a host sync skipped because the guest had editor work not yet saved back (#2242).
    /// Retried with every later batch, and after `persistEdit`/`syncFromHost` succeed.
    private var pendingHostPaths: Set<String> = []
    private var containerTerminationLease: SuddenTerminationController.Lease?

    private let stateMachine = SiteRuntimeStateMachine()
    private var activeSiteID: String?
    private var activeSiteDirectory: URL?
    private var loadedKnowledgeSiteID: String?
    /// Serializes guest-to-host git handoffs. Actor isolation alone is insufficient because an
    /// actor is reentrant while `control.exec` is suspended, and two overlapping overlay edits
    /// must never race in the canonical working tree.
    private var persistenceInProgress = false
    private var persistenceWaiters: [CheckedContinuation<Void, Never>] = []

    /// Drains the current container's boot/guest-process output into `logCenter`. Long-lived for
    /// the container's whole run (astro/mcp keep emitting after `start()` returns), so it's stored
    /// rather than scoped to one call — `teardown()` finishes it after the container actually stops.
    private var bootLogContinuation: AsyncStream<(String, LogCenter.Stream)>.Continuation?
    private var bootLogDrainTask: Task<Void, Never>?

    /// Only `ref`, `control`, and `mcpClient` are required; every other parameter is a
    /// collaborator with a production default. The closure parameters (`connect`,
    /// `makeFileWatcher`, `importBundle`, `beginActivity`, `workerCatalog`) exist as test
    /// seams so the runtime's lifecycle and supersession logic is exercisable without a real
    /// container, MCP server, file system watcher, or libgit2 — `importBundle`'s default also
    /// carries the platform split (in-process git import is Darwin-only).
    public init(
        ref: String,
        control: any LocalContainerControl,
        mcpClient: MCPClient,
        knowledgeIndex: SiteKnowledgeIndex? = nil,
        semanticRanker: SemanticRanker? = nil,
        conventionsEngine: ProjectConventionsEngine? = nil,
        logCenter: LogCenter = .shared,
        connect: @escaping @Sendable (MCPClient, URL) async throws -> Void = { c, u in try await c.connect(httpEndpoint: u) },
        makeFileWatcher: @escaping @Sendable () -> any SiteFileWatching = { PlatformFileWatcher.make() },
        importBundle: @escaping @Sendable (URL, String, URL) async throws -> Void = { bundle, commit, source in
            #if canImport(Darwin)
            try await InProcessEditPersistence.importBundle(bundle, commit: commit, into: source)
            #else
            try await GitEditPersistence.importBundle(bundle, commit: commit, into: source)
            #endif
        },
        suddenTerminationController: SuddenTerminationController = .shared,
        beginActivity: @escaping @Sendable (String) -> ActivityAssertion.Lease = ActivityAssertion.begin,
        workerCatalog: @escaping @Sendable () async -> [WorkerDescriptor] = {
            await WorkerCatalogFetcher.production().catalog()
        },
        statusCenter: WorkersDevStatusCenter = .shared
    ) {
        self.ref = ref
        self.control = control
        self.mcpClient = mcpClient
        self.knowledgeIndex = knowledgeIndex
        self.semanticRanker = semanticRanker
        self.conventionsEngine = conventionsEngine
        self.logCenter = logCenter
        self.connect = connect
        self.makeFileWatcher = makeFileWatcher
        self.importBundle = importBundle
        self.suddenTerminationController = suddenTerminationController
        self.beginActivity = beginActivity
        self.workerCatalog = workerCatalog
        self.statusCenter = statusCenter
    }

    /// The current lifecycle state, read from the generation-tracked state machine that
    /// serializes overlapping `start()`/`stop()` attempts.
    public var state: SiteRuntimeState { stateMachine.state }

    /// This runtime's own capability surface (#823) — `LocalContainerSiteRuntime` is the only
    /// `SiteRuntime` conformer that returns non-nil here (every other conformer inherits the
    /// protocol extension's `nil` default). Callers (`PreviewModel`) reach `containerSnapshot()`,
    /// `resetNetworking()`, and `persistEdit(commit:)` through this instead of downcasting to
    /// the concrete type. `nonisolated` per the protocol requirement — returning `self` never
    /// touches actor-isolated state.
    public nonisolated var containerCapability: (any SiteRuntimeContainerCapability)? { self }

    /// The `LocalContainerControl` held by this runtime, or `nil` if no site is currently
    /// started. Callers (e.g. `PreviewModel`) read this to build a `ContainerDeployExecutor`
    /// for the in-container deploy path (Task 5).
    ///
    /// Returns `nil` before `start()` completes successfully and after `stop()`.
    public var containerControl: (any LocalContainerControl)? {
        guard activeSiteID != nil else { return nil }
        return control
    }

    /// The site ID of the currently-running container, or `nil` if none is started.
    /// Parallel to `containerControl` — callers need both to build a `ContainerDeployExecutor`.
    public var containerActiveSiteID: String? { activeSiteID }

    /// Returns the control and active site ID atomically in a single actor hop, so the
    /// caller (e.g. `PreviewModel.activeContainerControl()`) cannot observe a torn state
    /// where one field is set and the other is not.
    ///
    /// Returns `nil` when no container is started (i.e. `activeSiteID` is nil — before
    /// `start()` completes successfully and after `stop()`).
    public func containerSnapshot() async -> (control: any LocalContainerControl, siteID: String)? {
        guard let id = activeSiteID else { return nil }
        return (control: control, siteID: id)
    }

    /// `PreviewModel.resetNetworking()`'s target (#812): unlike `containerSnapshot()`, `control` is
    /// available from construction regardless of `activeSiteID` — a boot failure never sets it, but
    /// the failure pane's "Restart Networking" button needs to reach this control precisely when
    /// the most recent boot failed.
    public func resetNetworking() async {
        await control.resetNetworking()
    }

    /// Computes the site's effective active-worker set (as `PublishSequence` does) and starts
    /// local `cf dev` if it's non-empty. Returns `nil` on any failure —
    /// logged, never thrown — or when there are no active workers. #708 design §7/§6: a settings-
    /// activated worker reliably resolves here; a component-tied worker may not, if this site's
    /// `SiteGraphExplorerSnapshot` hasn't been populated yet (accepted thin-slice limitation, not
    /// solved by this PR — see the design doc §6).
    ///
    /// `logCenter`/`source` are captured locally (not read from `self` inside `onOutput`) so late-
    /// arriving `cf dev` output — it's a long-lived guest process, crash-restart-supervised, and
    /// can keep emitting long after this call returns — is always attributed to the `siteID` this
    /// call started it for, even if this runtime has since been reused for a different site (its
    /// `activeSiteID` would otherwise have moved on by the time a late line arrives).
    /// Output lands under its own `worker:<siteID>` source (not the container's shared
    /// `container:<siteID>`) so the Debug Pane's Source picker can isolate it, and status
    /// transitions are published to `statusCenter` under the package's display name (#699).
    ///
    /// On a site whose preview already runs its own Worker (#2081 slice 5,
    /// `PreviewDevServer.servesWorkerTest`), no separate session starts: the local Worker URL is
    /// `previewURL`, where `astro dev` answers the social endpoints too.
    private func startWorkersDevIfActive(siteID: String, siteDirectory: URL, previewURL: URL?) async -> URL? {
        let packageURL = AnglesitePackage.packageRoot(fromSourceURL: siteDirectory)
        let configDirectory = AnglesitePackage(url: packageURL).configURL
        let settings = (try? await SiteConfigStore(configDirectory: configDirectory).load()) ?? SiteSettings()
        let catalog = await workerCatalog()
        let effectiveActiveIDs = WorkerActivation.effectiveActiveIDs(settings: settings, catalog: catalog, graph: nil)
        let workers = WorkerActivation.activeDescriptors(catalog: catalog, activeIDs: effectiveActiveIDs)
        guard !workers.isEmpty else { return nil }
        let logCenter = self.logCenter
        let statusCenter = self.statusCenter
        let source = "worker:\(siteID)"
        let displayName = (try? AnglesitePackage(url: packageURL).readMarker().displayName) ?? siteID
        if let previewURL, await previewServesWorker(siteID: siteID) {
            // Marked before the stop below: that stop's `.stopped`, delivered late on this
            // reentrant actor, must not remove the row written after it.
            previewRunsWorker.insert(siteID)
            // A session from before (an update after a staging change) would answer the same
            // endpoints from stale code, so it goes.
            try? await control.stopWorkersDev(siteID: siteID)
            await logCenter.append(
                source: source, level: .info,
                text: "the site's Worker runs in the preview (cloudflare.config.ts), so no separate local Worker session starts")
            workersDevURLs[siteID] = previewURL
            await statusCenter.update(siteID: siteID, displayName: displayName, status: .running(url: previewURL))
            return previewURL
        }
        previewRunsWorker.remove(siteID)
        await statusCenter.update(siteID: siteID, displayName: displayName, status: .starting)
        do {
            let url = try await control.startWorkersDev(
                siteID: siteID, workers: workers,
                onOutput: { line, stream in
                    Task { await logCenter.append(source: source, stream: stream, text: line) }
                },
                onState: { [weak self] state in
                    // Awaited directly (no per-event Task hop): the control's forwarding loop
                    // awaits each delivery, so transitions enter this actor strictly in
                    // supervisor order (PR #1116 review).
                    await self?.handleWorkersDevState(state, siteID: siteID, displayName: displayName)
                })
            workersDevURLs[siteID] = url
            await statusCenter.update(siteID: siteID, displayName: displayName, status: .running(url: url))
            return url
        } catch {
            await logCenter.append(
                source: source, level: .error,
                text: "local cf dev failed to start: \(error) — active workers will have no local dev endpoint this session")
            await statusCenter.update(siteID: siteID, displayName: displayName, status: .failed(reason: "\(error)"))
            return nil
        }
    }

    /// Whether this site's preview runs its own Worker (#2081 slice 5), checked in the guest
    /// (`PreviewDevServer.servesWorkerTest`) every time: only the guest knows what it staged
    /// (a resumed VM keeps the copy from its boot, whatever the host holds now) and whether its
    /// installed packages read it. A failed check reads as no, which keeps the separate session.
    private func previewServesWorker(siteID: String) async -> Bool {
        let result = try? await control.exec(
            siteID: siteID, argv: ["sh", "-c", PreviewDevServer.servesWorkerTest],
            environment: [:], workingDirectory: "/workspace/site", onOutput: { _, _ in })
        return result?.exitCode == 0
    }

    /// Maps supervisor-driven transitions (#699) into `statusCenter` rows. `.running` re-attaches
    /// the URL learned at `startWorkersDev`-return time (nil in the brief pre-return window);
    /// `.stopped` removes the row — an intentional stop isn't an error state worth a lingering row.
    /// Captured `siteID`/`displayName` (not `activeSiteID`) keep late supervisor events attributed
    /// to the session that produced them, mirroring `startWorkersDevIfActive`'s log-source capture.
    private func handleWorkersDevState(_ state: WorkersDevProcessState, siteID: String, displayName: String) async {
        // The preview runs this site's Worker, so the session this event came from is gone (#2081).
        guard !previewRunsWorker.contains(siteID) else { return }
        switch state {
        case .running:
            await statusCenter.update(siteID: siteID, displayName: displayName, status: .running(url: workersDevURLs[siteID]))
        case .restarting(let attempt):
            await statusCenter.update(siteID: siteID, displayName: displayName, status: .restarting(attempt: attempt))
        case .failed(let reason):
            await statusCenter.update(siteID: siteID, displayName: displayName, status: .failed(reason: reason))
        case .stopped:
            await statusCenter.remove(siteID: siteID)
        }
    }

    /// Recomputes the effective active-worker set and restarts local `cf dev` to match — the
    /// capability a future Workers tab (#700c) calls on toggle. Not called anywhere in this PR
    /// besides `start()`'s own initial computation (which goes through `startWorkersDevIfActive`
    /// directly, not through this method) — built and left as public API now so #700c needs no
    /// further runtime-side work. Guards on `stateMachine.isCurrent(gen)` and `activeSiteID ==
    /// siteID` after EVERY `await` in this method, not just before the final `settle` — the
    /// mutating calls (`control.stopWorkersDev`/`startWorkersDevIfActive`) are exactly as
    /// siteID-keyed-not-container-keyed as the bug `start()`'s own post-assignment guard fixes
    /// (#708 review), so a stale attempt here could stop or restart a brand-new container a later
    /// `start()` already booted under the same siteID if it ran unguarded. Currently unreachable
    /// (no caller yet), but shipping it unguarded would just be a latent repeat of that exact bug.
    /// `gen` here is a snapshot via `currentGeneration` (not a new attempt via `beginAttempt()`)
    /// since this method doesn't start a new lifecycle attempt, it supplements an already-running
    /// one — mirroring `persistEdit`'s identical use of `currentGeneration` for the same reason.
    public func updateActiveWorkers(_ settings: SiteSettings) async {
        guard let siteID = activeSiteID, let siteDirectory = activeSiteDirectory else { return }
        let gen = stateMachine.currentGeneration
        let catalog = await workerCatalog()
        guard stateMachine.isCurrent(gen), activeSiteID == siteID else { return }
        let effectiveActiveIDs = WorkerActivation.effectiveActiveIDs(settings: settings, catalog: catalog, graph: nil)
        let workers = WorkerActivation.activeDescriptors(catalog: catalog, activeIDs: effectiveActiveIDs)
        let workersDevURL: URL?
        if workers.isEmpty {
            previewRunsWorker.remove(siteID)
            try? await control.stopWorkersDev(siteID: siteID)
            workersDevURLs[siteID] = nil
            await statusCenter.remove(siteID: siteID)
            workersDevURL = nil
        } else {
            var previewURL: URL?
            if case .ready(let readySiteID, let url, _) = stateMachine.state, readySiteID == siteID { previewURL = url }
            workersDevURL = await startWorkersDevIfActive(
                siteID: siteID, siteDirectory: siteDirectory, previewURL: previewURL)
        }
        guard stateMachine.isCurrent(gen), activeSiteID == siteID else { return }
        if case .ready(let readySiteID, let url, _) = stateMachine.state, readySiteID == siteID {
            stateMachine.settle(gen: gen, to: .ready(siteID: readySiteID, url: url, workersDevURL: workersDevURL))
        }
    }

    /// Copies one commit produced by the MCP sidecar in `/workspace/site` back into the host's
    /// canonical `Source/` repository without granting the guest write access to that repository.
    ///
    /// Only the files the edit touches are written, on top of whatever else the host has. If one
    /// of them also changed outside Anglesite (#2251), the edit is set aside instead: a copy is
    /// kept with the site, the preview is put back to the host's version of those files, and
    /// ``SiteRuntimePersistenceError/setAside(paths:reason:)`` is thrown for the owner to see.
    /// Nothing is queued or retried, so a set-aside never holds up later edits.
    public func persistEdit(commit: String?) async throws {
        guard let commit, ContainerEditExport.isPlausibleCommit(commit)
        else { throw SiteRuntimePersistenceError.missingOrInvalidCommit }

        let expectedGeneration = stateMachine.currentGeneration
        guard let siteID = activeSiteID, let siteDirectory = activeSiteDirectory else {
            throw SiteRuntimePersistenceError.runtimeNotRunning
        }

        await acquirePersistenceSlot()
        defer { releasePersistenceSlot() }

        guard stateMachine.isCurrent(expectedGeneration),
              activeSiteID == siteID,
              activeSiteDirectory == siteDirectory
        else {
            throw SiteRuntimePersistenceError.runtimeNotRunning
        }

        let logCenter = self.logCenter
        let source = "container:\(siteID):persist"
        do {
            try await ContainerEditExport.exportAndImport(
                commit: commit,
                siteID: siteID,
                control: control,
                sourceDirectory: siteDirectory,
                onLog: { line, stream in Task { await logCenter.append(source: source, stream: stream, text: line) } },
                importBundle: importBundle
            )
            guard stateMachine.isCurrent(expectedGeneration) else { return }
            lastSavedEdit = commit
            // Outside edits held back while this editor work was unsaved can go through now.
            if !pendingHostPaths.isEmpty {
                await copyHostPaths(Array(pendingHostPaths), siteID: siteID, sourceDirectory: siteDirectory)
            }
        } catch SiteRuntimePersistenceError.setAside(let paths, let reason) {
            guard stateMachine.isCurrent(expectedGeneration), activeSiteID == siteID else {
                throw SiteRuntimePersistenceError.runtimeNotRunning
            }
            let error = SiteRuntimePersistenceError.setAside(paths: paths, reason: reason)
            await logCenter.append(source: source, level: .error, text: "edit \(commit) set aside: \(error.localizedDescription)")
            lastSavedEdit = commit
            // The guest's copies are back at its HEAD; show the host's versions of them now.
            let toCopy = Set(paths).union(pendingHostPaths)
            if !toCopy.isEmpty {
                await copyHostPaths(Array(toCopy), siteID: siteID, sourceDirectory: siteDirectory)
            }
            throw error
        } catch {
            await logCenter.append(source: source, level: .error, text: "persist failed: \(error.localizedDescription)")
            guard stateMachine.isCurrent(expectedGeneration), activeSiteID == siteID else {
                throw SiteRuntimePersistenceError.runtimeNotRunning
            }
            throw error
        }
    }

    /// Fast-forwards the guest's `/workspace/site` clone to the host's current `Source/` HEAD
    /// (#1420) — the reverse of `persistEdit`. Unlike that guest-to-host hop, this needs no bundle
    /// transfer: the host repo is already live-visible inside the guest via the read-only
    /// virtio-fs/bind share `ContainerizationControl`/`PodmanContainerControl` mount at boot
    /// (`start()` step 3, `git clone`d into `/workspace/site` as `origin`), so catching up is a
    /// plain `git pull --ff-only` against that already-configured remote. Fast-forward only,
    /// mirroring `persistEdit`'s own refuse-rather-than-merge stance: a diverged guest working copy
    /// (mid-agent-edit, uncommitted) is left alone rather than clobbered.
    ///
    /// Best-effort by design at every call site (`PreviewModel.syncContentFromHost()`) — a failed
    /// sync leaves the preview stale, which is what this fixes in the first place, not a reason to
    /// fail the content operation that already succeeded on disk.
    public func syncFromHost() async throws {
        guard let siteID = activeSiteID else {
            throw SiteRuntimePersistenceError.runtimeNotRunning
        }
        let expectedGeneration = stateMachine.currentGeneration

        await acquirePersistenceSlot()
        defer { releasePersistenceSlot() }

        guard stateMachine.isCurrent(expectedGeneration), activeSiteID == siteID else {
            throw SiteRuntimePersistenceError.runtimeNotRunning
        }

        let logCenter = self.logCenter
        let source = "container:\(siteID):sync"
        let result: ContainerExecResult
        do {
            // `git pull --ff-only`, plus first restoring any file `HostSourceSync` copied in (#2242):
            // those copies differ from the guest's HEAD, so git would refuse the fast-forward over
            // them as local changes, and this sync gates publishing (#1959).
            result = try await control.exec(
                siteID: siteID,
                argv: HostSourceSync.catchUpArgv(lastSynced: hostSyncHashes, lastSaved: lastSavedEdit),
                environment: [:],
                workingDirectory: HostSourceSync.guestWorkingDirectory,
                onOutput: { line, stream in
                    // stdout is the restored-path list (data); git's own messages are on stderr.
                    guard stream == .stderr else { return }
                    Task { await logCenter.append(source: source, stream: stream, text: line) }
                }
            )
        } catch {
            guard stateMachine.isCurrent(expectedGeneration), activeSiteID == siteID else {
                throw SiteRuntimePersistenceError.runtimeNotRunning
            }
            throw SiteRuntimePersistenceError.syncFailed(error.localizedDescription)
        }
        // Files the catch-up put back may still carry uncommitted host edits: copy them again,
        // whether or not the fast-forward then succeeded, so the preview never ends up older than
        // the host. Likewise anything held back earlier.
        let restored = HostSourceSync.restoredPaths(fromCatchUp: result.stdout)
        for path in restored { hostSyncHashes[path] = nil }
        let toCopy = Set(restored).union(result.exitCode == 0 ? pendingHostPaths : [])
        if !toCopy.isEmpty, let sourceDirectory = activeSiteDirectory {
            await copyHostPaths(toCopy.sorted(), siteID: siteID, sourceDirectory: sourceDirectory)
        }
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SiteRuntimePersistenceError.syncFailed(
                detail.isEmpty ? "git pull exited \(result.exitCode)" : detail)
        }
        await logCenter.append(source: source, level: .info, text: "synced host Source/ changes into the guest")
    }

    /// Streams every subsequent state transition (the `SiteRuntime.observe()` requirement),
    /// delegated to the state machine so superseded attempts' settles never appear — only
    /// transitions that actually won their generation check are published.
    public func observe() -> AsyncStream<SiteRuntimeState> {
        stateMachine.observe()
    }

    /// `siteDirectory` is the package's `Source/` directory; it becomes the `file://` repo the
    /// container clones (git is the source of truth, #72). The configured `ref` selects the commit.
    public func start(siteID: String, siteDirectory: URL) async {
        await logCenter.step("start the preview", source: "container:\(siteID)") {
            await startSteps(siteID: siteID, siteDirectory: siteDirectory)
        }
    }

    private func startSteps(siteID: String, siteDirectory: URL) async {
        await teardown()
        let gen = stateMachine.beginStarting(siteID: siteID)
        let suddenTerminationLease = suddenTerminationController.acquire()
        // Scoped to the boot window only (unlike suddenTerminationLease, which outlives it as
        // containerTerminationLease) — released on every exit path below, including success:
        // once .ready/.failed is reached there's no more provisioning work an occluded app could
        // silently stall on. #773.
        let activityLease = beginActivity("Starting local preview for \(siteID)")

        // Wire the container's boot/guest-process output (repo clone, npm install + astro dev, the
        // MCP sidecar, the vsock bridge) into LogCenter under a per-site source tag, live, the same
        // way ContainerDeployExecutor streams exec output — this is the only visibility into what's
        // happening inside the guest during the (historically opaque, see #69) boot window.
        let (lines, continuation) = AsyncStream<(String, LogCenter.Stream)>.makeStream(bufferingPolicy: .unbounded)
        bootLogContinuation = continuation
        let logCenter = self.logCenter
        let source = "container:\(siteID)"
        let drainTask = Task.detached(priority: .utility) {
            for await (line, stream) in lines {
                await logCenter.append(source: source, stream: stream, text: line)
            }
        }
        bootLogDrainTask = drainTask

        // Tears down this attempt's own container and finishes its own (locally-captured, not
        // instance-var) boot log stream. Instance vars aren't used here because by the time an
        // abandoned attempt resumes past a `gen == generation` check, a superseding start()/stop()
        // may already have overwritten `bootLogContinuation`/`bootLogDrainTask` with its own —
        // finishing those would tear down the wrong stream. Actors are reentrant at `await` points,
        // so a superseding call's `teardown()` can run to completion while this attempt is still
        // suspended inside `control.start()`/`connect(...)`, before `activeSiteID` is assigned —
        // `teardown()` alone can't find this attempt's container in that window. Every exit path
        // that discovers it has been superseded must clean up after itself.
        func abandonSupersededAttempt() async {
            try? await control.stop(siteID: siteID)
            suddenTerminationLease.release()
            activityLease.release()
            continuation.finish()
            await drainTask.value
        }

        // #1440: the boot's hydrate step (`npm ci`/`npm install`) is the install verification
        // for any just-applied dependency update, but it runs as a detached guest process —
        // its resolution failure only reaches this actor as a generic serving timeout. Scan
        // the output stream for that evidence so the settled `.failed` names the real problem.
        let installFailureScanner = DependencyInstallFailureScanner()

        var containerStarted = false
        do {
            // The app-owned Worker config (#2081 slice 5): staged into the guest clone so an
            // EmDash site's `astro dev` runs its own Worker. `nil` until the first
            // publish writes it, and for every site that isn't EmDash.
            let packageURL = AnglesitePackage.packageRoot(fromSourceURL: siteDirectory)
            let previewWorkerConfig = CloudflareConfigFile.readForSiteRoot(
                siteDirectory: siteDirectory, configDirectory: AnglesitePackage(url: packageURL).configURL)
            let session = try await control.start(
                siteID: siteID, sourceRepo: siteDirectory, ref: ref,
                previewWorkerConfig: previewWorkerConfig,
                onOutput: { line, stream in
                    installFailureScanner.ingest(line: line)
                    continuation.yield((line, stream))
                })
            containerStarted = true
            guard stateMachine.isCurrent(gen) else { await abandonSupersededAttempt(); return }
            do {
                try await connect(mcpClient, session.mcpURL)
            } catch {
                // Distinguished from other start() failures so friendlyMessage(for:) can point at
                // re-vendoring the local sidecar image instead of surfacing the raw transport
                // error (#1407) — this is exactly where an MCP-protocol mismatch between the app
                // and a stale bundled image surfaces.
                throw LocalContainerError.mcpHandshakeFailed("\(error)")
            }
            guard stateMachine.isCurrent(gen) else { await abandonSupersededAttempt(); return }
            await knowledgeIndex?.rebuild(siteID: siteID, projectRoot: siteDirectory)
            await conventionsEngine?.rebuild(siteID: siteID, projectRoot: siteDirectory)
            guard stateMachine.isCurrent(gen) else {
                await knowledgeIndex?.unload(siteID: siteID)
                await conventionsEngine?.unload(siteID: siteID)
                await abandonSupersededAttempt()
                return
            }
            if let documents = await knowledgeIndex?.documents(siteID: siteID) {
                await semanticRanker?.sync(siteID: siteID, documents: documents)
            }
            guard stateMachine.isCurrent(gen) else {
                await knowledgeIndex?.unload(siteID: siteID)
                await semanticRanker?.unload(siteID: siteID)
                await conventionsEngine?.unload(siteID: siteID)
                await abandonSupersededAttempt()
                return
            }
            loadedKnowledgeSiteID = siteID
            startFileWatcher(siteID: siteID, projectRoot: siteDirectory, generation: gen)
            activeSiteID = siteID
            activeSiteDirectory = siteDirectory
            containerTerminationLease = suddenTerminationLease
            activityLease.release()
            // Local `cf dev` (#708): computed once here, not wired to a live Settings
            // toggle yet (no Workers tab exists to trigger one — #700c). A start failure here
            // degrades to `workersDevURL: nil` rather than failing the whole runtime — cf-
            // dev is an add-on capability, unlike the MCP connection above.
            let workersDevURL = await self.startWorkersDevIfActive(
                siteID: siteID, siteDirectory: siteDirectory, previewURL: session.previewURL)
            // Unlike every earlier `stateMachine.isCurrent(gen)` guard in this method,
            // `activeSiteID`/`activeSiteDirectory`/`containerTerminationLease` are already assigned
            // above by the time this await returns — a superseding stop()/start() during it
            // discovers this attempt's container via the ordinary activeSiteID-based teardown()
            // path and already tears it down (or, in a rapid stop→restart, replaces it) correctly.
            // `settle` itself already no-ops when superseded (gen != generation internally), which
            // is exactly the "just bail" behavior this needs — no explicit guard or
            // `abandonSupersededAttempt()` call required (that helper's own `control.stop(siteID:)`
            // is keyed by siteID, not container instance, so re-issuing it here could stop a BRAND
            // NEW container a later start() has since booted and settled to `.ready` under the same
            // siteID — a real, if narrow, race an unconditional cleanup call here would reintroduce).
            stateMachine.settle(gen: gen, to: .ready(siteID: siteID, url: session.previewURL, workersDevURL: workersDevURL))
        } catch {
            // Finish this attempt's own (locally-captured) boot log stream immediately rather than
            // leaving it for the next start()/stop() call to clean up via teardown() — control.start()
            // has already stopped the container on its own failure paths, so no further guest output
            // can arrive here. Using the local capture, not the instance vars, matters if this attempt
            // was itself superseded while `control.start()` was in flight: a newer attempt may already
            // have overwritten `bootLogContinuation`/`bootLogDrainTask` with its own, and finishing
            // those would tear down the wrong stream.
            continuation.finish()
            await drainTask.value
            if containerStarted {
                try? await control.stop(siteID: siteID)
            }
            suddenTerminationLease.release()
            activityLease.release()
            guard stateMachine.isCurrent(gen) else { return }
            bootLogContinuation = nil
            bootLogDrainTask = nil
            // A dependency-resolution diagnosis from the boot output beats the raw error:
            // when npm printed ERESOLVE evidence, the thrown error is just the downstream
            // serving timeout, and the owner needs the actual cause (#1440).
            let message = installFailureScanner.diagnosis ?? Self.friendlyMessage(for: error)
            stateMachine.settle(gen: gen, to: .failed(siteID: siteID, message: message))
        }
    }

    /// Tear down the running container and return to `.idle`. Intentionally fire-and-forget at the
    /// callsite: queued `readabilityHandler`s on the vsock proxy may still fire after teardown but
    /// are idempotent; in-flight bytes are not drained by design.
    public func stop() async {
        let gen = stateMachine.beginAttempt()
        await teardown()
        // Actors are reentrant, so a start()/stop() issued while teardown() was suspended has
        // superseded this stop and owns the state now — emitting `.idle` here would clobber its
        // `.starting`/`.ready` (the rapid Stop → Restart race, PR #542 review): the UI would show
        // the boot spinner forever while the dev server is actually running.
        stateMachine.settle(gen: gen, to: .idle)
    }

    /// `SiteRuntime.suspend()` conformance: pauses the container instead of tearing it down (see
    /// `LocalContainerControl.suspend(siteID:)`). Otherwise identical to `stop()` — the MCP client
    /// still disconnects and the knowledge/semantic/conventions indexes still unload, exactly as a
    /// cold boot's `start()` already re-establishes them, since a resumed VM gets a fresh MCP HTTP
    /// connection (the old one's underlying vsock proxy no longer exists — Task 5 re-dials a new
    /// one on resume) rather than a preserved one.
    public func suspend() async {
        let gen = stateMachine.beginAttempt()
        await teardown(suspending: true)
        stateMachine.settle(gen: gen, to: .idle)
    }

    // MARK: Internals

    private func teardown(suspending: Bool = false) async {
        // Snapshot-and-clear all bookkeeping before the first suspension: actors are reentrant,
        // so a superseding start()'s/stop()'s teardown can interleave while this one is suspended,
        // and a successful boot from a superseding start() can complete and install fresh
        // bookkeeping before this teardown resumes. Clearing first means each resource is stopped
        // by exactly one teardown, and a straggling teardown can't stop the newer boot's
        // container, kill its file watcher, or finish its live boot-log stream (PR #542 review).
        stopFileWatcher()
        let knowledgeSiteID = loadedKnowledgeSiteID
        loadedKnowledgeSiteID = nil
        let containerSiteID = activeSiteID
        activeSiteID = nil
        activeSiteDirectory = nil
        let containerTerminationLease = self.containerTerminationLease
        self.containerTerminationLease = nil
        let bootLogContinuation = self.bootLogContinuation
        let bootLogDrainTask = self.bootLogDrainTask
        self.bootLogContinuation = nil
        self.bootLogDrainTask = nil

        await mcpClient.stop()
        if let siteID = knowledgeSiteID {
            await knowledgeIndex?.unload(siteID: siteID)
            await semanticRanker?.unload(siteID: siteID)
            await conventionsEngine?.unload(siteID: siteID)
        }
        if let id = containerSiteID {
            if suspending {
                try? await control.suspend(siteID: id)
            } else {
                try? await control.stop(siteID: id)
            }
            // Explicit, not just supervisor-event-driven: the fake controls in tests never emit
            // .stopped, and a real teardown must never leave a stale row either way (#699).
            workersDevURLs[id] = nil
            previewRunsWorker.remove(id)
            await statusCenter.remove(siteID: id)
        }
        containerTerminationLease?.release()
        // Stop the container first (above) so no more guest output can arrive, then finish the
        // stream and await the drain so already-buffered lines land in LogCenter — mirrors
        // `ContainerDeployExecutor`'s finish-then-await-drain discipline.
        bootLogContinuation?.finish()
        await bootLogDrainTask?.value
    }

    private func startFileWatcher(siteID: String, projectRoot: URL, generation gen: Int) {
        // Always on: besides the indexes, the watcher carries edits made outside Anglesite into the
        // guest so the preview shows them (#2242).
        stopFileWatcher()  // defensive: never orphan a running watcher if called while one is active
        hostSyncHashes = [:]
        lastSavedEdit = nil
        pendingHostPaths = []
        let watcher = makeFileWatcher()
        do {
            try watcher.start(root: projectRoot) { [weak self] batch in
                Task { await self?.applyFileChanges(batch, siteID: siteID, projectRoot: projectRoot, generation: gen) }
            }
            fileWatcher = watcher
        } catch {
            // Best-effort: stale index is acceptable; the container reindexes on next open. This
            // runtime has no LogCenter, so surface the failure in debug builds at least.
            #if DEBUG
            print("LocalContainerSiteRuntime: file watcher unavailable for \(siteID): \(error)")
            #endif
        }
    }

    private func stopFileWatcher() {
        fileWatcher?.stop()
        fileWatcher = nil
    }

    private func acquirePersistenceSlot() async {
        if !persistenceInProgress {
            persistenceInProgress = true
            return
        }
        await withCheckedContinuation { persistenceWaiters.append($0) }
    }

    private func releasePersistenceSlot() {
        if persistenceWaiters.isEmpty {
            persistenceInProgress = false
        } else {
            persistenceWaiters.removeFirst().resume()
        }
    }

    private func applyFileChanges(_ batch: FileChangeBatch, siteID: String, projectRoot: URL, generation gen: Int) async {
        guard stateMachine.isCurrent(gen) else { return }
        if let knowledgeIndex {
            await KnowledgeReindex.apply(batch, to: knowledgeIndex, ranker: semanticRanker, siteID: siteID, projectRoot: projectRoot)
        }
        if let conventionsEngine {
            await Self.applyToConventions(batch, engine: conventionsEngine, siteID: siteID, projectRoot: projectRoot)
        }
        await syncHostChanges(batch, siteID: siteID, sourceDirectory: projectRoot, generation: gen)
        // A stop()/site-switch may have superseded us during the apply above; if so, drop anything
        // we re-added for a site this runtime no longer owns — mirroring populateSharedIndexes'
        // post-await unload discipline.
        guard stateMachine.isCurrent(gen) else {
            await knowledgeIndex?.unload(siteID: siteID)
            await semanticRanker?.unload(siteID: siteID)
            await conventionsEngine?.unload(siteID: siteID)
            return
        }
    }

    /// Carries one watcher batch of host `Source/` changes into the guest (#2242) — see
    /// `HostSourceSync`. Holds the persistence slot, so it never interleaves with `persistEdit` or
    /// `syncFromHost`. Writes the app makes itself (a persisted editor edit landing on the host)
    /// come back through the watcher too, and are no-ops here: the guest already has those bytes.
    private func syncHostChanges(_ batch: FileChangeBatch, siteID: String, sourceDirectory: URL, generation gen: Int) async {
        guard let paths = HostSourceSync.relevantPaths(in: batch, sourceDirectory: sourceDirectory) else {
            await logCenter.append(
                source: "container:\(siteID):host-sync", level: .warn,
                text: "many files changed outside Anglesite at once; the preview will show them after the site is reopened")
            return
        }
        guard !paths.isEmpty || !pendingHostPaths.isEmpty else { return }

        await acquirePersistenceSlot()
        defer { releasePersistenceSlot() }
        guard stateMachine.isCurrent(gen), activeSiteID == siteID else { return }
        let toCopy = Set(paths).union(pendingHostPaths)
        guard !toCopy.isEmpty else { return }
        await copyHostPaths(Array(toCopy), siteID: siteID, sourceDirectory: sourceDirectory)
    }

    /// Runs one `HostSourceSync` for `paths` and logs what happened. The caller holds the
    /// persistence slot. Keeps `hostSyncHashes` and `pendingHostPaths` current.
    private func copyHostPaths(_ paths: [String], siteID: String, sourceDirectory: URL) async {
        let source = "container:\(siteID):host-sync"
        let control = self.control
        let logCenter = self.logCenter
        let outcome: HostSourceSync.Outcome
        do {
            outcome = try await HostSourceSync.run(
                paths: paths.sorted(), sourceDirectory: sourceDirectory, lastSynced: hostSyncHashes, lastSaved: lastSavedEdit
            ) { argv in
                try await control.exec(
                    siteID: siteID, argv: argv, environment: [:],
                    workingDirectory: HostSourceSync.guestWorkingDirectory,
                    onOutput: { line, stream in
                        // Script stdout is data, not log; git's own messages arrive on stderr.
                        guard stream == .stderr else { return }
                        Task { await logCenter.append(source: source, stream: .stderr, text: line) }
                    })
            }
        } catch {
            await logCenter.append(source: source, level: .warn, text: "couldn't check the preview's copy: \(error)")
            return
        }
        hostSyncHashes = outcome.lastSynced

        if outcome.skippedUnsavedGuestWork {
            pendingHostPaths.formUnion(paths)
            await logCenter.append(
                source: source, level: .warn,
                text: "files changed outside Anglesite (\(paths.sorted().joined(separator: ", "))), but the editor has changes not saved to your site yet; the preview shows them once those are saved")
            return
        }
        pendingHostPaths.subtract(paths)
        if let failure = outcome.catchUpFailure {
            await logCenter.append(
                source: source, level: .warn,
                text: "couldn't bring the preview up to date with changes committed outside Anglesite: \(failure)")
        }
        if !outcome.written.isEmpty || !outcome.deleted.isEmpty {
            let changed = (outcome.written + outcome.deleted).joined(separator: ", ")
            await logCenter.append(source: source, level: .info, text: "showing changes made outside Anglesite: \(changed)")
        }
        for path in outcome.conflicts {
            await logCenter.append(
                source: source, level: .warn,
                text: "\(path) changed outside Anglesite while the editor was also changing it; the preview keeps the editor's version")
        }
        for path in outcome.unsafe {
            await logCenter.append(
                source: source, level: .warn,
                text: "not showing \(path) in the preview: it's a link to somewhere else, and only files inside the site are copied")
        }
        for path in outcome.tooLarge {
            await logCenter.append(source: source, level: .warn, text: "\(path) is too large to show in the preview until the site is reopened")
        }
        for path in outcome.failed {
            await logCenter.append(source: source, level: .warn, text: "couldn't copy \(path) into the preview")
        }
    }

    /// Mirrors `KnowledgeReindex.apply`'s batch-translation logic for `ProjectConventionsEngine`.
    /// Kept as a small static helper (not a shared type with `KnowledgeReindex`) since the two
    /// indexes have different upsert/remove signatures and no shared ranker to keep in sync.
    private static func applyToConventions(
        _ batch: FileChangeBatch, engine: ProjectConventionsEngine, siteID: String, projectRoot: URL
    ) async {
        if batch.needsFullRescan {
            await engine.rebuild(siteID: siteID, projectRoot: projectRoot)
            return
        }
        var seen = Set<String>()
        for url in batch.paths {
            guard let relativePath = SiteIndexPaths.relativePOSIXPath(of: url, under: projectRoot),
                  !SiteIndexPaths.isSkipped(relativePath: relativePath),
                  seen.insert(relativePath).inserted
            else { continue }
            if FileManager.default.fileExists(atPath: url.path) {
                await engine.upsertFile(siteID: siteID, projectRoot: projectRoot, relativePath: relativePath)
            } else {
                await engine.removeFile(siteID: siteID, relativePath: relativePath)
            }
        }
    }

    /// The `.failed` message for a boot error. Technical, not owner copy: the shells classify it
    /// with `OwnerPhrasing.previewKind(for:)` and show it only under Show Details (#2292). Each
    /// opener is a `PreviewFailureText` constant, so the classification can't drift.
    static func friendlyMessage(for error: Error) -> String {
        switch error {
        case LocalContainerError.virtualizationUnavailable:
            return "\(PreviewFailureText.virtualizationUnavailable) — using the remote runtime instead."
        case LocalContainerError.imageUnavailable(let m):
            return "\(PreviewFailureText.imageUnavailable): \(m)"
        case LocalContainerError.imageDownloadFailed(let m):
            return "\(PreviewFailureText.imageDownloadFailed): \(m)"
        case LocalContainerError.runtimeMissing(let m):
            return "\(PreviewFailureText.runtimeUnavailable): \(m)"
        case LocalContainerError.blockedByOrganization(let m):
            return "\(PreviewFailureText.blockedByOrganization): \(m)"
        case LocalContainerError.bootFailed(let m):
            return "\(PreviewFailureText.localStartFailed): \(m)"
        case LocalContainerError.cloneFailed(let m):
            return "\(PreviewFailureText.cloneFailed): \(m)"
        case LocalContainerError.mcpHandshakeFailed(let m):
            return "\(PreviewFailureText.handshakeFailed) (\(m)). If you're developing "
                + "this app, the bundled container image may be out of date for this build's MCP "
                + "protocol — run scripts/vendor-container-image.sh to rebuild it."
        default:
            return "\(PreviewFailureText.localStartFailed): \(error)"
        }
    }
}
#endif
