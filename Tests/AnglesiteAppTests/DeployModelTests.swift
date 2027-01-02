import Foundation
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

private actor GatedDeployExecutor: DeployExecutor {
    private var buildContinuation: CheckedContinuation<Void, Never>?
    /// Every `cf` subcommand the deploy ran, in order, so a test can see which target's
    /// steps actually executed.
    private(set) var cfSubcommands: [[String]] = []
    /// Whether the upload step (`cf deploy`) ran — #2315's Cancel must prevent it.
    private(set) var uploadRan = false

    func run(
        step: DeployStep,
        siteDirectory: URL,
        environment: [String: String],
        source: String
    ) async -> DeployStepResult {
        switch step {
        case .build:
            await withCheckedContinuation { buildContinuation = $0 }
            return DeployStepResult(exitCode: 0, output: "")
        case .preflight:
            return DeployStepResult(
                exitCode: 0,
                output: #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#
            )
        case .deploy:
            uploadRan = true
            return DeployStepResult(
                exitCode: 0,
                output: "Published test (0.1 sec)\n  https://test.example.workers.dev"
            )
        case .bundleUpload:
            return DeployStepResult(exitCode: 0, output: "")
        case .githubPagesPublish:
            return DeployStepResult(exitCode: 0, output: "")
        case .cfSubcommand(let args):
            cfSubcommands.append(args)
            return DeployStepResult(exitCode: 0, output: "")
        }
    }

    /// Waits for the deploy to park in the build step. Bounded and cancellation-aware (#2237): it
    /// used to spin on `Task.yield()` with no deadline, so a deploy that ended before reaching the
    /// build step left it spinning forever — ignoring `.timeLimit`, pinning cooperative-pool
    /// threads, and starving every other test in the run until the whole `swift test` stalled.
    func waitUntilBuildIsParked() async throws {
        try await waitUntil("the deploy to park in the build step") { buildContinuation != nil }
    }

    func resumeBuild() {
        buildContinuation?.resume()
        buildContinuation = nil
    }
}

private final class FakeDomainAttachWriter: CloudflareWriting, @unchecked Sendable {
    let outcome: CustomDomainAttachResult
    private(set) var attachCallCount = 0
    init(outcome: CustomDomainAttachResult) { self.outcome = outcome }

    func attachWorkersCustomDomain(
        hostname: String, workerScriptName: String, apiToken: String
    ) async throws -> CustomDomainAttachResult {
        attachCallCount += 1
        return outcome
    }

    func enableDNSSEC(zoneID: String, apiToken: String) async throws {}
    func setAlwaysUseHTTPS(zoneID: String, enabled: Bool, apiToken: String) async throws {}
    func setHSTS(zoneID: String, maxAge: Int, includeSubdomains: Bool, preload: Bool, apiToken: String) async throws {}
    func addDNSRecord(zoneID: String, record: DNSRecordPayload, apiToken: String) async throws {}
    func deleteDNSRecord(zoneID: String, recordID: String, apiToken: String) async throws {}
    func setBotFightMode(zoneID: String, enabled: Bool, apiToken: String) async throws {}
    func createWAFCustomRule(zoneID: String, rule: WAFRulePayload, apiToken: String) async throws {}
    func setSpeedBrain(zoneID: String, enabled: Bool, apiToken: String) async throws {}
    func setECH(zoneID: String, enabled: Bool, apiToken: String) async throws {}
    func enableZstandardCompression(zoneID: String, apiToken: String) async throws {}
    func setPageShield(zoneID: String, enabled: Bool, apiToken: String) async throws {}
    func enableOnionRouting(zoneID: String, enabled: Bool, apiToken: String) async throws {}
    func setMarkdownForAgents(hostname: String, enabled: Bool, apiToken: String) async throws -> Bool { true }
}

/// Answers as a Mastodon server and as a page that accepts webmentions, and keeps what it was sent.
private actor SentRequests {
    /// The body of each POST, with its percent-encoding removed.
    private(set) var postBodies: [String] = []

    func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        if request.httpMethod == "POST" {
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            postBodies.append(body.removingPercentEncoding ?? body)
        }
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "Link": "<\(url.appendingPathComponent("webmention").absoluteString)>; rel=\"webmention\"",
        ]))
        return (Data(#"{"url":"https://mastodon.example/@owner/1"}"#.utf8), response)
    }
}

private struct StubTokenVerifying: TokenVerifying {
    let result: Result<CloudflareAccount, TokenVerifyError>
    func verify(token: String, siteDirectory: URL) async -> Result<CloudflareAccount, TokenVerifyError> {
        result
    }
}

/// `hasUsableToken()` falls back to the real `CLOUDFLARE_API_TOKEN` process environment variable
/// when no `tokenAvailabilityOverride` is supplied — which the four tests below that call
/// `CloudflareAPITokenTestEnvironment.shared.claimClear()` deliberately don't supply, since they're
/// exercising that fallback (and the keychain check) directly. `DomainConfigAuditModelTests`/
/// `OnionRoutingModelTests` elsewhere in this target want that same process-wide env var *set* for
/// their own tests, and Swift Testing can run unrelated suites concurrently, so both sides claim
/// the var through the shared `CloudflareAPITokenTestEnvironment` coordinator rather than touching
/// `setenv`/`unsetenv` directly — it serializes the two incompatible desired states against each
/// other instead of letting them race. Claim at the top of a test body (before any other `await`,
/// so no other test's `deploy()` check can interleave) and release via `defer`.
/// `.timeLimit`: see #1349 — the full `AnglesiteAppTests` target has hung indefinitely under
/// local machine contention (many concurrent `swift test` runs oversubscribing the cooperative
/// thread pool), with a stall observed immediately after this suite. A wedged test now fails as
/// an unambiguous time-limit violation instead of hanging the whole run forever.
@Suite("DeployModel", .timeLimit(.minutes(1)))
@MainActor
struct DeployModelTests {
    @Test("sudden termination stays disabled until a deploy finishes")
    func suddenTerminationLeaseBracketsDeploy() async throws {
        let executor = GatedDeployExecutor()
        let controller = SuddenTerminationController(disable: {}, enable: {})
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let model = DeployModel(
            command: command,
            logCenter: LogCenter(),
            suddenTerminationController: controller,
            tokenAvailabilityOverride: { true }
        )
        // A unique-per-test directory (not the shared `FileManager.default.temporaryDirectory`
        // root, which every test in this file used to share) with a license already recorded, so
        // this test — which expects the deploy to actually reach the build step — isn't blocked
        // by the first-publish license gate (#999) added alongside it.
        let directory = try! makeLicenseGateSiteDirectory()
        try! LicensingStore(sourceDirectory: directory).save(LicensingPolicy(licenseChosen: true))

        model.deploy(
            siteID: "test-site",
            siteDirectory: directory,
            configDirectory: directory,
            currentRoutes: []
        )
        try await executor.waitUntilBuildIsParked()

        let isRunning = model.isRunning
        #expect(isRunning)
        #expect(controller.activeLeaseCount == 1)

        await executor.resumeBuild()
        try await waitUntil("the sudden-termination deploy to finish") { !model.isRunning }

        #expect(controller.activeLeaseCount == 0)
        guard case .succeeded = model.phase else {
            Issue.record("Expected deploy to succeed, got \(model.phase)")
            return
        }
    }

    @Test("Stop Publishing during the build ends as .canceled, and nothing is uploaded (#2315)")
    func cancelDuringBuildEndsCanceled() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let directory = try! makeLicenseGateSiteDirectory()
        try! LicensingStore(sourceDirectory: directory).save(LicensingPolicy(licenseChosen: true))

        model.deploy(siteID: "test-site", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        #expect(model.runIsCancellable)

        model.cancelPublish()
        #expect(model.cancelRequested)
        // The fake build ignores cancellation, so let it return; the gate still stops the run.
        await executor.resumeBuild()
        try await waitUntil("the canceled deploy to finish") { !model.isRunning }

        guard case .canceled = model.phase else {
            Issue.record("Expected .canceled, got \(model.phase)"); return
        }
        #expect(await executor.uploadRan == false)
        #expect(model.failureSummary == nil)
        #expect(!model.cancelRequested)
        #expect(!model.runIsCancellable)
    }

    @Test("a stopped publish reports .canceled to the site window, and the next Publish Site reports a start (#2315)")
    func stopAndRestartReachSiteWindowHooks() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let directory = try! makeLicenseGateSiteDirectory()
        try! LicensingStore(sourceDirectory: directory).save(LicensingPolicy(licenseChosen: true))
        // The site window pauses background publishing on `.canceled` and resumes it on a start.
        var starts = 0
        var canceledTransitions = 0
        model.onOwnerStartedPublish = { starts += 1 }
        model.onPhaseTransition = { _, phase in
            if case .canceled = phase { canceledTransitions += 1 }
        }

        model.deploy(siteID: "test-site", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        #expect(starts == 1)
        try await executor.waitUntilBuildIsParked()
        model.cancelPublish()
        await executor.resumeBuild()
        try await waitUntil("the canceled deploy to finish") { !model.isRunning }
        #expect(canceledTransitions == 1)

        // A second press while nothing runs starts again; a press while running doesn't count twice.
        model.deploy(siteID: "test-site", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        model.deploy(siteID: "test-site", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        #expect(starts == 2)
        try await executor.waitUntilBuildIsParked()
        model.cancelPublish()
        await executor.resumeBuild()
        try await waitUntil("the second deploy to finish") { !model.isRunning }
        #expect(canceledTransitions == 2)
    }

    @Test("Stop is withdrawn as soon as the upload commits, before its milestone arrives (#2322)")
    func stopWithdrawnWhenGateCommits() async throws {
        let executor = GatedDeployExecutor()
        let accountLookup = AccountLookupLatch()
        // `CloudflareDeployTarget.publish` awaits the account lookup after the gate commits and
        // before it emits "deploying" — hold it open to stand in for that network round trip.
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in [] },
                accountIDSource: { _ in await accountLookup.wait() }),
            executor: executor)
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let directory = try! makeLicenseGateSiteDirectory()
        try! LicensingStore(sourceDirectory: directory).save(LicensingPolicy(licenseChosen: true))

        model.deploy(siteID: "test-site", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        // Release the build only once it is parked: the fake keeps no "already released" flag,
        // so an earlier `resumeBuild()` would be lost and the build would park forever.
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the publish to reach the account lookup") { await accountLookup.isWaiting }
        try await waitUntil("the committed gate to withdraw Stop") { !model.runIsCancellable }

        // A press that still lands now is refused, and says why.
        #expect(model.cancelPublish() == false)
        #expect(model.stopCameTooLate)
        #expect(!model.cancelRequested)

        await accountLookup.open()
        try await waitUntil("the publish to finish") { !model.isRunning }
        guard case .succeeded = model.phase else {
            Issue.record("Expected .succeeded, got \(model.phase)"); return
        }
        #expect(await executor.uploadRan)
        #expect(!model.stopCameTooLate)
    }

    @Test("Stop Publishing with no publish running does nothing (#2315)")
    func cancelWhenIdleIsNoOp() {
        let model = DeployModel()
        model.cancelPublish()
        guard case .idle = model.phase else {
            Issue.record("Expected .idle, got \(model.phase)"); return
        }
        #expect(!model.cancelRequested)
    }

