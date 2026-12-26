import AnglesiteTestSupport
import Foundation
import Synchronization
import Testing
@testable import AnglesiteCore

/// A publish that a paired iPhone or iPad asks for, from the helper's request to the app's answer
/// (#1432). `.timeLimit`: see #1349.
@Suite("Publish from an iPhone or iPad (#1432)", .timeLimit(.minutes(1)))
struct RemotePublishTests {
    /// Publishes nothing: answers with `result`, after it reported its steps and output.
    private struct FakeOperations: SiteOperationsService {
        var known: SiteStore.Site? = RemotePublishTests.site
        var earlier: EarlierVersionOnShow?
        var result = DeployCommand.Result.succeeded(url: RemotePublishTests.address, duration: 1)
        var logCenter = LogCenter()
        var published = Counter()
        /// Holds the publish until its task is canceled.
        var waitsForStop = false

        func site(id: String) async -> SiteStore.Site? { known?.id == id ? known : nil }
        func earlierVersionOnShow(site: SiteStore.Site) async -> EarlierVersionOnShow? { earlier }
        func publishChanges(site: SiteStore.Site) async -> PublishChanges? { nil }
        func deploy(site: SiteStore.Site, onProgress: ProgressHandler?) async -> DeployCommand.Result {
            published.add()
            onProgress?(.deployBuilding)
            await logCenter.append(source: "deploy:\(site.id):build", stream: .stdout, text: "built 3 pages")
            await logCenter.append(source: "mcp", stream: .stdout, text: "not about the publish")
            await logCenter.append(source: "deploy:\(site.id)", stream: .stderr, text: "a warning")
            if waitsForStop {
                try? await Task.sleep(for: .seconds(60)) // sleep-is-subject: a publish that only its cancellation ends
                return .failed(reason: PublishCancellation.canceledReason, exitCode: nil)
            }
            return result
        }
        func backup(site: SiteStore.Site, onProgress: ProgressHandler?) async -> BackupCommand.Result {
            .failed(reason: "not used", exitCode: nil)
        }
        func audit(site: SiteStore.Site, onProgress: ProgressHandler?) async -> AuditCommand.Result {
            .failed(reason: "not used", exitCode: nil, logTail: [])
        }
        func provisionSocialWorker(site: SiteStore.Site) async -> SocialWorkerProvisionCommand.Result {
            .failed(reason: "not used", exitCode: nil, resources: .init())
        }
    }

