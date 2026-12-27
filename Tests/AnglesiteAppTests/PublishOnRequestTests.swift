import Foundation
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// A container that runs every step at once and prints nothing useful, and counts the steps.
/// After ``holdSteps()``, a step runs until its task is canceled.
private actor StepCountingContainerControl: LocalContainerControl {
    private(set) var steps = 0
    private var held: AsyncStream<Void>?
    private var holder: AsyncStream<Void>.Continuation?

    func holdSteps() {
        (held, holder) = AsyncStream.makeStream(of: Void.self)
    }

    func start(
        siteID: String, sourceRepo: URL, ref: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> LocalContainerSession {
        throw LocalContainerError.virtualizationUnavailable
    }
    func stop(siteID: String) async throws {}
    func startWorkersDev(
        siteID: String, workers: [WorkerDescriptor],
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> URL { throw LocalContainerError.virtualizationUnavailable }
    func stopWorkersDev(siteID: String) async throws {}
    func exec(
        siteID: String, argv: [String], environment: [String: String], workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> ContainerExecResult {
        steps += 1
        if let held {
            for await _ in held {}   // ends when the task is canceled
            try Task.checkCancellation()
        }
        return ContainerExecResult(exitCode: 0, stdout: "", stderr: "")
    }
    func execInteractive(
        siteID: String, argv: [String], environment: [String: String], workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> InteractiveExecHandle {
        InteractiveExecHandle(write: { _ in }, terminate: {})
    }
}

/// The window's side of a publish or a site check from Siri, Shortcuts or AppleScript (#2616).
/// `DeployModelTests` covers the publish itself. `.timeLimit`: see #1349.
@Suite("Publish and check on request (#2616)", .timeLimit(.minutes(1)))
@MainActor
struct PublishOnRequestTests {
    @Test("the window answers for its open site until it stops, without asking anything")
    func answersForItsSite() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("publish-on-request-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let packageURL = root.appendingPathComponent("Test.anglesite", isDirectory: true)
        _ = try AnglesitePackage.createSkeleton(at: packageURL, displayName: "Test")
        let site = SiteStore.Site(
            id: "open", name: "Test", packageURL: packageURL, isValid: true, missingSentinels: [])

        let model = SiteWindowModel(
            contentGraph: SiteContentGraph(),
            knowledgeIndex: SiteKnowledgeIndex(),
            semanticRanker: nil,
            conventionsEngine: ProjectConventionsEngine(),
            runtimeFactory: NeverStartedSiteRuntimeFactory(),
            contentIndexerStore: ContentIndexerStore())
        // Not signed in, so the publish stops before it needs a container.
        model.deploy = DeployModel(logCenter: LogCenter(), tokenAvailabilityOverride: { false })
        model.site = site
        let registry = OpenSitePublisherRegistry()
        model.startAnsweringRequests(for: site.id, in: registry)
        // The preview never starts here, so a publish from an iPhone waits (#1432).
        #expect(registry.isOpen(siteID: site.id))
        #expect(await !registry.isReady(siteID: site.id))

        let answer = await registry.publish(siteID: site.id, onProgress: nil)
        #expect(answer == .failed(reason: DeployModel.NotReady.signInMissing.ownerReason, exitCode: nil))
        let tokenPromptPresented = model.deploy.tokenPromptPresented
        #expect(!tokenPromptPresented)

        // The preview never started here, so there's no container to check the site in.
        let checked = await registry.check(siteID: site.id, onProgress: nil)
        #expect(checked == .failed(reason: AuditModel.notReadyReason, exitCode: nil, logTail: []))

        // Publish Site waits for the owner to sign in. Their answer starts it, so no check may run.
        model.deploy.tokenPromptPresented = true
        let checkedWhileAsking = await registry.check(siteID: site.id, onProgress: nil)
        #expect(checkedWhileAsking == .failed(reason: AuditModel.publishWaitingReason, exitCode: nil, logTail: []))
        model.deploy.tokenPromptPresented = false

        // The window now shows another site, but the old registration is still there.
        model.site = SiteStore.Site(
            id: "another", name: "Another", packageURL: packageURL, isValid: true, missingSentinels: [])
        #expect(await registry.publish(siteID: site.id, onProgress: nil) == nil)
        #expect(await registry.check(siteID: site.id, onProgress: nil) == nil)

        model.site = site
        model.stopAnsweringRequests()
        #expect(!registry.isOpen(siteID: site.id))
        #expect(await registry.publish(siteID: site.id, onProgress: nil) == nil)
        #expect(await registry.check(siteID: site.id, onProgress: nil) == nil)
    }

    @Test("a check asked for outside the window runs in the site's container and opens no sheet")
    func checkRunsInTheContainer() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("check-on-request-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let control = StepCountingContainerControl()
        let model = AuditModel(logCenter: LogCenter())

        let result = await model.auditOnRequest(
            siteID: "s", siteDirectory: dir,
            containerControlProvider: { (siteID: "s", control: control) })

        // A runner that can't read the empty output is skipped; the check itself still finishes.
        guard case .succeeded = result else {
            Issue.record("expected the check to finish, got \(result)")
            return
        }
        #expect(await control.steps > 0)
        let sheetPresented = model.sheetPresented
        let isRunning = model.isRunning
        #expect(!sheetPresented)
        #expect(!isRunning)
    }
    @Test("a check from outside the window keeps an open sheet open")
    func checkKeepsTheSheetOpen() async throws {
        let control = StepCountingContainerControl()
        let model = AuditModel(logCenter: LogCenter())
        model.sheetPresented = true
        var presentedWhileRunning: Bool?
        model.onPhaseTransition = { _, phase in
            if case .running = phase { presentedWhileRunning = model.sheetPresented }
        }

        _ = await model.auditOnRequest(
            siteID: "s", siteDirectory: FileManager.default.temporaryDirectory,
            containerControlProvider: { (siteID: "s", control: control) })

        #expect(presentedWhileRunning == true)
        let sheetPresented = model.sheetPresented
        #expect(sheetPresented)
    }

    @Test("a canceled check isn't a failed one, and the last report stays")
    func canceledCheckKeepsTheLastReport() async throws {
        let control = StepCountingContainerControl()
        let model = AuditModel(logCenter: LogCenter())
        let dir = FileManager.default.temporaryDirectory
        _ = await model.auditOnRequest(
            siteID: "s", siteDirectory: dir,
            containerControlProvider: { (siteID: "s", control: control) })
        let lastPhase = model.phase
        guard case .succeeded = lastPhase else {
            Issue.record("expected a report, got \(lastPhase)")
            return
        }
        var phases: [AuditModel.Phase] = []
        model.onPhaseTransition = { _, phase in phases.append(phase) }

        let stepsBefore = await control.steps
        await control.holdSteps()
        let request = Task {
            await model.auditOnRequest(
                siteID: "s", siteDirectory: dir,
                containerControlProvider: { (siteID: "s", control: control) })
        }
        try await waitUntil("the build to start") { await control.steps > stepsBefore }
        request.cancel()
        _ = await request.value

        // `.idle` posts no notice (`CompletionNotificationHub`).
        #expect(phases.count == 2)
        #expect(phases.last == .idle)
        let phase = model.phase
        #expect(phase == lastPhase)
    }

    @Test("a check doesn't start when other work began while it waited for the container")
    func checkLooksAgainAfterTheWait() async throws {
        let control = StepCountingContainerControl()
        let model = AuditModel(logCenter: LogCenter())

        let result = await model.auditOnRequest(
            siteID: "s", siteDirectory: FileManager.default.temporaryDirectory,
            containerControlProvider: { (siteID: "s", control: control) },
            isOtherWorkRunning: { true })

        #expect(result == .failed(reason: AuditModel.busyReason, exitCode: nil, logTail: []))
        #expect(await control.steps == 0)
    }
}
