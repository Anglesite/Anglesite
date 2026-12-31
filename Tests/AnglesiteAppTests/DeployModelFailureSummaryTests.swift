import Foundation
import Synchronization
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// What the publish drawer gets when a publish fails: a summary for a tool's failure only, about the
/// step that failed.
@Suite("DeployModel failure summary")
@MainActor
struct DeployModelFailureSummaryTests {
    private struct Offline: Error {}

    private final class SpySummarizer: DeployFailureSummarizing {
        private let received = Mutex<[DeployFailureSummaryRequest]>([])
        var requests: [DeployFailureSummaryRequest] { received.withLock { $0 } }

        func summarize(
            _ request: DeployFailureSummaryRequest, siteID: String, siteDirectory: URL
        ) async -> DeployFailureSummary? {
            received.withLock { $0.append(request) }
            return DeployFailureSummary(summary: "why", likelyCause: "", suggestedFix: "")
        }
    }

    /// Logs a line from each step, and fails the upload.
    private struct FailingUpload: DeployExecutor {
        let logCenter: LogCenter

        func run(step: DeployStep, siteDirectory: URL, environment: [String: String], source: String) async -> DeployStepResult {
            switch step {
            case .build:
                await logCenter.append(source: source, stream: .stdout, text: "the build wrote utm-codes.ts")
                return .init(exitCode: 0, output: "")
            case .preflight:
                return .init(exitCode: 0, output: #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#)
            case .deploy:
                await logCenter.append(source: source, stream: .stdout, text: "[ERROR] the upload was refused")
                return .init(exitCode: 1, output: "")
            case .bundleUpload, .githubPagesPublish, .cfSubcommand:
                return .init(exitCode: 0, output: "")
            }
        }
    }

    /// Publishes a site to its end, and returns the model and what was summarized.
    private func publish(
        names: @escaping CloudflareDeployTarget.WorkerScriptNamesSource
    ) async throws -> (DeployModel, [DeployFailureSummaryRequest]) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeployModelFailureSummaryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // The first publish asks for a license, unless there is one (#999).
        try LicensingStore(sourceDirectory: directory).save(LicensingPolicy(licenseChosen: true))
        let logCenter = LogCenter(), summarizer = SpySummarizer()
        let model = DeployModel(
            command: DeployCommand(
                target: CloudflareDeployTarget(tokenSource: { "tok" }, workerScriptNamesSource: names),
                executor: FailingUpload(logCenter: logCenter)),
            logCenter: logCenter, summarizer: summarizer, tokenAvailabilityOverride: { true })

        model.deploy(siteID: "s", siteDirectory: directory, configDirectory: directory, currentRoutes: [])
        try await waitUntil("the publish to fail") {
            if case .failed = model.phase { return !model.summarizing }
            return false
        }
        return (model, summarizer.requests)
    }

    @Test("a name check that Cloudflare didn't answer gets the app's own words, and no summary")
    func nameCheck() async throws {
        let (model, requests) = try await publish(names: { _ in throw Offline() })

        #expect(requests.isEmpty)
        let summary = model.failureSummary
        #expect(summary == nil)
        guard case .failed(let reason, let exitCode) = model.phase else { return }
        let shown = OwnerFacingCopy.operation(reason: reason, exitCode: exitCode)
        #expect(shown.summary.contains("couldn't check if another site on your Cloudflare account has this site's name"))
        let detail = shown.detail
        #expect(detail == reason)
    }

    @Test("a failed upload is summarized from the upload's log alone")
    func upload() async throws {
        let (model, requests) = try await publish(names: { _ in [] })
        // The summary arrives after the phase.
        try await waitUntil("the summary") { model.failureSummary != nil }

        let request = try #require(requests.first)
        #expect(request.step == .uploading)
        #expect(request.log.contains("the upload was refused"))
        #expect(!request.log.contains("utm-codes.ts"))
    }
}