    @Test("A worker-name conflict parks the deploy and presents the conflict sheet")
    func workerNameConflictParksAndPresents() async throws {
        let executor = GatedDeployExecutor()
        // Never reached — the conflict short-circuits before the build step — but present so a
        // regression that skips the gate doesn't hang the test on the gated continuation.
        await executor.resumeBuild()
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in ["my-site"] }
            ),
            executor: executor
        )
        let model = DeployModel(
            command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true }, automaticWorkerRename: false)
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\n".write(to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await waitUntil("the deploy to reach the conflict sheet") { !model.isRunning }

        guard case .workerNameConflict(let name) = model.phase else {
            Issue.record("expected .workerNameConflict, got \(model.phase)"); return
        }
        #expect(name == "my-site")
        let workerNameConflictPresented = model.workerNameConflictPresented
        #expect(workerNameConflictPresented)
    }

    @Test("A worker-name conflict picks a free name for the owner and publishes without the sheet (#2291)")
    func workerNameConflictRenamesAutomatically() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                // "my-site" and "my-site-2" are taken, so the model must go on to "my-site-3".
                workerScriptNamesSource: { _ in ["my-site", "my-site-2"] }
            ),
            executor: executor
        )
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\n".write(to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the renamed publish to succeed") {
            if case .succeeded = model.phase { return true }
            return false
        }

        let workerNameConflictPresented = model.workerNameConflictPresented
        #expect(!workerNameConflictPresented)
        let renamed = model.automaticallyRenamedTo
        #expect(renamed == "my-site-3")
        let config = try String(contentsOf: siteDir.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config) == "my-site-3")
    }

    /// A model whose publish finds a Worker named `my-site`, which `existingWorker` reads. Without
    /// `recordsName`, the name comes from the display name only, as on an imported site.
    private func modelWithTakenName(
        executor: GatedDeployExecutor, recordsName: Bool = true, existingWorker: @escaping CloudflareDeployTarget.ExistingWorkerSource
    ) throws -> (model: DeployModel, siteDirectory: URL) {
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" }, workerScriptNamesSource: { _ in ["my-site"] },
                existingWorkerSource: existingWorker),
            executor: executor)
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        try LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try (recordsName ? "CF_PROJECT_NAME=my-site\n" : "SITE_NAME=My Site\n").write(
            to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        return (DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true }), siteDir)
    }

    @Test("A taken name whose Worker can be this site asks, and a yes or a no publishes (#2685, #2771)", arguments: [true, false], [true, false])
    func existingWorkerAsksFirst(isThisSite: Bool, recordsName: Bool) async throws {
        let worker = ExistingWorker(
            name: "my-site", resources: .init(r2BucketName: "old-media"), featureIDs: ["micropub"])
        let executor = GatedDeployExecutor()
        let (model, siteDir) = try modelWithTakenName(executor: executor, recordsName: recordsName) { name, _ in
            name == "my-site" ? worker : nil
        }

        model.deploy(
            siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [], siteName: "My Site")
        try await waitUntil("the question about the existing Worker") { model.workerTakeoverPresented && !model.isRunning }
        let question = model.workerTakeover
        #expect(question == .offer(WorkerTakeoverOffer(worker: worker, stoppingFeatures: ["micropub"])))
        #expect(model.isWaitingForAnswerToPublish)
        #expect(!model.workerNameConflictPresented)

        if isThisSite { await model.publishToExistingWorker() } else { await model.publishUnderNewNameInstead() }
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the publish to succeed") {
            if case .succeeded = model.phase { return true }
            return false
        }

        #expect(!model.workerTakeoverPresented)
        let config = try String(contentsOf: siteDir.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config) == (isThisSite ? "my-site" : "my-site-2"))
        let settings = try await SiteConfigStore(configDirectory: siteDir).load()
        #expect(settings.provisionedWorkerResources?.r2BucketName == (isThisSite ? "old-media" : nil))
    }

    @Test("Canceling the question publishes nothing, and one with a problem can't be answered with a yes (#2685)")
    func existingWorkerCanceled() async throws {
        let executor = GatedDeployExecutor()
        let (model, siteDir) = try modelWithTakenName(executor: executor) { _, _ in
            ExistingWorker(name: "my-site", featureIDs: ["micropub"], problem: .severalDatabases)
        }
        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await waitUntil("the question about the existing Worker") { model.workerTakeoverPresented && !model.isRunning }

        await model.publishToExistingWorker()
        #expect(model.workerTakeoverPresented)
        #expect(!model.isRunning)
        model.cancelWorkerTakeover()
        #expect(!model.workerTakeoverPresented)
        #expect(!model.isWaitingForAnswerToPublish)
        #expect(try await SiteConfigStore(configDirectory: siteDir).load().workerProvisioned != true)
    }

    @Test("A Worker that can't be read is never left behind for a new name without asking (#2685)")
    func existingWorkerUnreadable() async throws {
        actor Reads {
            private var count = 0
            func next() -> Int { count += 1; return count }
        }
        let reads = Reads()
        let worker = ExistingWorker(name: "my-site", featureIDs: ["micropub"])
        let (model, siteDir) = try modelWithTakenName(executor: GatedDeployExecutor()) { _, _ in
            guard await reads.next() > 1 else { throw CloudflareError.malformedResponse }
            return worker
        }
        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await waitUntil("the question about a Worker that couldn't be read") {
            model.workerTakeover == .unreadable(name: "my-site") && !model.isRunning
        }
        #expect(model.workerTakeoverPresented)
        #expect(!model.workerNameConflictPresented)
        await model.publishToExistingWorker()
        #expect(model.workerTakeoverPresented, "nothing is known about it, so there is no yes")
        let config = try String(contentsOf: siteDir.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config) == "my-site")

        model.retryAfterWorkerTakeover()
        try await waitUntil("the question about the Worker, read the second time") {
            guard case .offer(let offer) = model.workerTakeover else { return false }
            return offer.worker == worker && !model.isRunning
        }
    }

    @Test("After repeated clashes the model stops picking names and asks with the sheet (#2291)")
    func workerNameConflictFallsBackToSheetAfterRepeatedClashes() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in ["my-site"] + (2...20).map { "my-site-\($0)" } }
            ),
            executor: executor
        )
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\n".write(to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await waitUntil("the model to give up and present the sheet") {
            model.workerNameConflictPresented && !model.isRunning
        }

        guard case .workerNameConflict = model.phase else {
            Issue.record("expected .workerNameConflict, got \(model.phase)"); return
        }
        let renamed = model.automaticallyRenamedTo
        #expect(renamed == nil)
    }

    @Test("Domain config drift blocks the deploy and presents the drift sheet (#1173)")
    func domainConfigDriftBlocksAndPresents() async throws {
        let executor = GatedDeployExecutor()
        // Never reached — drift short-circuits before the build step — but present so a
        // regression that skips the gate doesn't hang the test on the gated continuation.
        await executor.resumeBuild()
        let finding = DomainConfigAudit.Finding(
            category: .dns, title: "Missing managed DNS record", detail: "detail", remediation: .informational)
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in [] },
                domainConfigDriftSource: { _, _, _ in [finding] }
            ),
            executor: executor
        )
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        var config = DomainConfig()
        config.domain = DomainConfig.Domain(hostname: "example.com")
        try! DomainConfigStore(sourceDirectory: siteDir).save(config)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await waitUntil("the deploy to reach the drift sheet") { !model.isRunning }

        guard case .domainConfigDrift(let findings) = model.phase else {
            Issue.record("expected .domainConfigDrift, got \(model.phase)"); return
        }
        #expect(findings == [finding])
        let domainConfigDriftPresented = model.domainConfigDriftPresented
        #expect(domainConfigDriftPresented)

        model.dismissDomainConfigDrift()
        let domainConfigDriftPresentedAfterDismiss = model.domainConfigDriftPresented
        #expect(!domainConfigDriftPresentedAfterDismiss)
    }

    @Test("Renaming and retrying rewrites .site-config and re-deploys under the new name")
    func renameAndRetrySucceedsUnderNewName() async throws {
        let executor = GatedDeployExecutor()
        // Never reached — the conflict short-circuits before the build step — but present so a
        // regression that skips the gate doesn't hang the test on the gated continuation.
        await executor.resumeBuild()
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                // "my-site" is taken; "my-site-2" (what the sheet will submit) is free.
                workerScriptNamesSource: { _ in ["my-site"] }
            ),
            executor: executor
        )
        let model = DeployModel(
            command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true }, automaticWorkerRename: false)
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\n".write(to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await waitUntil("the initial deploy to reach the conflict sheet") { !model.isRunning }
        guard case .workerNameConflict = model.phase else {
            Issue.record("expected .workerNameConflict before renaming, got \(model.phase)"); return
        }

        // Unlike the initial deploy above, the retried deploy's new name is free, so it proceeds
        // into the real pipeline and parks on a fresh build continuation — wait for it, then
        // resume it, mirroring `suddenTerminationLeaseBracketsDeploy`'s synchronization.
        await model.renameWorkerAndRetry("my-site-2")
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the renamed retry to finish") { !model.isRunning }

        guard case .succeeded = model.phase else {
            Issue.record("expected .succeeded after rename-and-retry, got \(model.phase)"); return
        }
        let workerNameConflictPresented = model.workerNameConflictPresented
        #expect(!workerNameConflictPresented)
        let config = try String(contentsOf: siteDir.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config) == "my-site-2")
    }

    @Test("Renaming to a name that's also taken loops back to the conflict sheet under the new name")
    func renameToAlsoTakenNameLoopsBackToConflict() async throws {
        let executor = GatedDeployExecutor()
        // Never reached — both the initial and retried collision checks short-circuit before the
        // build step — but present so a regression that skips the gate doesn't hang the test on
        // the gated continuation.
        await executor.resumeBuild()
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                // Both "my-site" (the original name) and "my-site-2" (the rename target) are taken.
                workerScriptNamesSource: { _ in ["my-site", "my-site-2"] }
            ),
            executor: executor
        )
        let model = DeployModel(
            command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true }, automaticWorkerRename: false)
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\n".write(to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await waitUntil("the initial deploy to reach the conflict sheet") { !model.isRunning }
        guard case .workerNameConflict(let firstName) = model.phase else {
            Issue.record("expected .workerNameConflict before renaming, got \(model.phase)"); return
        }
        #expect(firstName == "my-site")

        // "my-site-2" is also taken, so the retried deploy's collision check fires again — it's a
        // pre-spawn check that short-circuits before `.build`, so no build-continuation
        // synchronization is needed for this retry (unlike `renameAndRetrySucceedsUnderNewName`,
        // where the retry's name is free and genuinely reaches the build step).
        await model.renameWorkerAndRetry("my-site-2")
        try await waitUntil("the renamed retry to reach the conflict sheet again") { !model.isRunning }

        guard case .workerNameConflict(let secondName) = model.phase else {
            Issue.record("expected .workerNameConflict again after renaming to a taken name, got \(model.phase)"); return
        }
        #expect(secondName == "my-site-2")
        let workerNameConflictPresented = model.workerNameConflictPresented
        #expect(workerNameConflictPresented)
    }

    @Test("A confirmed domain attach swaps the succeeded phase's URL to the custom domain")
    func confirmedDomainAttachSwapsDisplayedURL() async throws {
        let executor = GatedDeployExecutor()
        let writer = FakeDomainAttachWriter(outcome: .attached)
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in [] },
                customDomainAttachCommand: CustomDomainAttachCommand(client: writer),
                markdownForAgentsCommand: MarkdownForAgentsCommand(client: writer)
            ),
            executor: executor
        )
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\nDOMAIN_CHOICE=transfer\nDOMAIN=example.com\n".write(
            to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the deploy to finish") { !model.isRunning }

        guard case .succeeded(let url, _) = model.phase else {
            Issue.record("expected .succeeded, got \(model.phase)"); return
        }
        #expect(url.absoluteString == "https://example.com")
        let domainAttachStatus = model.domainAttachStatus
        #expect(domainAttachStatus == .confirmed(hostname: "example.com"))
        let domainConflictPresented = model.domainConflictPresented
        #expect(!domainConflictPresented)
    }

    @Test("A second deploy after a successful attach still shows the custom domain, with no network call (#1077)")
    func secondDeployAfterAttachStillShowsCustomDomain() async throws {
        let executor = GatedDeployExecutor()
        // Would fail the test if attachWorkersCustomDomain were called — a deploy whose
        // `.site-config` already records CF_DOMAIN_ATTACHED matching the current DOMAIN must
        // resolve locally, with zero network calls, exactly like the first deploy's zero-network
        // "nothing configured" skip path.
        let writer = FakeDomainAttachWriter(outcome: .attached)
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in [] },
                customDomainAttachCommand: CustomDomainAttachCommand(client: writer),
                markdownForAgentsCommand: MarkdownForAgentsCommand(client: writer)
            ),
            executor: executor
        )
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\nDOMAIN_CHOICE=transfer\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n".write(
            to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the deploy to finish") { !model.isRunning }

        guard case .succeeded(let url, _) = model.phase else {
            Issue.record("expected .succeeded, got \(model.phase)"); return
        }
        #expect(url.absoluteString == "https://example.com")
        let domainAttachStatus = model.domainAttachStatus
        #expect(domainAttachStatus == .confirmed(hostname: "example.com"))
        #expect(writer.attachCallCount == 0)
    }

    @Test("Webmentions and syndicated posts name the site's own domain, not the address that the upload printed (#2680)")
    func socialPassesUseTheCustomDomain() async throws {
        let executor = GatedDeployExecutor()
        let writer = FakeDomainAttachWriter(outcome: .attached)
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in [] },
                customDomainAttachCommand: CustomDomainAttachCommand(client: writer),
                markdownForAgentsCommand: MarkdownForAgentsCommand(client: writer)
            ),
            executor: executor
        )
        let sent = SentRequests()
        let mastodonServer = try #require(URL(string: "https://mastodon.example"))
        let model = DeployModel(
            command: command,
            webmentionCommand: WebmentionSendCommand(transport: { try await sent.respond($0) }, logCenter: LogCenter()),
            posseCommand: POSSESyndicationCommand(
                credentials: { _, _ in
                    POSSECredentials(mastodon: .init(baseURL: mastodonServer, accessToken: "token"), bluesky: nil)
                },
                transport: { try await sent.respond($0) }, logCenter: LogCenter()),
            logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let siteDir = try writeSiteTree(prefix: "deploy-social-address", [
            ".site-config": "CF_PROJECT_NAME=my-site\nSITE_URL=https://test.example.workers.dev\n"
                + "DOMAIN_CHOICE=transfer\nDOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n",
            "src/content/blog/hello.md": "---\ntitle: Hello\ndescription: A post.\npubDate: 2026-01-01\nposse: mastodon\n---\n"
                + "See https://friend.example/page and https://test.example.workers.dev/about/\n",
        ])
        defer { try? FileManager.default.removeItem(at: siteDir) }
        // The first-publish license gate (#999) isn't what this test is about.
        try LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the deploy to finish") { !model.isRunning }

        let bodies = await sent.postBodies
        #expect(bodies.count == 2)
        #expect(bodies.allSatisfy { $0.contains("https://example.com/blog/hello/") && !$0.contains("workers.dev") })
    }

    @Test("A not-connected domain attach leaves the workers.dev URL in place")
    func notConnectedDomainAttachLeavesWorkersDevURL() async throws {
        let executor = GatedDeployExecutor()
        let writer = FakeDomainAttachWriter(outcome: .zoneNotFound)
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in [] },
                customDomainAttachCommand: CustomDomainAttachCommand(client: writer)
            ),
            executor: executor
        )
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\nDOMAIN_CHOICE=transfer\nDOMAIN=example.com\n".write(
            to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the deploy to finish") { !model.isRunning }

        guard case .succeeded(let url, _) = model.phase else {
            Issue.record("expected .succeeded, got \(model.phase)"); return
        }
        #expect(url.host == "test.example.workers.dev")
        let domainAttachStatus = model.domainAttachStatus
        #expect(domainAttachStatus == .notConnected(hostname: "example.com"))
        let domainConflictPresented = model.domainConflictPresented
        #expect(!domainConflictPresented)
    }

    @Test("A domain-attach conflict presents the conflict sheet without blocking the succeeded deploy")
    func domainConflictPresentsSheet() async throws {
        let executor = GatedDeployExecutor()
        let writer = FakeDomainAttachWriter(outcome: .conflict(ownedBy: "other-site"))
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in [] },
                customDomainAttachCommand: CustomDomainAttachCommand(client: writer)
            ),
            executor: executor
        )
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\nDOMAIN_CHOICE=transfer\nDOMAIN=example.com\n".write(
            to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the deploy to finish") { !model.isRunning }

        guard case .succeeded = model.phase else {
            Issue.record("expected .succeeded even on a domain conflict, got \(model.phase)"); return
        }
        let domainAttachStatus = model.domainAttachStatus
        #expect(domainAttachStatus == .conflict(hostname: "example.com", ownedBy: "other-site"))
        let domainConflictPresented = model.domainConflictPresented
        #expect(domainConflictPresented)

        model.dismissDomainConflict()
        let domainConflictPresentedAfterDismiss = model.domainConflictPresented
        #expect(!domainConflictPresentedAfterDismiss)
    }

    @Test("No transfer domain configured reports .skipped and leaves the workers.dev URL")
    func noTransferDomainSkips() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\n".write(to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the deploy to finish") { !model.isRunning }

        guard case .succeeded(let url, _) = model.phase else {
            Issue.record("expected .succeeded, got \(model.phase)"); return
        }
        #expect(url.host == "test.example.workers.dev")
        let domainAttachStatus = model.domainAttachStatus
        #expect(domainAttachStatus == .skipped)
    }

    @Test("An automatic background deploy defers instead of clobbering a foreground worker-name-conflict sheet (#1076)")
    func backgroundDeployDefersWhileConflictSheetIsPresented() async throws {
        let executor = GatedDeployExecutor()
        await executor.resumeBuild()
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in ["my-site"] }
            ),
            executor: executor
        )
        let model = DeployModel(
            command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true }, automaticWorkerRename: false)
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\n".write(to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        // A manual (foreground) deploy parks on the conflict sheet, same as
        // `workerNameConflictParksAndPresents`.
        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await waitUntil("the foreground deploy to reach the conflict sheet") { !model.isRunning }
        guard case .workerNameConflict = model.phase else {
            Issue.record("expected .workerNameConflict, got \(model.phase)"); return
        }
        let workerNameConflictPresented = model.workerNameConflictPresented
        #expect(workerNameConflictPresented)

        try await recordPublishedBefore(siteDir)
        // The invisible-publish queue (#357) fires an automatic background deploy for the same
        // site while the sheet is still up — resolved via a non-nil container control so it isn't
        // deferred for the unrelated "runtime not ready" reason.
        let fakeControl = RecordingLocalContainerControl()
        let result = await model.deployAutomatically(
            siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [],
            containerControlProvider: { (siteID: "s", control: fakeControl) }
        )

        guard case .deferred = result else {
            Issue.record("expected the automatic deploy to defer while the conflict sheet is up, got \(result)")
            return
        }
        let workerNameConflictPresentedAfterDefer = model.workerNameConflictPresented
        #expect(workerNameConflictPresentedAfterDefer, "the foreground conflict sheet must still be showing, not silently dismissed")
        guard case .workerNameConflict = model.phase else {
            Issue.record("expected phase to still be .workerNameConflict, got \(model.phase)"); return
        }
    }

    @Test("An invalid rename target surfaces a plain-language error instead of the raw error enum")
    func renameWithInvalidNameSurfacesPlainLanguageError() async throws {
        let executor = GatedDeployExecutor()
        await executor.resumeBuild()
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in ["my-site"] }
            ),
            executor: executor
        )
        let model = DeployModel(
            command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true }, automaticWorkerRename: false)
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\n".write(to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await waitUntil("the deploy to reach the conflict sheet") { !model.isRunning }
        guard case .workerNameConflict = model.phase else {
            Issue.record("expected .workerNameConflict before renaming, got \(model.phase)"); return
        }

        await model.renameWorkerAndRetry("bad name!")

        let isRunning = model.isRunning
        #expect(!isRunning)
        let workerNameConflictPresented = model.workerNameConflictPresented
        #expect(workerNameConflictPresented)
        let workerNameConflictError = model.workerNameConflictError
        #expect(workerNameConflictError?.summary == "Use only lowercase letters, numbers, hyphens, and underscores.")
    }

    @Test("Cancelling the conflict prompt clears the parked deploy and dismisses the sheet")
    func cancelClearsPendingDeploy() async throws {
        let executor = GatedDeployExecutor()
        await executor.resumeBuild()
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                workerScriptNamesSource: { _ in ["my-site"] }
            ),
            executor: executor
        )
        let model = DeployModel(
            command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true }, automaticWorkerRename: false)
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\n".write(to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await waitUntil("the deploy to reach the conflict sheet") { !model.isRunning }

        model.cancelWorkerNameConflictPrompt()

        let workerNameConflictPresented = model.workerNameConflictPresented
        #expect(!workerNameConflictPresented)
        // A subsequent rename attempt with nothing parked must fail gracefully, not crash.
        await model.renameWorkerAndRetry("anything")
        let isRunning = model.isRunning
        #expect(!isRunning)
        let workerNameConflictError = model.workerNameConflictError
        #expect(workerNameConflictError?.summary == "Nothing is waiting to publish — close this and click Publish Site again.")
    }

    @Test("a site with no active workers still deploys through the plain static path")
    func staticSiteDeploysUnaffected() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let contentGraph = SiteContentGraph()
        let model = DeployModel(
            command: command,
            logCenter: LogCenter(),
            suddenTerminationController: SuddenTerminationController(disable: {}, enable: {}),
            tokenAvailabilityOverride: { true },
            contentGraph: contentGraph,
            workerCatalog: { [] }
        )
        let dir = try temporaryDirectory()

        // Unlike the worker-name-conflict tests, this deploy has no active workers and no
        // pre-existing name collision, so it genuinely reaches the real `.build` step (no
        // short-circuit) — wait for the executor to park there, then resume it, mirroring
        // `suddenTerminationLeaseBracketsDeploy`. Resuming before the build step is reached
        // (as the conflict tests do defensively) would resume nothing and hang this deploy
        // forever.
        model.deploy(siteID: "test-site", siteDirectory: dir, configDirectory: dir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the deploy to finish") { !model.isRunning }

        guard case .succeeded = model.phase else {
            Issue.record("Expected deploy to succeed, got \(model.phase)")
            return
        }
    }

    @Test("a settings-activated worker without a container fails at provisioning rather than skipping composition")
    func activatingAWorkerWithoutContainerFailsAtProvisioning() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let contentGraph = SiteContentGraph()
        let catalog = [
            WorkerDescriptor(
                id: "indieauth", displayName: "IndieAuth", description: "d", group: "identity",
                binding: .settingsActivated, resources: .init(needsD1: true, needsKV: false, needsR2: false)
            )
        ]
        let model = DeployModel(
            command: command,
            logCenter: LogCenter(),
            suddenTerminationController: SuddenTerminationController(disable: {}, enable: {}),
            tokenAvailabilityOverride: { true },
            contentGraph: contentGraph,
            workerCatalog: { catalog }
        )
        let dir = try temporaryDirectory()
        let configDir = dir.appendingPathComponent("Config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let configStore = SiteConfigStore(configDirectory: configDir)
        try await configStore.update { $0.activeWorkerIDs = ["indieauth"] }

        model.deploy(siteID: "test-site", siteDirectory: dir, configDirectory: configDir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the provisioning-without-container deploy to finish") { !model.isRunning }

        // provision() has no working runner outside a container (it
        // requires a real LocalContainerControl) — without containerControl this deploy is
        // expected to fail at the D1-provisioning step, NOT silently skip worker composition.
        guard case .failed = model.phase else {
            Issue.record("Expected a provisioning failure without a container, got \(model.phase)")
            return
        }
    }

    @Test("an active worker with no matching catalog entry logs a warning instead of deploying silently")
    func emptyCatalogWithActiveWorkerWarnsInDebugPane() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let contentGraph = SiteContentGraph()
        let logCenter = LogCenter()
        let model = DeployModel(
            command: command,
            logCenter: logCenter,
            suddenTerminationController: SuddenTerminationController(disable: {}, enable: {}),
            tokenAvailabilityOverride: { true },
            contentGraph: contentGraph,
            workerCatalog: { [] }
        )
        let dir = try temporaryDirectory()
        let configDir = dir.appendingPathComponent("Config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let configStore = SiteConfigStore(configDirectory: configDir)
        try await configStore.update { $0.activeWorkerIDs = ["indieauth"] }

        // With no catalog entry to resolve "indieauth" against, `workers` ends up empty — same
        // D1/KV-free path as a genuinely static site, so this reaches the build step and
        // succeeds like `staticSiteDeploysUnaffected` — but it must also warn, unlike that case.
        model.deploy(siteID: "test-site", siteDirectory: dir, configDirectory: configDir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the deploy to finish") { !model.isRunning }

        guard case .succeeded = model.phase else {
            Issue.record("Expected deploy to succeed, got \(model.phase)")
            return
        }
        let lines = await logCenter.snapshot()
        #expect(lines.contains { $0.text.contains("no catalog entry for active worker(s) indieauth") })
    }

    // MARK: - containerControlProvider (#823)

    @Test("a container control resolved via containerControlProvider routes deploy execs through it")
    func containerControlProviderRoutesToContainer() async throws {
        let fake = RecordingLocalContainerControl()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }))
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let dir = try temporaryDirectory()

        model.deploy(
            siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
            containerControlProvider: { (siteID: "s", control: fake) })
        try await waitUntil("the deploy to finish") { !model.isRunning }

        let calls = await fake.execCalls
        #expect(!calls.isEmpty, "expected the deploy to route at least one step through the resolved container control")
    }

    /// The provider — not a resolved snapshot — is what's parked across a token-prompt/rename
    /// retry (#823): a stale container-control tuple captured back when the sheet first appeared
    /// could point at a container that has since restarted or stopped. Reusing the same
    /// worker-name-conflict-then-rename flow as `renameAndRetrySucceedsUnderNewName`, this asserts
    /// the provider closure itself is invoked again on the retry rather than replayed from a cache.
    @Test("containerControlProvider is re-invoked on a rename-and-retry, not replayed from the original resolution")
    func containerControlProviderIsReinvokedOnRetry() async throws {
        let executor = GatedDeployExecutor()
        await executor.resumeBuild()
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { "test-token" },
                // "my-site" is taken; "my-site-2" (what the retry submits) is free.
                workerScriptNamesSource: { _ in ["my-site"] }
            ),
            executor: executor
        )
        let model = DeployModel(
            command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true }, automaticWorkerRename: false)
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))
        try! "CF_PROJECT_NAME=my-site\n".write(to: siteDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        let providerCalls = ProviderCallCounter()
        model.deploy(
            siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [],
            containerControlProvider: {
                await providerCalls.increment()
                return nil
            })
        try await waitUntil("the initial deploy to reach the conflict sheet") { !model.isRunning }
        guard case .workerNameConflict = model.phase else {
            Issue.record("expected .workerNameConflict before renaming, got \(model.phase)"); return
        }
        #expect(await providerCalls.count == 1)

        await model.renameWorkerAndRetry("my-site-2")
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the renamed retry to finish") { !model.isRunning }

        guard case .succeeded = model.phase else {
            Issue.record("expected .succeeded after rename-and-retry, got \(model.phase)"); return
        }
        #expect(await providerCalls.count == 2)
    }

    @Test("wasFirstDeploy is true only when workerDeployed was unset before this deploy")
    func wasFirstDeployReflectsPriorDeployHistory() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let siteDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        // A license is already recorded, so these tests (unrelated to the first-publish license
        // gate, #999) aren't blocked by it before ever reaching what they're actually exercising.
        try! LicensingStore(sourceDirectory: siteDir).save(LicensingPolicy(licenseChosen: true))

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the first deploy to finish") { !model.isRunning }
        guard case .succeeded = model.phase else {
            Issue.record("expected .succeeded on first deploy, got \(model.phase)"); return
        }
        let wasFirstDeploy = model.wasFirstDeploy
        #expect(wasFirstDeploy)

        model.deploy(siteID: "s", siteDirectory: siteDir, configDirectory: siteDir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the second deploy to finish") { !model.isRunning }
        guard case .succeeded = model.phase else {
            Issue.record("expected .succeeded on second deploy, got \(model.phase)"); return
        }
        let wasFirstDeployOnSecondDeploy = model.wasFirstDeploy
        #expect(!wasFirstDeployOnSecondDeploy)
    }

    @Test("an OAuth credential in the keychain lets a deploy proceed without the sign-in sheet")
    func oauthCredentialSatisfiesHasUsableToken() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let keychain = InMemorySecretStore()
        try? keychain.writeCloudflareOAuthCredential(CloudflareOAuthCredential(
            accessToken: "already-signed-in", refreshToken: nil, expiresAt: nil,
            tokenEndpoint: URL(string: "https://dash.cloudflare.com/oauth2/token")!))
        let model = DeployModel(command: command, logCenter: LogCenter(), keychain: keychain)
        // A unique-per-test directory with a license already recorded — see the comment on the
        // same pattern in `suddenTerminationLeaseBracketsDeploy` above (#999).
        let directory = try! makeLicenseGateSiteDirectory()
        try! LicensingStore(sourceDirectory: directory).save(LicensingPolicy(licenseChosen: true))

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        // `resumeBuild()` must come AFTER the build step is actually reached — calling it before
        // `deploy()` starts is a no-op (`buildContinuation` is still nil at that point) and leaves
        // the real gated continuation, set later inside `runDeploy`, waiting forever. Same fix
        // applies below in `signInSuccessPersistsAndDispatches`.
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the deploy to finish") { !model.isRunning }

        // Bind before asserting — see the comment on `tokenPromptPresented` in
        // `signInFailureStaysOnSheet` for why a bare `#expect(model.tokenPromptPresented)` risks
        // a hang on failure.
        let tokenPromptPresented = model.tokenPromptPresented
        #expect(!tokenPromptPresented)
    }

    @Test("an expired OAuth credential with no refresh token re-presents the sign-in sheet")
    func deadOAuthCredentialDoesNotSatisfyHasUsableToken() async {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let keychain = InMemorySecretStore()
        // Definitely unrefreshable: expired in the past, and no refresh token to fall back on
        // (e.g. Cloudflare's OAuth never issued one for this client — a real open item).
        try? keychain.writeCloudflareOAuthCredential(CloudflareOAuthCredential(
            accessToken: "dead-access-token", refreshToken: nil,
            expiresAt: Date().addingTimeInterval(-3600),
            tokenEndpoint: URL(string: "https://dash.cloudflare.com/oauth2/token")!))
        let model = DeployModel(command: command, logCenter: LogCenter(), keychain: keychain)
        let directory = FileManager.default.temporaryDirectory

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])

        // Bind before asserting — see the comment on `tokenPromptPresented` in
        // `signInFailureStaysOnSheet` for why a bare `#expect(model.tokenPromptPresented)` risks
        // a hang on failure.
        let tokenPromptPresented = model.tokenPromptPresented
        let isRunning = model.isRunning
        #expect(tokenPromptPresented)
        #expect(!isRunning)
    }

    @Test("signInWithCloudflare persists the credential and dispatches the parked deploy on success")
    func signInSuccessPersistsAndDispatches() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let keychain = InMemorySecretStore()
        let client = CloudflareOAuthClient(
            scope: "workers_scripts",
            discoveryURL: URL(string: "https://dash.cloudflare.com/.well-known/openid-configuration")!,
            transport: { req in
                let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                if req.url?.path == "/.well-known/openid-configuration" {
                    let json = #"{"authorization_endpoint":"https://dash.cloudflare.com/oauth2/auth","token_endpoint":"https://dash.cloudflare.com/oauth2/token"}"#
                    return (Data(json.utf8), response)
                }
                let body = #"{"access_token":"new-oauth-tok","token_type":"bearer","expires_in":3600,"refresh_token":"new-refresh"}"#
                return (Data(body.utf8), response)
            })
        let oauthSignIn = CloudflareOAuthSignIn(client: client, present: { authorizeURL in
            let state = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "state" }?.value ?? ""
            return URL(string: "https://auth.anglesite.dwk.io/oauth-callback?code=auth-code&state=\(state)")!
        })
        let model = DeployModel(
            command: command, logCenter: LogCenter(), keychain: keychain,
            verifier: StubTokenVerifying(result: .success(CloudflareAccount(name: "Acme Co.", email: nil))),
            oauthSignIn: oauthSignIn)
        // A unique-per-test directory with a license already recorded — see the comment on the
        // same pattern in `suddenTerminationLeaseBracketsDeploy` above (#999). The parked deploy
        // that `signInWithCloudflare()` dispatches below reuses this same directory, so the
        // license-gate check on that retry also sees it as already chosen.
        let directory = try makeLicenseGateSiteDirectory()
        try LicensingStore(sourceDirectory: directory).save(LicensingPolicy(licenseChosen: true))

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        // Bind before asserting — see the comment on `tokenPromptPresented` in
        // `signInFailureStaysOnSheet` for why a bare `#expect(model.tokenPromptPresented)` risks
        // a hang on failure.
        let tokenPromptPresentedAfterDeploy = model.tokenPromptPresented
        #expect(tokenPromptPresentedAfterDeploy)

        // `signInWithCloudflare()` internally calls `deploy(...)` again once sign-in succeeds,
        // which is what actually launches the (previously never-started) build step this time —
        // `deploy()` doesn't await its own dispatched Task, so this `await` returns before the
        // build step is reached. Wait for it to actually park before resuming it (see the note in
        // `oauthCredentialSatisfiesHasUsableToken` above for why the ordering matters).
        await model.signInWithCloudflare()
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the dispatched deploy to finish after sign-in") { !model.isRunning }

        let tokenPromptPresentedAfterSignIn = model.tokenPromptPresented
        #expect(!tokenPromptPresentedAfterSignIn)
        #expect(try keychain.readCloudflareOAuthCredential()?.accessToken == "new-oauth-tok")
        guard case .succeeded = model.phase else {
            Issue.record("expected the parked deploy to run after sign-in, got \(model.phase)"); return
        }
    }

    /// A sign-in that Cloudflare always grants.
    private func grantedSignIn() -> CloudflareOAuthSignIn {
        let client = CloudflareOAuthClient(
            scope: "workers_scripts",
            discoveryURL: URL(string: "https://dash.cloudflare.com/.well-known/openid-configuration")!,
            transport: { req in
                let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let body = req.url?.path == "/.well-known/openid-configuration"
                    ? #"{"authorization_endpoint":"https://dash.cloudflare.com/oauth2/auth","token_endpoint":"https://dash.cloudflare.com/oauth2/token"}"#
                    : #"{"access_token":"new-oauth-tok","token_type":"bearer","expires_in":3600,"refresh_token":"new-refresh"}"#
                return (Data(body.utf8), response)
            })
        return CloudflareOAuthSignIn(client: client, present: { authorizeURL in
            let state = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "state" }?.value ?? ""
            return URL(string: "https://auth.anglesite.dwk.io/oauth-callback?code=auth-code&state=\(state)")!
        })
    }

    @Test("a stored sign-in that Cloudflare refuses opens the sign-in, and the publish goes on after it", arguments: [true, false])
    func refusedSignInAsksAgain(newSignInWorks: Bool) async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        let keychain = InMemorySecretStore()
        try keychain.writeCloudflareToken("revoked")
        let executor = GatedDeployExecutor()
        let command = DeployCommand(
            target: CloudflareDeployTarget(
                tokenSource: { try keychain.readCloudflareOAuthCredential()?.accessToken ?? keychain.readCloudflareToken() },
                workerScriptNamesSource: { token in
                    guard newSignInWorks, token == "new-oauth-tok" else { throw CloudflareError.unauthorized }
                    return []
                }),
            executor: executor)
        let model = DeployModel(
            command: command, logCenter: LogCenter(), keychain: keychain,
            verifier: StubTokenVerifying(result: .success(CloudflareAccount(name: "Acme Co.", email: nil))),
            oauthSignIn: grantedSignIn())
        // The name check runs only for a site that has a name and was never published.
        let directory = try makeLicenseGateSiteDirectory()
        try LicensingStore(sourceDirectory: directory).save(LicensingPolicy(licenseChosen: true))
        try "CF_PROJECT_NAME=my-site\n".write(
            to: directory.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        try await waitUntil("the sign-in to open") { model.tokenPromptPresented && !model.isRunning }
        let saysWhy = model.replacesRefusedSignIn
        #expect(saysWhy)
        let drawerPresented = model.drawerPresented
        #expect(!drawerPresented, "the owner gets the sign-in, not an error")
        guard case .idle = model.phase else { Issue.record("expected .idle, got \(model.phase)"); return }

        await model.signInWithCloudflare()
        if newSignInWorks {
            try await executor.waitUntilBuildIsParked()
            await executor.resumeBuild()
            try await waitUntil("the publish to finish after the sign-in") { !model.isRunning }
            guard case .succeeded = model.phase else { Issue.record("expected .succeeded, got \(model.phase)"); return }
        } else {
            // A second sheet right after a sign-in would go around in circles.
            try await waitUntil("the publish to fail") {
                if case .failed = model.phase { return true }
                return false
            }
            let asksAgain = model.tokenPromptPresented
            #expect(!asksAgain)
        }
    }

    @Test("signInWithCloudflare keeps the sheet open with a message on failure")
    func signInFailureStaysOnSheet() async {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: GatedDeployExecutor())
        struct Boom: Error {}
        let client = CloudflareOAuthClient(
            scope: "workers_scripts",
            discoveryURL: URL(string: "https://dash.cloudflare.com/.well-known/openid-configuration")!,
            transport: { _ in throw Boom() })
        let oauthSignIn = CloudflareOAuthSignIn(client: client, present: { _ in throw Boom() })
        // Unlike every sibling test in this file, this one omitted the `keychain:` override —
        // `DeployModel`'s default (`KeychainStore()`) reads the real macOS Keychain under the
        // app's own production service id (`io.dwk.anglesite`). On a machine that has ever
        // completed a real Cloudflare sign-in, `hasUsableToken()` finds that leftover credential,
        // `deploy()` skips presenting the token prompt, and `tokenPromptPresented` never flips to
        // `true` — an environment-dependent flake, not a logic bug in `DeployModel`.
        let keychain = InMemorySecretStore()
        let model = DeployModel(command: command, logCenter: LogCenter(), keychain: keychain, oauthSignIn: oauthSignIn)
        let directory = FileManager.default.temporaryDirectory

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        await model.signInWithCloudflare()

        // Bind to a local before asserting rather than `#expect(model.tokenPromptPresented)`:
        // swift-testing's `#expect` macro decomposes a member-access expression into (subject,
        // member) and, on failure, recursively `Mirror`-dumps the *subject* too — `model` is a
        // large, self-referential graph (`inFlight: Task<Void, Never>?` closes over `[weak
        // self]`) that has been observed to make that dump take a combinatorially long time
        // (an effective hang, since a synchronous `Mirror` walk doesn't yield for a suite
        // `.timeLimit`'s cancellation check to land). Keeping `model` out of the `#expect(...)`
        // call entirely — by asserting a local copy of just the field under test — sidesteps it;
        // confirmed empirically (a deliberately-failed assertion) that a bare `#expect(model.x)`
        // recurses through the whole object graph while `#expect(x)` on a local does not.
        let tokenPromptPresented = model.tokenPromptPresented
        #expect(tokenPromptPresented)
        guard case .failed = model.tokenVerification else {
            Issue.record("expected .failed, got \(model.tokenVerification)"); return
        }
    }

    @Test("signInWithCloudflare surfaces a developer-facing message and logs when the session never started (#1766)")
    func signInSessionFailedToStartSurfacesDiagnostic() async {
        // Regression for #1766: on a Debug build signed without the Associated Domains
        // entitlement, `ASWebAuthenticationSession.start()` returns `false` but the completion
        // handler still fires with `.canceledLogin` — indistinguishable from a user dismissing the
        // sheet unless the presenter turns a failed `start()` into its own error
        // (`CloudflareOAuthPresentationError.sessionFailedToStart`, thrown by the real
        // `defaultPresenter` before this fake `present` closure would even be reached).
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: GatedDeployExecutor())
        let client = CloudflareOAuthClient(
            scope: "workers_scripts",
            discoveryURL: URL(string: "https://dash.cloudflare.com/.well-known/openid-configuration")!,
            transport: { req in
                let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let json = #"{"authorization_endpoint":"https://dash.cloudflare.com/oauth2/auth","token_endpoint":"https://dash.cloudflare.com/oauth2/token"}"#
                return (Data(json.utf8), response)
            })
        let oauthSignIn = CloudflareOAuthSignIn(
            client: client, present: { _ in throw CloudflareOAuthPresentationError.sessionFailedToStart })
        let keychain = InMemorySecretStore()
        let logCenter = LogCenter()
        let model = DeployModel(command: command, logCenter: logCenter, keychain: keychain, oauthSignIn: oauthSignIn)
        let directory = FileManager.default.temporaryDirectory

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        await model.signInWithCloudflare()

        // See the comment on `tokenPromptPresented` in `signInFailureStaysOnSheet` for why this
        // binds to a local before asserting rather than `#expect(model.x)` directly.
        let tokenPromptPresented = model.tokenPromptPresented
        #expect(tokenPromptPresented)
        guard case .failed(let message, _) = model.tokenVerification else {
            Issue.record("expected .failed, got \(model.tokenVerification)"); return
        }
        // #2292: the owner line leaves the signing diagnosis to the Debug pane.
        #expect(message == DeployModel.signInDidNotOpenMessage)
        #expect(!message.contains("Associated Domains"))
        #expect(!message.contains("Debug pane"))

        let loggedLines = await logCenter.snapshot()
        #expect(loggedLines.contains { $0.source == "cloudflare-oauth-sign-in" && $0.text.contains("Associated Domains") })
    }

    @Test("signInWithCloudflare surfaces a callback error under Show Details and logs it (#1856, #2292)")
    func signInCallbackErrorSurfacesDescription() async {
        // Regression for #1856: a callback carrying `error=invalid_scope` (a real Cloudflare OAuth
        // configuration problem — the registered client isn't allowed to request the scope) was
        // being caught by the same `CloudflareOAuthError.callbackDenied` branch as a user declining
        // consent, so the sheet silently returned to `.idle` with nothing in the Debug pane. Only
        // `error=access_denied` should stay quiet; every other `error=` must surface.
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: GatedDeployExecutor())
        let client = CloudflareOAuthClient(
            scope: "workers_scripts",
            discoveryURL: URL(string: "https://dash.cloudflare.com/.well-known/openid-configuration")!,
            transport: { req in
                let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let json = #"{"authorization_endpoint":"https://dash.cloudflare.com/oauth2/auth","token_endpoint":"https://dash.cloudflare.com/oauth2/token"}"#
                return (Data(json.utf8), response)
            })
        let oauthSignIn = CloudflareOAuthSignIn(client: client, present: { authorizeURL in
            let state = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "state" }?.value ?? ""
            return URL(
                string: "https://auth.anglesite.dwk.io/oauth-callback"
                    + "?error=invalid_scope&error_description=The%20requested%20scope%20is%20invalid&state=\(state)")!
        })
        let keychain = InMemorySecretStore()
        let logCenter = LogCenter()
        let model = DeployModel(command: command, logCenter: logCenter, keychain: keychain, oauthSignIn: oauthSignIn)
        let directory = FileManager.default.temporaryDirectory

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        await model.signInWithCloudflare()

        // See the comment on `tokenPromptPresented` in `signInFailureStaysOnSheet` for why this
        // binds to a local before asserting rather than `#expect(model.x)` directly.
        let tokenPromptPresented = model.tokenPromptPresented
        #expect(tokenPromptPresented)
        guard case .failed(let message, let detail) = model.tokenVerification else {
            Issue.record("expected .failed, got \(model.tokenVerification)"); return
        }
        // #2292: the sentence is owner copy; Cloudflare's code and description are behind Show
        // Details, so the problem still surfaces (#1856) without raw OAuth text in the sentence.
        #expect(message == DeployModel.signInRefusedMessage)
        #expect(!message.contains("invalid_scope"))
        #expect(detail?.contains("invalid_scope") == true)
        #expect(detail?.contains("The requested scope is invalid") == true)

        let loggedLines = await logCenter.snapshot()
        #expect(loggedLines.contains {
            $0.source == "cloudflare-oauth-sign-in" && $0.text.contains("invalid_scope")
                && $0.text.contains("The requested scope is invalid")
        })
    }

    @Test("signInWithCloudflare fails with a diagnostic when the session never reports back (#1951)")
    func signInTimesOutWhenSessionNeverReportsBack() async {
        // Regression for #1951: with the Associated Domains entitlement present but the domain
        // association not verified by macOS for this copy of the app, `ASWebAuthenticationSession`
        // starts successfully, the system session host rejects it ("not associated with domain"),
        // and the completion handler is never invoked — so the presenter's continuation never
        // resumes and the sheet sat at "Signing in…" forever. The model must bound the wait and
        // turn it into a `.failed` state with a developer-facing message plus a Debug-pane line.
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        struct Boom: Error {}
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: GatedDeployExecutor())
        let client = CloudflareOAuthClient(
            scope: "workers_scripts",
            discoveryURL: URL(string: "https://dash.cloudflare.com/.well-known/openid-configuration")!,
            transport: { req in
                let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let json = #"{"authorization_endpoint":"https://dash.cloudflare.com/oauth2/auth","token_endpoint":"https://dash.cloudflare.com/oauth2/token"}"#
                return (Data(json.utf8), response)
            })
        // Mirrors the real presenter after the #1951 fix: it waits for the session and honours
        // cancellation (`Task.sleep` throws `CancellationError` when the model gives up on it).
        let oauthSignIn = CloudflareOAuthSignIn(client: client, present: { _ in
            try await Task.sleep(for: .seconds(60)) // sleep-is-subject: a session that never reports back
            throw Boom()
        })
        let keychain = InMemorySecretStore()
        let logCenter = LogCenter()
        let model = DeployModel(
            command: command, logCenter: logCenter, keychain: keychain, oauthSignIn: oauthSignIn,
            signInTimeout: .milliseconds(50))
        let directory = FileManager.default.temporaryDirectory

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        await model.signInWithCloudflare()

        // See the comment on `tokenPromptPresented` in `signInFailureStaysOnSheet` for why this
        // binds to a local before asserting rather than `#expect(model.x)` directly.
        let tokenPromptPresented = model.tokenPromptPresented
        #expect(tokenPromptPresented)
        guard case .failed(let message, _) = model.tokenVerification else {
            Issue.record("expected .failed, got \(model.tokenVerification)"); return
        }
        // #2292: the owner line leaves the signing diagnosis to the Debug pane.
        #expect(message == DeployModel.signInDidNotOpenMessage)
        #expect(!message.contains("Associated Domains"))
        #expect(!message.contains("Debug pane"))
        let hint = model.signInHint
        #expect(hint == nil)

        let loggedLines = await logCenter.snapshot()
        #expect(loggedLines.contains { $0.source == "cloudflare-oauth-sign-in" && $0.text.contains("never reported back") })
    }

    @Test("cancelTokenPrompt cancels an in-flight sign-in and closes the sheet (#1951)")
    func cancelTokenPromptCancelsInFlightSignIn() async {
        // Before #1951 the sheet's Cancel button was disabled while `.checking`, so a sign-in that
        // never reported back could only be escaped by force-quitting the app. Cancel must now
        // cancel the presenter (which tears down the `ASWebAuthenticationSession`) and dismiss.
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        struct Boom: Error {}
        actor PresenterProbe {
            var sawCancellation = false
            func markCancelled() { sawCancellation = true }
        }
        let probe = PresenterProbe()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: GatedDeployExecutor())
        let client = CloudflareOAuthClient(
            scope: "workers_scripts",
            discoveryURL: URL(string: "https://dash.cloudflare.com/.well-known/openid-configuration")!,
            transport: { req in
                let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let json = #"{"authorization_endpoint":"https://dash.cloudflare.com/oauth2/auth","token_endpoint":"https://dash.cloudflare.com/oauth2/token"}"#
                return (Data(json.utf8), response)
            })
        let oauthSignIn = CloudflareOAuthSignIn(client: client, present: { _ in
            do {
                try await Task.sleep(for: .seconds(60)) // sleep-is-subject: a session that never reports back
            } catch is CancellationError {
                await probe.markCancelled()
                throw CancellationError()
            }
            throw Boom()
        })
        let keychain = InMemorySecretStore()
        let model = DeployModel(command: command, logCenter: LogCenter(), keychain: keychain, oauthSignIn: oauthSignIn)
        let directory = FileManager.default.temporaryDirectory

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        model.beginSignInWithCloudflare()
        while model.tokenVerification != .checking { await Task.yield() }

        model.cancelTokenPrompt()
        await model.signInTask?.value

        let sawCancellation = await probe.sawCancellation
        #expect(sawCancellation)
        let tokenPromptPresented = model.tokenPromptPresented
        #expect(!tokenPromptPresented)
        let tokenVerification = model.tokenVerification
        #expect(tokenVerification == .idle)
    }

    @Test("signInWithCloudflare shows a stall hint and logs once the grace period passes (#1951)")
    func signInStallHintAppearsAfterGracePeriod() async {
        // The app can't observe whether the system's sign-in window actually appeared, so while a
        // sign-in is still pending after the grace period it advises rather than guesses: the
        // sheet gains a hint that points at Cancel, and the Debug pane gets the likely cause.
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        struct Boom: Error {}
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: GatedDeployExecutor())
        let client = CloudflareOAuthClient(
            scope: "workers_scripts",
            discoveryURL: URL(string: "https://dash.cloudflare.com/.well-known/openid-configuration")!,
            transport: { req in
                let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let json = #"{"authorization_endpoint":"https://dash.cloudflare.com/oauth2/auth","token_endpoint":"https://dash.cloudflare.com/oauth2/token"}"#
                return (Data(json.utf8), response)
            })
        let oauthSignIn = CloudflareOAuthSignIn(client: client, present: { _ in
            try await Task.sleep(for: .seconds(60)) // sleep-is-subject: a session that never reports back
            throw Boom()
        })
        let keychain = InMemorySecretStore()
        let logCenter = LogCenter()
        let model = DeployModel(
            command: command, logCenter: logCenter, keychain: keychain, oauthSignIn: oauthSignIn,
            signInStallHintDelay: .milliseconds(10))
        let directory = FileManager.default.temporaryDirectory

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        model.beginSignInWithCloudflare()
        while model.signInHint == nil { await Task.yield() }

        let hint = model.signInHint
        #expect(hint?.contains("Cancel") == true)
        let tokenVerification = model.tokenVerification
        #expect(tokenVerification == .checking)
        let loggedLines = await logCenter.snapshot()
        #expect(loggedLines.contains { $0.source == "cloudflare-oauth-sign-in" && $0.text.contains("Associated Domains") })

        model.cancelTokenPrompt()
        await model.signInTask?.value
        let hintAfterCancel = model.signInHint
        #expect(hintAfterCancel == nil)
    }

    @Test("signInWithCloudflare surfaces a rejected session as a failure, not a silent cancel (#1951)")
    func signInRejectedBeforePresentingSurfacesDiagnostic() async {
        // Regression for the second half of #1951: once the session is started on the main thread,
        // macOS delivers the "not associated with domain" rejection as `canceledLogin` (code 1),
        // which the model used to treat as the user closing the sheet — back to `.idle` with no
        // message and nothing in the Debug pane. The presenter now classifies that as
        // `sessionRejectedBeforePresenting`; the model must surface it like `sessionFailedToStart`.
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: GatedDeployExecutor())
        let client = CloudflareOAuthClient(
            scope: "workers_scripts",
            discoveryURL: URL(string: "https://dash.cloudflare.com/.well-known/openid-configuration")!,
            transport: { req in
                let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let json = #"{"authorization_endpoint":"https://dash.cloudflare.com/oauth2/auth","token_endpoint":"https://dash.cloudflare.com/oauth2/token"}"#
                return (Data(json.utf8), response)
            })
        let reason = "Application with identifier M34HBJZNYA.io.dwk.anglesite is not associated with domain auth.anglesite.dwk.io."
        let oauthSignIn = CloudflareOAuthSignIn(client: client, present: { _ in
            throw CloudflareOAuthPresentationError.sessionRejectedBeforePresenting(reason: reason)
        })
        let keychain = InMemorySecretStore()
        let logCenter = LogCenter()
        let model = DeployModel(command: command, logCenter: logCenter, keychain: keychain, oauthSignIn: oauthSignIn)
        let directory = FileManager.default.temporaryDirectory

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        await model.signInWithCloudflare()

        // See the comment on `tokenPromptPresented` in `signInFailureStaysOnSheet` for why this
        // binds to a local before asserting rather than `#expect(model.x)` directly.
        let tokenPromptPresented = model.tokenPromptPresented
        #expect(tokenPromptPresented)
        guard case .failed(let message, _) = model.tokenVerification else {
            Issue.record("expected .failed, got \(model.tokenVerification)"); return
        }
        // #2292: the owner line leaves the signing diagnosis to the Debug pane.
        #expect(message == DeployModel.signInDidNotOpenMessage)
        #expect(!message.contains("Associated Domains"))
        #expect(!message.contains("Debug pane"))

        let loggedLines = await logCenter.snapshot()
        #expect(loggedLines.contains { $0.source == "cloudflare-oauth-sign-in" && $0.text.contains(reason) })
    }

    /// A unique per-test site directory with a content license already recorded, so the deploy
    /// tests that use this helper (all of which are exercising something other than the
    /// first-publish license gate, #999) reach their actual pipeline step instead of parking on
    /// it.
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeployModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try LicensingStore(sourceDirectory: url).save(LicensingPolicy(licenseChosen: true))
        return url
    }

    private func makeLicenseGateSiteDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeployModelLicenseGateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("deploy() presents the license gate instead of running when no license has been chosen")
    func deployPresentsLicenseGateWhenUnchosen() throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let model = DeployModel(
            command: command, logCenter: LogCenter(), keychain: InMemorySecretStore(),
            tokenAvailabilityOverride: { true })
        let directory = try makeLicenseGateSiteDirectory()

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])

        let licenseGatePresented = model.licenseGatePresented
        let isRunning = model.isRunning
        #expect(licenseGatePresented)
        #expect(!isRunning)
    }

    @Test("confirmLicenseChoice saves the policy and resumes the parked deploy")
    func confirmLicenseChoiceSavesAndResumes() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let model = DeployModel(
            command: command, logCenter: LogCenter(), keychain: InMemorySecretStore(),
            tokenAvailabilityOverride: { true })
        let directory = try makeLicenseGateSiteDirectory()

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        let licenseGatePresentedBeforeConfirm = model.licenseGatePresented
        #expect(licenseGatePresentedBeforeConfirm)

        let ccBY = LicenseCatalog.entries.first { $0.id == "cc-by-4.0" }!.ref
        await model.confirmLicenseChoice(ccBY)
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the parked deploy to finish after confirming the license") { !model.isRunning }

        let licenseGatePresentedAfterConfirm = model.licenseGatePresented
        #expect(!licenseGatePresentedAfterConfirm)
        guard case .succeeded = model.phase else {
            Issue.record("expected the parked deploy to run after confirming a license, got \(model.phase)")
            return
        }

        let policy = try LicensingStore(sourceDirectory: directory).load()
        #expect(policy.licenseChosen)
        #expect(policy.defaultLicense == ccBY)
        #expect(policy.usage.aiTrain == .yes)
    }

    @Test("confirming All rights reserved (nil) still marks the choice made")
    func confirmAllRightsReservedMarksChosen() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let model = DeployModel(
            command: command, logCenter: LogCenter(), keychain: InMemorySecretStore(),
            tokenAvailabilityOverride: { true })
        let directory = try makeLicenseGateSiteDirectory()

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        await model.confirmLicenseChoice(nil)
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the parked deploy to finish after confirming the license") { !model.isRunning }

        let policy = try LicensingStore(sourceDirectory: directory).load()
        #expect(policy.licenseChosen)
        #expect(policy.defaultLicense == nil)
    }

    /// An EmDash site package (#2116) whose Workers plan question is unanswered. `licenseChosen`
    /// decides whether the license gate comes first.
    private func makeEmDashSite(licenseChosen: Bool) throws -> AnglesitePackage {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeployModelWorkersPlanTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let (package, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("News.anglesite"), displayName: "News", kind: .emdash)
        if licenseChosen {
            try LicensingStore(sourceDirectory: package.sourceURL).save(LicensingPolicy(licenseChosen: true))
        }
        return package
    }

    private func makeGatedModel(_ executor: GatedDeployExecutor) -> DeployModel {
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        return DeployModel(
            command: command, logCenter: LogCenter(), keychain: InMemorySecretStore(),
            tokenAvailabilityOverride: { true })
    }

    @Test("an EmDash site asks about the Workers plan after the license gate, then publishes on an answer")
    func workersPlanQuestionFollowsLicenseGateAndResumes() async throws {
        let executor = GatedDeployExecutor()
        let model = makeGatedModel(executor)
        let site = try makeEmDashSite(licenseChosen: false)

        model.deploy(siteID: "s", siteDirectory: site.sourceURL, configDirectory: site.configURL, currentRoutes: [])
        let licenseFirst = model.licenseGatePresented
        let planBeforeLicense = model.workersPlanQuestionPresented
        #expect(licenseFirst)
        #expect(!planBeforeLicense)

        // Choosing a license resumes the deploy, which now parks on the plan question.
        await model.confirmLicenseChoice(nil)
        let planAfterLicense = model.workersPlanQuestionPresented
        let runningBeforeAnswer = model.isRunning
        #expect(planAfterLicense)
        #expect(!runningBeforeAnswer)

        await model.answerWorkersPlan(paid: true)
        let planAfterAnswer = model.workersPlanQuestionPresented
        let runningAfterAnswer = model.isRunning
        #expect(!planAfterAnswer)
        #expect(runningAfterAnswer, "answering should resume the parked publish")
        #expect(try SiteConfigStore.read(from: site.configURL).emdashWorkersPaidPlan == true)

        // The resumed publish runs through the EmDash target, whose first step provisions the
        // site's database. That provisioning (and everything after it) is `EmDashDeployTarget`'s
        // own tests' business; this gated executor doesn't script cf's output for it, so the
        // publish stops there (#2237). What this test owns is that the answer resumed it.
        try await waitUntil("the resumed publish to finish after answering the Workers plan question") { !model.isRunning }
        let ranEmDashProvisioning = await executor.cfSubcommands.contains { $0.prefix(2) == ["d1", "list"] }
        #expect(ranEmDashProvisioning, "the resumed publish should run the EmDash target, got \(model.phase)")
    }

    /// A site that is a copy of another website (#1615), with its license chosen.
    private func makeCopiedSite() throws -> URL {
        let directory = try temporaryDirectory()
        try SiteConfigStore.write(
            SiteSettings(copiedWebsite: CopiedWebsite(address: URL(string: "https://old.example/")!)), to: directory)
        return directory
    }

    @Test("a copied website publishes only after the proof that it's the owner's (#1615)", arguments: [true, false])
    func copiedWebsiteNeedsProof(isOwners: Bool) async throws {
        let executor = GatedDeployExecutor()
        let model = DeployModel(
            command: DeployCommand(
                target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor),
            logCenter: LogCenter(), keychain: InMemorySecretStore(), tokenAvailabilityOverride: { true },
            websiteProof: WebsiteProof(ownsDomain: { _ in isOwners }, transport: { _, _ in throw URLError(.notConnectedToInternet) }, logCenter: LogCenter()))
        let directory = try makeCopiedSite()

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        let (isAsking, isWaiting, runsBefore) = (model.websiteProof.isPresented, model.isWaitingForAnswerToPublish, model.isRunning)
        #expect(isAsking && isWaiting && !runsBefore)
        await model.websiteProof.work?.value

        if isOwners {
            try await executor.waitUntilBuildIsParked()
            await executor.resumeBuild()
            try await waitUntil("the publish to finish after the proof") { !model.isRunning }
        } else {
            let (stillAsks, isRunning) = (model.websiteProof.isPresented, model.isRunning)
            #expect(stillAsks && !isRunning)
            model.websiteProof.cancel()
            let isWaitingAfterCancel = model.isWaitingForAnswerToPublish
            #expect(!isWaitingAfterCancel)
        }
    }

    @Test("a copied website without the proof isn't published from outside the window, and shows no sheet")
    func copiedWebsiteOnRequest() async throws {
        let model = DeployModel(logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let directory = try makeCopiedSite()
        let result = await model.deployOnRequest(
            siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [], containerControlProvider: { nil })
        #expect(result == .failed(reason: DeployModel.NotReady.websiteUnproven.ownerReason, exitCode: nil))
        let isPresented = model.websiteProof.isPresented
        #expect(!isPresented)
    }

    @Test("cancelling the Workers plan question publishes nothing and asks again next time")
    func cancellingWorkersPlanQuestionAsksAgain() async throws {
        let model = makeGatedModel(GatedDeployExecutor())
        let site = try makeEmDashSite(licenseChosen: true)

        model.deploy(siteID: "s", siteDirectory: site.sourceURL, configDirectory: site.configURL, currentRoutes: [])
        let presented = model.workersPlanQuestionPresented
        #expect(presented)

        model.cancelWorkersPlanQuestion()
        let presentedAfterCancel = model.workersPlanQuestionPresented
        let runningAfterCancel = model.isRunning
        #expect(!presentedAfterCancel)
        #expect(!runningAfterCancel)
        #expect(try SiteConfigStore.read(from: site.configURL).emdashWorkersPaidPlan == nil)

        // Nothing is parked, so a stray answer says so instead of publishing.
        await model.answerWorkersPlan(paid: false)
        let runningAfterStrayAnswer = model.isRunning
        #expect(!runningAfterStrayAnswer)
        #expect(model.workersPlanQuestionError != nil)

        model.deploy(siteID: "s", siteDirectory: site.sourceURL, configDirectory: site.configURL, currentRoutes: [])
        let presentedAgain = model.workersPlanQuestionPresented
        #expect(presentedAgain)
    }

    /// Automatic publishing starts only after the owner's first publish.
    private func recordPublishedBefore(_ configDirectory: URL) async throws {
        try await SiteConfigStore(configDirectory: configDirectory).update { @Sendable in $0.workerDeployed = true }
    }

    @Test("an edit never publishes a site that its owner hasn't published yet")
    func deployAutomaticallyWaitsForTheFirstPublish() async throws {
        let control = ScriptedContainerControl()
        let model = DeployModel(
            command: DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] })),
            logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        // Everything else that a publish needs is there: a sign-in, a license and a container.
        let dir = try temporaryDirectory()

        let result = await model.deployAutomatically(
            siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
            containerControlProvider: { (siteID: "s", control: control) })

        #expect(result == .deferred(reason: "the site hasn't been published yet"))
        #expect(await control.builds == 0)
        guard case .idle = model.phase else {
            Issue.record("expected nothing to start, got \(model.phase)")
            return
        }
    }

    @Test("deployAutomatically defers when a license hasn't been chosen")
    func deployAutomaticallyDefersWithoutLicense() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let model = DeployModel(
            command: command, logCenter: LogCenter(), keychain: InMemorySecretStore(),
            tokenAvailabilityOverride: { true })
        let directory = try makeLicenseGateSiteDirectory()
        try await recordPublishedBefore(directory)

        let result = await model.deployAutomatically(
            siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [],
            containerControlProvider: { nil })

        guard case .deferred(let reason) = result else {
            Issue.record("expected .deferred, got \(result)")
            return
        }
        #expect(reason.contains("license"))
    }

    @Test("a publish that finds the Bluesky sign-in ended says so once, also without a window prompt (#1485)")
    func endedBlueskySignInIsShown() async throws {
        let control = ScriptedContainerControl()
        let keychain = InMemorySecretStore()
        let account = SecretAccounts.atprotoOAuthSession(siteID: "s")
        let fields = #""did":"did:plc:a","pdsURL":"https://pds.example.com","issuer":"https://auth.example.com","#
            + #""tokenEndpoint":"https://auth.example.com/token""#
        try keychain.write(#"{\#(fields),"tokens":{"accessToken":"a","dpopKey":"AQ=="}}"#, account: account)
        let model = DeployModel(
            command: DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] })),
            logCenter: LogCenter(), keychain: keychain, tokenAvailabilityOverride: { true })
        let dir = try temporaryDirectory()
        try await recordPublishedBefore(dir)
        func publish() async -> InvisiblePublishQueue.Result {
            await model.deployAutomatically(
                siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
                containerControlProvider: { (siteID: "s", control: control) })
        }

        let first = Task { await publish() }
        try await waitUntil("the build to start") { await control.builds == 1 }
        try keychain.write("{\(fields)}", account: account)
        await control.finishBuild()
        guard case .succeeded = await first.value else {
            Issue.record("expected the publish to succeed, got \(model.phase)")
            return
        }
        #expect(model.skippedBluesky)
        #expect(model.drawerPresented)

        // The next one is no news, so it doesn't open the drawer again.
        _ = await publish()
        #expect(model.skippedBluesky)
        #expect(!model.drawerPresented)
    }

    // MARK: - deployOnRequest (#2616)

    @Test("a publish asked for outside the window runs in the site's container and shows nothing")
    func deployOnRequestRunsInTheContainer() async throws {
        let fake = RecordingLocalContainerControl()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }))
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let dir = try temporaryDirectory()

        _ = await model.deployOnRequest(
            siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
            containerControlProvider: { (siteID: "s", control: fake) })

        let calls = await fake.execCalls
        #expect(!calls.isEmpty, "expected at least one step to run in the site's container")
        let isRunning = model.isRunning
        let drawerPresented = model.drawerPresented
        let blockedPresented = model.blockedPresented
        #expect(!isRunning)
        #expect(!drawerPresented)
        #expect(!blockedPresented)
    }

    @Test("a publish asked for outside the window says why it can't start, and shows no sheet")
    func deployOnRequestSaysWhyItCannotStart() async throws {
        func answer(signedIn: Bool, licensed: Bool) async throws -> DeployCommand.Result {
            let model = DeployModel(logCenter: LogCenter(), tokenAvailabilityOverride: { signedIn })
            let dir = licensed ? try temporaryDirectory() : try makeLicenseGateSiteDirectory()
            let result = await model.deployOnRequest(
                siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
                containerControlProvider: { nil })
            let tokenPromptPresented = model.tokenPromptPresented
            let licenseGatePresented = model.licenseGatePresented
            #expect(!tokenPromptPresented)
            #expect(!licenseGatePresented)
            return result
        }
        typealias NotReady = DeployModel.NotReady
        #expect(try await answer(signedIn: false, licensed: true) == .failed(reason: NotReady.signInMissing.ownerReason, exitCode: nil))
        #expect(try await answer(signedIn: true, licensed: false) == .failed(reason: NotReady.licenseNotChosen.ownerReason, exitCode: nil))
        #expect(try await answer(signedIn: true, licensed: true) == .failed(reason: NotReady.runtimeNotReady.ownerReason, exitCode: nil))
    }

    @Test("a publish asked for outside the window doesn't start while another one runs")
    func deployOnRequestWaitsItsTurn() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let dir = try temporaryDirectory()
        model.deploy(siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [])
        try await executor.waitUntilBuildIsParked()

        let result = await model.deployOnRequest(
            siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
            containerControlProvider: { nil })
        #expect(result == .failed(reason: DeployModel.NotReady.operationRunning.ownerReason, exitCode: nil))

        await executor.resumeBuild()
        try await waitUntil("the first publish to finish") { !model.isRunning }
        guard case .succeeded = model.phase else {
            Issue.record("expected the first publish to finish normally, got \(model.phase)")
            return
        }
    }

    @Test("a publish without a window prompt doesn't start when other work began while it waited for the container")
    func unattendedPublishLooksAgainAfterTheWait() async throws {
        let control = ScriptedContainerControl()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }))
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let dir = try temporaryDirectory()

        let asked = await model.deployOnRequest(
            siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
            containerControlProvider: { (siteID: "s", control: control) },
            isOtherWorkRunning: { true })
        #expect(asked == .failed(reason: DeployModel.NotReady.operationRunning.ownerReason, exitCode: nil))

        try await recordPublishedBefore(dir)
        let automatic = await model.deployAutomatically(
            siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
            containerControlProvider: { (siteID: "s", control: control) },
            isOtherWorkRunning: { true })
        guard case .deferred = automatic else {
            Issue.record("expected .deferred, got \(automatic)")
            return
        }
        #expect(await control.builds == 0)
    }

    @Test("a Cancel from Siri during the build stops the publish, as the drawer's Cancel does")
    func cancelOnRequestDuringBuild() async throws {
        let control = ScriptedContainerControl()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }))
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let dir = try temporaryDirectory()

        let request = Task {
            await model.deployOnRequest(
                siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
                containerControlProvider: { (siteID: "s", control: control) })
        }
        try await waitUntil("the build to start") { await control.builds == 1 }
        request.cancel()

        #expect(await request.value == .failed(reason: PublishCancellation.canceledReason, exitCode: nil))
        guard case .canceled = model.phase else {
            Issue.record("expected .canceled, got \(model.phase)")
            return
        }
        #expect(await control.uploads == 0)
        let failureSummary = model.failureSummary
        #expect(failureSummary == nil)
    }

    @Test("the drawer's Cancel also stops a publish that Siri started")
    func cancelInTheWindowStopsAPublishOnRequest() async throws {
        let control = ScriptedContainerControl()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }))
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let dir = try temporaryDirectory()

        let request = Task {
            await model.deployOnRequest(
                siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
                containerControlProvider: { (siteID: "s", control: control) })
        }
        try await waitUntil("the build to start") { await control.builds == 1 }
        let stopped = model.cancelPublish()
        #expect(stopped)

        #expect(await request.value == .failed(reason: PublishCancellation.canceledReason, exitCode: nil))
        #expect(await control.uploads == 0)
    }

    @Test("a Cancel from Siri before the build waits for it, then stops the publish")
    func cancelOnRequestBeforeBuild() async throws {
        let control = ScriptedContainerControl()
        let signIn = AccountLookupLatch()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: {
            _ = await signIn.wait()
            return "test-token"
        },
        workerScriptNamesSource: { _ in [] }))
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let dir = try temporaryDirectory()

        let request = Task {
            await model.deployOnRequest(
                siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
                containerControlProvider: { (siteID: "s", control: control) })
        }
        try await waitUntil("the publish to read the sign-in") { await signIn.isWaiting }
        request.cancel()
        await signIn.open()

        #expect(await request.value == .failed(reason: PublishCancellation.canceledReason, exitCode: nil))
        #expect(await control.builds == 0)
        #expect(await control.uploads == 0)
    }

    @Test("a Cancel from Siri once the upload has started doesn't stop it, and the address is reported")
    func cancelOnRequestDuringUpload() async throws {
        let control = ScriptedContainerControl()
        let accountLookup = AccountLookupLatch()
        // Held open between the gate's commit and the upload itself, as in
        // `stopWithdrawnWhenGateCommits`.
        let command = DeployCommand(target: CloudflareDeployTarget(
            tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }, accountIDSource: { _ in await accountLookup.wait() }))
        let model = DeployModel(command: command, logCenter: LogCenter(), tokenAvailabilityOverride: { true })
        let dir = try temporaryDirectory()

        let request = Task {
            await model.deployOnRequest(
                siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
                containerControlProvider: { (siteID: "s", control: control) })
        }
        await control.finishBuild()
        try await waitUntil("the publish to reach the account lookup") { await accountLookup.isWaiting }
        request.cancel()
        await accountLookup.open()

        guard case .succeeded(let url, _) = await request.value else {
            Issue.record("expected the publish to finish")
            return
        }
        #expect(url.absoluteString == "https://test.example.workers.dev")
        #expect(await control.uploads == 1)
    }

    /// `activeWorkerIDs` only take effect with a matching catalog entry.
    private func modelWithWorker(_ id: String) -> DeployModel {
        let worker = WorkerDescriptor(
            id: id, displayName: id, description: "d", group: "social",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false))
        return DeployModel(
            command: DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] })),
            logCenter: LogCenter(), tokenAvailabilityOverride: { true }, workerCatalog: { [worker] })
    }

    @Test("a publish from Siri after a Fediverse handle change sends the owner to Publish Site")
    func deployOnRequestNeedsHandleAnswer() async throws {
        let control = ScriptedContainerControl()
        let model = modelWithWorker(WorkerComposition.activitypubWorkerID)
        let dir = try temporaryDirectory()
        try await SiteConfigStore(configDirectory: dir).update {
            $0.activeWorkerIDs = [WorkerComposition.activitypubWorkerID]
            $0.lastDeployedAPUsername = "old"
        }
        try "AP_USERNAME=new\n".write(
            to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        // Something already sent to followers is what makes the change worth asking about.
        try ActivityPubOutboxLedger(entries: [
            .init(canonicalURL: "https://example.com/a", activityID: "1", syncedAt: Date(timeIntervalSince1970: 0))
        ]).save(to: dir)

        let result = await model.deployOnRequest(
            siteID: "s", siteDirectory: dir, configDirectory: dir, currentRoutes: [],
            containerControlProvider: { (siteID: "s", control: control) })

        #expect(result == .failed(reason: DeployModel.handleChangeQuestionReason, exitCode: nil))
        let presented = model.activityPubHandleRenameConfirmationPresented
        #expect(!presented)
        #expect(await control.builds == 0)
    }

    /// The security-relevant path through `confirmLicenseChoice`: `LicensingStore.save` refuses
    /// an unsafe license URL, so nothing is persisted and nothing may publish. The deploy has to
    /// stay parked (not silently abandoned) and the user has to get a plain-language message
    /// rather than the raw Swift error, which carries the rejected URL in developer syntax.
    @Test("confirmLicenseChoice surfaces a save failure and keeps the deploy parked")
    func confirmLicenseChoiceSaveFailureKeepsDeployParked() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let model = DeployModel(
            command: command, logCenter: LogCenter(), keychain: InMemorySecretStore(),
            tokenAvailabilityOverride: { true })
        let directory = try makeLicenseGateSiteDirectory()

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        await model.confirmLicenseChoice(LicenseRef(url: "ftp://example.com/l", name: "Bad"))

        let error = model.licenseGateError
        #expect(error?.summary.contains("ftp://example.com/l") == true)
        #expect(error?.summary.contains("https://") == true)
        // Not Swift's raw error description, which renders as `unsafeLicenseURL("…")`.
        #expect(error?.summary.contains("unsafeLicenseURL") == false)

        // The gate stays up and the deploy stays parked, so Continue can be retried.
        let stillPresented = model.licenseGatePresented
        let isRunning = model.isRunning
        #expect(stillPresented)
        #expect(!isRunning)

        // Nothing was written, so the site still has no recorded choice.
        let policy = try LicensingStore(sourceDirectory: directory).load()
        #expect(!policy.licenseChosen)
        #expect(policy.defaultLicense == nil)

        // The parked deploy is still there: a valid choice now resumes it.
        await model.confirmLicenseChoice(nil)
        try await executor.waitUntilBuildIsParked()
        await executor.resumeBuild()
        try await waitUntil("the parked deploy to finish after a valid license choice") { !model.isRunning }
        guard case .succeeded = model.phase else {
            Issue.record("expected the still-parked deploy to run after a valid choice, got \(model.phase)")
            return
        }
    }

    @Test("cancelLicenseGate abandons the attempt without recording a choice")
    func cancelLicenseGateRecordsNothing() async throws {
        let executor = GatedDeployExecutor()
        let command = DeployCommand(target: CloudflareDeployTarget(tokenSource: { "test-token" }, workerScriptNamesSource: { _ in [] }), executor: executor)
        let model = DeployModel(
            command: command, logCenter: LogCenter(), keychain: InMemorySecretStore(),
            tokenAvailabilityOverride: { true })
        let directory = try makeLicenseGateSiteDirectory()

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        model.cancelLicenseGate()

        let dismissed = model.licenseGatePresented
        let isRunning = model.isRunning
        #expect(!dismissed)
        #expect(!isRunning)
        #expect(model.licenseGateError == nil)
        #expect(!((try? LicensingStore(sourceDirectory: directory).load())?.licenseChosen ?? false))

        // The gate is not weakened by having a Cancel: the next Deploy hits it again.
        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        let presentedAgain = model.licenseGatePresented
        let stillNotRunning = model.isRunning
        #expect(presentedAgain)
        #expect(!stillNotRunning)
    }
}

