import Foundation

/// Carries out one publish that a paired iPhone or iPad asked for (#1432), in the app.
///
/// It publishes through ``SiteOperationsService/deploy(site:onProgress:)``, as Siri and Shortcuts do
/// (#2616), so the publish runs in the site's window with everything Publish Site checks first. No
/// one may be at the Mac, so it opens the window itself, and sends the one question that Siri asks
/// back to the device.
public struct RemotePublishRunner: Sendable {
    /// Opens the site's window, without waiting for its preview.
    public typealias SiteOpener = @Sendable (_ siteID: String) async -> Void

    /// Longest piece of one output line that is sent as one update. A data channel refuses a message
    /// that is too large, and one minified line of build output can be.
    static let longestLogPiece = 16_000

    /// Most findings that are sent. They go in one message, which a data channel refuses when it is
    /// too large, and a site can have one problem on hundreds of pages.
    static let findingLimit = 50

    private let operations: any SiteOperationsService
    private let openSites: OpenSitePublisherRegistry
    private let logCenter: LogCenter
    private let openSite: SiteOpener
    private let readyTimeout: Duration
    private let pollInterval: Duration

    /// Creates a runner.
    ///
    /// - Parameters:
    ///   - operations: Publishes the site. The app passes one that publishes in `openSites`.
    ///   - openSites: The open windows that can publish.
    ///   - logCenter: Where the publish writes its output.
    ///   - readyTimeout: How long the site's window has to open and start its preview.
    ///   - pollInterval: How often to look whether it has.
    ///   - openSite: Opens the site's window.
    public init(
        operations: any SiteOperationsService,
        openSites: OpenSitePublisherRegistry = .shared,
        logCenter: LogCenter = .shared,
        readyTimeout: Duration = .seconds(300),
        pollInterval: Duration = .seconds(1),
        openSite: @escaping SiteOpener
    ) {
        self.operations = operations
        self.openSites = openSites
        self.logCenter = logCenter
        self.readyTimeout = readyTimeout
        self.pollInterval = pollInterval
        self.openSite = openSite
    }

    /// Publishes the site that `request` names. Cancel the task to stop the publish: that takes
    /// effect only while nothing has gone online, and the outcome says whether it did.
    ///
    /// - Parameters:
    ///   - request: What the device asked for.
    ///   - onUpdate: Gets each step and each line of output, before this returns.
    /// - Returns: How the publish ended.
    public func run(
        _ request: RemotePublishRequest, onUpdate: @escaping @Sendable (RemotePublishUpdate) -> Void
    ) async -> RemotePublishOutcome {
        guard let site = await operations.site(id: request.siteID) else {
            return .notPublished(
                reason: "Anglesite on your Mac doesn't know this site. Open the site there once, then publish again.",
                findings: [])
        }
        if !request.replacesEarlierVersion, let earlier = await operations.earlierVersionOnShow(site: site) {
            return .needsAnswer(question: earlier.confirmation(siteName: site.name))
        }
        switch await waitUntilReady(siteID: site.id) {
        case .ready: break
        case .stopped: return .stopped
        case .timedOut:
            return .notPublished(
                reason: "\(site.name) didn't start on your Mac, so nothing was published. Open it in Anglesite on your Mac to see why.",
                findings: [])
        }

        // Subscribed before the publish starts, so that its first lines aren't missed.
        let sources = DeployCoordinator.deployLogSources(siteID: site.id)
        let subscription = await logCenter.subscribe()
        let log = Task {
            for await line in subscription.stream where sources.contains(line.source) {
                for piece in Self.pieces(of: line.text) {
                    onUpdate(.log(text: piece, isError: line.stream == .stderr))
                }
            }
        }
        let result = await operations.deploy(site: site) { progress in
            onUpdate(.step(phase: progress.phase))
        }
        subscription.cancel()
        await log.value
        return Self.outcome(of: result)
    }

    private enum Readiness { case ready, stopped, timedOut }

    private func waitUntilReady(siteID: String) async -> Readiness {
        if Task.isCancelled { return .stopped }
        if await openSites.isReady(siteID: siteID) { return .ready }
        if !openSites.isOpen(siteID: siteID) { await openSite(siteID) }
        let giveUp = ContinuousClock.now + readyTimeout
        while ContinuousClock.now < giveUp {
            // Throws only when the owner pressed Stop.
            guard (try? await Task.sleep(for: pollInterval)) != nil else { return .stopped }
            if await openSites.isReady(siteID: siteID) { return .ready }
        }
        return .timedOut
    }