    private final class Counter: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func add() { count.withLock { $0 += 1 } }
    }

    private final class Updates: Sendable {
        private let list = Mutex<[RemotePublishUpdate]>([])
        var all: [RemotePublishUpdate] { list.withLock { $0 } }
        func add(_ update: RemotePublishUpdate) { list.withLock { $0.append(update) } }
    }

    private static let address = URL(string: "https://example.com")!
    private static let site = SiteStore.Site(
        id: "site-1", name: "Pullets", packageURL: URL(fileURLWithPath: "/tmp/Pullets.anglesite"),
        isValid: true, missingSentinels: [])

    /// A registry in which the site is open and ready.
    private static func openRegistry() -> OpenSitePublisherRegistry {
        let registry = OpenSitePublisherRegistry()
        _ = registry.register({ _ in nil }, for: site.id)
        return registry
    }

    private func runner(
        _ operations: FakeOperations, openSites: OpenSitePublisherRegistry = openRegistry(),
        readyTimeout: Duration = .seconds(20), openSite: @escaping RemotePublishRunner.SiteOpener = { _ in }
    ) -> RemotePublishRunner {
        RemotePublishRunner(
            operations: operations, openSites: openSites, logCenter: operations.logCenter,
            readyTimeout: readyTimeout, pollInterval: .milliseconds(5), openSite: openSite)
    }

    private func request(replacesEarlierVersion: Bool = false, at date: Date = .now) -> RemotePublishRequest {
        RemotePublishRequest(siteID: Self.site.id, replacesEarlierVersion: replacesEarlierVersion, requestedAt: date)
    }

    // MARK: - The publish

    @Test("sends the steps and the publish's own output, then the address")
    func publishes() async {
        let updates = Updates()
        let outcome = await runner(FakeOperations()).run(request()) { updates.add($0) }

        #expect(outcome == .published(address: Self.address))
        #expect(updates.all.contains(.step(phase: OperationProgress.deployBuilding.phase)))
        let log = updates.all.filter { if case .log = $0 { true } else { false } }
        #expect(log == [.log(text: "built 3 pages", isError: false), .log(text: "a warning", isError: true)])
    }

    @Test("asks before it replaces an earlier version, and publishes once the owner agreed")
    func asksAboutEarlierVersion() async {
        var operations = FakeOperations()
        let earlier = EarlierVersionOnShow(publishedAt: Date(timeIntervalSince1970: 0), newerWorkConfirmed: true)
        operations.earlier = earlier

        let asked = await runner(operations).run(request()) { _ in }
        #expect(asked == .needsAnswer(question: earlier.confirmation(siteName: "Pullets")))
        #expect(operations.published.value == 0)

        let agreed = await runner(operations).run(request(replacesEarlierVersion: true)) { _ in }
        #expect(agreed == .published(address: Self.address))
    }

    @Test("a publish that the safety check stopped lists what to fix")
    func listsFindings() async {
        var operations = FakeOperations()
        let failure = PreDeployCheck.ScanFailure(
            category: .piiEmail, message: "An email address is on a page.", file: "dist/index.html",
            remediation: "Remove it.")
        operations.result = .blocked(failures: [failure], warnings: [])

        let outcome = await runner(operations).run(request()) { _ in }
        #expect(outcome == .notPublished(
            reason: SiteOperations.dialog(forDeploy: operations.result),
            findings: [.init(
                message: "An email address is on a page.", file: "dist/index.html", remediation: "Remove it.")]))
    }

    @Test("sends no more findings than fit in one message")
    func limitsFindings() async {
        var operations = FakeOperations()
        let failure = PreDeployCheck.ScanFailure(
            category: .piiEmail, message: "An email address is on a page.", file: "dist/index.html",
            remediation: "Remove it.")
        operations.result = .blocked(failures: Array(repeating: failure, count: 300), warnings: [])
        guard case .notPublished(let reason, let findings) = await runner(operations).run(
            request(), onUpdate: { _ in })
        else {
            Issue.record("expected a stopped publish")
            return
        }
        #expect(findings.count == RemotePublishRunner.findingLimit)
        #expect(reason.contains("300"))
    }

    @Test("doesn't say that nothing was published when that isn't sure", arguments: [
        "cf deploy exited successfully (code 0), but no deployed URL could be found in its output — the deploy likely succeeded; check the deploy log for the URL",
        "cf deploy was terminated",
    ])
    func unconfirmed(reason: String) async {
        var operations = FakeOperations()
        operations.result = .failed(reason: reason, exitCode: nil)
        #expect(await runner(operations).run(request()) { _ in }
            == .unconfirmed(reason: SiteOperations.dialog(forDeploy: operations.result)))
    }

    @Test("a site this Mac doesn't know isn't published")
    func unknownSite() async {
        var operations = FakeOperations()
        operations.known = nil
        guard case .notPublished = await runner(operations).run(request(), onUpdate: { _ in }) else {
            Issue.record("expected a refusal")
            return
        }
        #expect(operations.published.value == 0)
    }

    @Test("opens the site's window, and waits until its preview runs")
    func opensTheSite() async {
        let registry = OpenSitePublisherRegistry()
        let looks = Counter()
        let outcome = await runner(FakeOperations(), openSites: registry) { siteID in
            _ = registry.register({ _ in nil }, isReady: {
                looks.add()
                return looks.value > 2
            }, for: siteID)
        }.run(request()) { _ in }
        #expect(outcome == .published(address: Self.address))
        #expect(looks.value == 3)
    }

    @Test("gives up when the site never starts")
    func siteNeverStarts() async {
        let operations = FakeOperations()
        let outcome = await runner(
            operations, openSites: OpenSitePublisherRegistry(), readyTimeout: .milliseconds(20)
        ).run(request()) { _ in }
        guard case .notPublished = outcome else {
            Issue.record("expected a refusal, got \(outcome)")
            return
        }
        #expect(operations.published.value == 0)
    }

    @Test("one long line goes in pieces that together are the line")
    func splitsLongLines() {
        let line = String(repeating: "é", count: RemotePublishRunner.longestLogPiece)
        let pieces = RemotePublishRunner.pieces(of: line)
        #expect(pieces.count > 1)
        #expect(pieces.joined() == line)
        #expect(pieces.allSatisfy { $0.utf8.count <= RemotePublishRunner.longestLogPiece })
        #expect(RemotePublishRunner.pieces(of: "") == [""])
    }

    // MARK: - Between the helper and the app

    private func withMailbox(_ body: (RemotePublishMailbox) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("remote-publish-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(RemotePublishMailbox(directory: directory))
    }

    private func inbox(_ mailbox: RemotePublishMailbox, _ runner: RemotePublishRunner) -> RemotePublishInbox {
        RemotePublishInbox(
            mailbox: mailbox, watcher: UnavailableFileWatcher(), logCenter: LogCenter(),
            stopPollInterval: .milliseconds(5)
        ) { await runner.run($0, onUpdate: $1) }
    }

    private func collect(_ updates: AsyncStream<RemotePublishUpdate>) async -> [RemotePublishUpdate] {
        var all: [RemotePublishUpdate] = []
        for await update in updates { all.append(update) }
        return all
    }

    @Test("the app takes a waiting request, and the helper reads everything up to the end")
    func passesThroughTheMailbox() async throws {
        try await withMailbox { mailbox in
            let request = request()
            try mailbox.submit(request)
            await inbox(mailbox, runner(FakeOperations())).start()

            let updates = await collect(mailbox.updates(for: request.id, pollInterval: .milliseconds(5)))
            #expect(updates.last == .finished(.published(address: Self.address)))
            #expect(updates.contains(.log(text: "built 3 pages", isError: false)))
            #expect(mailbox.waitingRequests().isEmpty)
        }
    }

    @Test("Stop reaches the publish")
    func stops() async throws {
        try await withMailbox { mailbox in
            var operations = FakeOperations()
            operations.waitsForStop = true
            let request = request()
            try mailbox.submit(request)
            await inbox(mailbox, runner(operations)).start()
            try await waitUntil("the publish started") { operations.published.value == 1 }

            mailbox.requestStop(request.id)
            let updates = await collect(mailbox.updates(for: request.id, pollInterval: .milliseconds(5)))
            #expect(updates.last == .finished(.stopped))
        }
    }

    @Test("only one process takes a request")
    func oneOwner() async throws {
        try await withMailbox { mailbox in
            let request = request()
            try mailbox.submit(request)
            #expect(mailbox.waitingRequests().map(\.id) == [request.id])
            #expect(mailbox.claim(request.id))
            #expect(!mailbox.claim(request.id))
            #expect(mailbox.waitingRequests().isEmpty)
        }
    }

    @Test("an old request is never carried out")
    func oldRequest() async throws {
        try await withMailbox { mailbox in
            try mailbox.submit(request(at: .now.addingTimeInterval(-RemotePublishMailbox.answerDeadline - 1)))
            #expect(mailbox.waitingRequests().isEmpty)
        }
    }

    @Test("a request that no app takes is withdrawn, so a late app can't publish it")
    func nobodyAnswers() async throws {
        try await withMailbox { mailbox in
            let request = request()
            try mailbox.submit(request)
            let updates = await collect(
                mailbox.updates(for: request.id, pollInterval: .milliseconds(5), deadline: .milliseconds(20)))
            #expect(updates == [
                .finished(.notPublished(reason: RemotePublishMailbox.notAnsweredReason, findings: []))
            ])
            #expect(mailbox.waitingRequests().isEmpty)
        }
    }

    @Test("says so when the app ends in the middle of a publish")
    func appEnds() async throws {
        try await withMailbox { mailbox in
            let request = request()
            try mailbox.submit(request)
            #expect(mailbox.claim(request.id))
            mailbox.journal(for: request.id).append(.step(phase: "building"))
            let updates = await collect(
                mailbox.updates(for: request.id, pollInterval: .milliseconds(5), isAlive: { _ in false }))
            #expect(updates == [
                .step(phase: "building"),
                .finished(.unconfirmed(reason: RemotePublishMailbox.appEndedReason)),
            ])
        }
    }

    @Test("removes what a lost connection left behind, after a day")
    func removesOldRequests() async throws {
        try await withMailbox { mailbox in
            let request = request()
            try mailbox.submit(request)
            mailbox.removeOldRequests()
            #expect(mailbox.waitingRequests().count == 1)
            mailbox.removeOldRequests(now: .now.addingTimeInterval(2 * 24 * 60 * 60))
            #expect(!FileManager.default.fileExists(atPath: mailbox.directory.appendingPathComponent(request.id).path))
        }
    }
}