/// Thread-safe invocation counter for a `DeployModel.ContainerControlProvider` under test —
/// proves the provider closure itself (not a resolved value) crosses the token-prompt/rename
/// retry boundary (#823).
private actor ProviderCallCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

/// A `LocalContainerControl` that records every `exec` call's siteID/argv, so a test can assert
/// deploy steps actually routed through the control resolved via `containerControlProvider`
/// rather than the host path. Mirrors `FakeLocalContainerControl` in `AnglesiteCoreTests` (not
/// reusable here directly — it lives in a different test target).
private actor RecordingLocalContainerControl: LocalContainerControl {
    private(set) var execCalls: [(siteID: String, argv: [String])] = []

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
    ) async throws -> URL {
        URL(string: "http://127.0.0.1:3")!
    }

    func stopWorkersDev(siteID: String) async throws {}

    func exec(
        siteID: String, argv: [String], environment: [String: String], workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> ContainerExecResult {
        execCalls.append((siteID: siteID, argv: argv))
        // Valid scan JSON so a preflight step reached mid-pipeline doesn't just fail parsing —
        // only the routing (was `exec` called at all) matters to this test.
        return ContainerExecResult(exitCode: 0, stdout: #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#, stderr: "")
    }

    func execInteractive(
        siteID: String, argv: [String], environment: [String: String], workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> InteractiveExecHandle {
        InteractiveExecHandle(write: { _ in }, terminate: {})
    }
}

/// A container whose build runs until ``finishBuild()`` or the publish's task is canceled, and
/// whose other steps succeed (#2616).
private actor ScriptedContainerControl: LocalContainerControl {
    private(set) var builds = 0
    private(set) var uploads = 0
    private let buildMayFinish: AsyncStream<Void>
    private let releaseBuild: AsyncStream<Void>.Continuation

    init() {
        (buildMayFinish, releaseBuild) = AsyncStream.makeStream(of: Void.self)
    }

    /// Lets the build end; may be called before it starts.
    func finishBuild() { releaseBuild.finish() }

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
    ) async throws -> URL {
        throw LocalContainerError.virtualizationUnavailable
    }

    func stopWorkersDev(siteID: String) async throws {}

    func exec(
        siteID: String, argv: [String], environment: [String: String], workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> ContainerExecResult {
        func answer(_ stdout: String) -> ContainerExecResult {
            ContainerExecResult(exitCode: 0, stdout: stdout, stderr: "")
        }
        if argv.contains("anglesite-publish-checkout") {
            return answer(String(repeating: "a", count: 40))
        }
        if argv.contains("scripts/pre-deploy-check.ts") {
            return answer(#"{"version":1,"ok":true,"failures":[],"warnings":[]}"#)
        }
        if argv.contains(where: { $0.contains("npm run build") }) {
            builds += 1
            for await _ in buildMayFinish {}   // also ends when the task is canceled
            try Task.checkCancellation()
            return answer("")
        }
        if argv.contains(where: { $0.contains("--no-provision") }) {
            uploads += 1
            return answer("Published test (0.1 sec)\n  https://test.example.workers.dev")
        }
        return answer("")
    }

    func execInteractive(
        siteID: String, argv: [String], environment: [String: String], workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> InteractiveExecHandle {
        InteractiveExecHandle(write: { _ in }, terminate: {})
    }
}

/// Holds `CloudflareDeployTarget`'s account lookup open until the test releases it (#2322).
private actor AccountLookupLatch {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    var isWaiting: Bool { continuation != nil }

    func wait() async -> String? {
        if !released { await withCheckedContinuation { continuation = $0 } }
        return nil
    }

    func open() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}