    /// `text` in pieces that fit in one message each. An empty line stays one empty piece.
    static func pieces(of text: String) -> [String] {
        guard text.utf8.count > longestLogPiece else { return [text] }
        var pieces: [String] = []
        var rest = text[...]
        while !rest.isEmpty {
            // Characters, not bytes, so that no character is cut in two. The quarter leaves room for
            // characters of up to four bytes.
            let piece = rest.prefix(longestLogPiece / 4)
            pieces.append(String(piece))
            rest = rest[piece.endIndex...]
        }
        return pieces
    }

    /// What the device is told about `result`, in the sentences that Siri and Shortcuts use.
    static func outcome(of result: DeployCommand.Result) -> RemotePublishOutcome {
        switch result {
        case .succeeded(let url, _):
            return .published(address: url)
        case .failed(PublishCancellation.canceledReason, _):
            return .stopped
        case .blocked(let failures, _):
            return .notPublished(
                reason: SiteOperations.dialog(forDeploy: result),
                findings: failures.prefix(findingLimit).map {
                    RemotePublishFinding(message: $0.message, file: $0.file, remediation: $0.remediation)
                })
        case .failed(let reason, _) where [.publishUnconfirmed, .publishInterrupted]
            .contains(OwnerPhrasing.operationKind(for: reason)):
            return .unconfirmed(reason: SiteOperations.dialog(forDeploy: result))
        case .workerNameConflict, .domainConfigDrift, .failed:
            return .notPublished(reason: SiteOperations.dialog(forDeploy: result), findings: [])
        }
    }
}

/// Watches the ``RemotePublishMailbox`` in the app and carries out what arrives (#1432).
public actor RemotePublishInbox {
    /// Carries out one request, as ``RemotePublishRunner/run(_:onUpdate:)`` does.
    public typealias Runner = @Sendable (
        _ request: RemotePublishRequest, _ onUpdate: @escaping @Sendable (RemotePublishUpdate) -> Void
    ) async -> RemotePublishOutcome

    private let mailbox: RemotePublishMailbox
    private let watcher: any SiteFileWatching
    private let logCenter: LogCenter
    private let stopPollInterval: Duration
    private let run: Runner

    /// Creates an inbox that does nothing until ``start()``.
    ///
    /// - Parameters:
    ///   - mailbox: Where requests arrive.
    ///   - watcher: Tells when something changed there.
    ///   - logCenter: Where a request and its end are noted.
    ///   - stopPollInterval: How often to look for the owner's Stop during a publish.
    ///   - run: Carries out one request.
    public init(
        mailbox: RemotePublishMailbox,
        watcher: any SiteFileWatching = PlatformFileWatcher.make(),
        logCenter: LogCenter = .shared,
        stopPollInterval: Duration = .milliseconds(500),
        run: @escaping Runner
    ) {
        self.mailbox = mailbox
        self.watcher = watcher
        self.logCenter = logCenter
        self.stopPollInterval = stopPollInterval
        self.run = run
    }

    /// Starts to watch, and takes what is already waiting: the helper opens the app because of it.
    public func start() async {
        do {
            try FileManager.default.createDirectory(at: mailbox.directory, withIntermediateDirectories: true)
            try watcher.start(root: mailbox.directory) { [weak self] _ in
                Task { await self?.checkNow() }
            }
        } catch {
            await logCenter.append(
                source: "remote-publish", stream: .stderr,
                text: "can't watch for publishes from an iPhone or iPad: \(error)")
        }
        mailbox.removeOldRequests()
        checkNow()
    }

    /// Takes every waiting request.
    public func checkNow() {
        for request in mailbox.waitingRequests() where mailbox.claim(request.id) {
            Task { await self.carryOut(request) }
        }
    }

    private func carryOut(_ request: RemotePublishRequest) async {
        let journal = mailbox.journal(for: request.id)
        await logCenter.append(
            source: "remote-publish", stream: .stdout, text: "an iPhone or iPad asked to publish site \(request.siteID)")
        let publish = Task { [run] in
            await run(request) { journal.append($0) }
        }
        let stop = Task { [mailbox, stopPollInterval] in
            while !Task.isCancelled {
                if mailbox.stopRequested(request.id) { return publish.cancel() }
                try? await Task.sleep(for: stopPollInterval)
            }
        }
        let outcome = await publish.value
        stop.cancel()
        journal.append(.finished(outcome))
    }
}
