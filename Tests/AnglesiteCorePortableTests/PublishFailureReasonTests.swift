// What a failed publish says, for each step that can fail: which step the owner reads about, and
// whether the on-device model gets anything to summarize.
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Why a publish failed")
struct PublishFailureReasonTests {
    private struct Refused: Error {}

    /// A step of a publish, and what it answers when it fails.
    struct FailedStep: Sendable, CustomTestStringConvertible {
        let testDescription: String
        /// The step's key in `FakeExecutor`, and its answer.
        let step: String
        let answer: DeployStepResult
        let kind: OwnerPhrasing.OperationKind
        /// The step that the summary is about, or `nil` for a failure that gets none.
        let summarized: DeployFailureSummaryRequest.Step?
    }

    private static let failedSteps: [FailedStep] = [
        .init(testDescription: "the build", step: "build", answer: .init(exitCode: 1, output: "canceled"),
              kind: .buildFailed, summarized: .buildingPages),
        .init(testDescription: "a build that was stopped", step: "build", answer: .init(exitCode: nil, output: ""),
              kind: .buildInterrupted, summarized: nil),
        .init(testDescription: "a build with no container", step: "build",
              answer: .init(exitCode: nil, output: HostNodeRetirement.reason("site build")),
              kind: .siteCopyUnavailable, summarized: nil),
        .init(testDescription: "a build whose container stopped answering", step: "build",
              answer: .init(exitCode: nil, output: "\(DeployStepResult.lostContactReason): canceled"),
              kind: .siteCopyUnavailable, summarized: nil),
        .init(testDescription: "the copy of the site's saved history", step: "build",
              answer: .init(exitCode: nil, output: "couldn't get the site's saved history ready to publish: exit 128"),
              kind: .siteCopyUnavailable, summarized: nil),
        .init(testDescription: "the safety check", step: "preflight", answer: .init(exitCode: 1, output: "not a report"),
              kind: .safetyCheckUnavailable, summarized: nil),
        .init(testDescription: "making the site's database", step: "cf d1 create --name news-social",
              answer: .init(exitCode: 1, output: "[10000] cf deploy canceled"),
              kind: .cloudflareSetupFailed, summarized: .settingUpCloudflare),
        .init(testDescription: "a database with no ID", step: "cf d1 create --name news-social",
              answer: .init(exitCode: 0, output: "{}"),
              kind: .cloudflareSetupFailed, summarized: .settingUpCloudflare),
        .init(testDescription: "making the site's database with no publish tool", step: "cf d1 create --name news-social",
              answer: .init(
                  exitCode: CloudflareInvocation.toolMissingExitCode, output: CloudflareInvocation.toolMissingReason + "\n"),
              kind: .unknown, summarized: nil),
        .init(testDescription: "the upload", step: "deploy", answer: .init(exitCode: 1, output: "canceled"),
              kind: .publishRejected, summarized: .uploading),
        .init(testDescription: "the build of the site's server code", step: "deploy",
              answer: .init(
                  exitCode: CloudflareInvocation.staticSiteWorkerBuildFailedExitCode,
                  output: CloudflareInvocation.staticSiteWorkerBuildFailedReason),
              kind: .buildFailed, summarized: .buildingServerCode),
        .init(testDescription: "an upload whose container stopped answering", step: "deploy",
              answer: .init(exitCode: nil, output: "\(DeployStepResult.lostContactReason): gone"),
              kind: .publishInterrupted, summarized: nil),
        .init(testDescription: "an upload that printed no address", step: "deploy", answer: .init(exitCode: 0, output: "ok"),
              kind: .publishUnconfirmed, summarized: nil),
        .init(testDescription: "a site that doesn't have its server code", step: "deploy",
              answer: .init(
                  exitCode: CloudflareInvocation.staticSiteWorkerMissingExitCode,
                  output: CloudflareInvocation.staticSiteWorkerMissingReason),
              kind: .unknown, summarized: nil),
    ]

    /// A site with one social feature, which needs a database.
    private static func site(
        _ worker: String = "guestbook", outputs: [String: DeployStepResult] = [:]
    ) async throws -> PublishSequenceTests.Fixture {
        try await .init(
            siteConfig: "CF_PROJECT_NAME=news\n", settings: SiteSettings(activeWorkerIDs: [worker]),
            workers: [PublishSequenceTests.worker(worker)], outputs: outputs)
    }

    private static func failure(
        of outcome: PublishSequence.Outcome, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> (reason: String, exitCode: Int32?) {
        switch outcome {
        case .refused(let reason): return (reason, nil)
        case .finished(let published):
            guard case .failed(let reason, let exitCode) = published.result else { break }
            return (reason, exitCode)
        case .handleChangeUnconfirmed: break
        }
        Issue.record("expected a failed publish, got \(outcome)", sourceLocation: sourceLocation)
        throw Refused()
    }

    /// A log with lines of every step, and first the list of the app's own scripts. The last name in
    /// that list is the one that a summary once blamed.
    private static let log: [LogCenter.LogLine] = [
        ("deploy:s", String(repeating: "0a", count: 32) + "  scripts/pre-deploy-check.ts"),
        ("deploy:s", String(repeating: "f1", count: 32) + "  scripts/utm-codes.ts"),
        ("deploy:s:build", "[ERROR] the build's own error"),
        ("worker-provision:s", "[ERROR] the setup's own error"),
        ("deploy:s", "[ERROR] the upload's own error"),
        ("deploy:another-site:build", "[ERROR] another site's error"),
    ].enumerated().map { .init(id: UInt64($0), timestamp: Date(), source: $1.0, stream: .stdout, text: $1.1) }

    @Test("each step that fails has its own kind, and only a tool's failure is summarized", arguments: failedSteps)
    func failedStep(_ failed: FailedStep) async throws {
        let site = try await Self.site(outputs: [failed.step: failed.answer])
        defer { site.remove() }

        let (reason, exitCode) = try Self.failure(of: await site.publish())

        #expect(OwnerPhrasing.operationKind(for: reason) == failed.kind, "\(reason)")
        let request = DeployFailureSummaryRequest(reason: reason, exitCode: exitCode, log: Self.log, siteID: "s")
        #expect(request?.step == failed.summarized)
        // What the owner reads on Siri and Shortcuts has no tool's name in it, except where Anglesite
        // wrote the whole reason.
        if failed.kind != .unknown {
            let sentence = SiteOperations.dialog(forDeploy: .failed(reason: reason, exitCode: exitCode))
            #expect(!sentence.contains("cf ") && !sentence.contains("npm"), "\(sentence)")
        }
    }

    @Test("a summary gets the log of its own step alone", arguments: [
        ("npm run build failed (exit 1)", "[ERROR] the build's own error"),
        (OwnerPhrasing.cloudflareSetupReason + "[10000] no", "[ERROR] the setup's own error"),
        ("cf deploy exited with code 1", "[ERROR] the upload's own error"),
        (CloudflareInvocation.staticSiteWorkerBuildFailedReason, "[ERROR] the upload's own error"),
    ])
    func ownLog(reason: String, expected: String) throws {
        let request = try #require(DeployFailureSummaryRequest(reason: reason, exitCode: 1, log: Self.log, siteID: "s"))
        #expect(request.log == expected)
        #expect(request.reason.hasPrefix(reason))
    }

    @Test("a step that left nothing in the log gets no summary, and a long reason is cut")
    func limits() throws {
        #expect(DeployFailureSummaryRequest(
            reason: "cf deploy exited with code 1", exitCode: 1, log: Array(Self.log.prefix(3)), siteID: "s") == nil)
        // The app's own lines about the step say nothing about the cause.
        let step: [LogCenter.LogLine] = [(ConsoleLevel.group, "build"), (.timeEnd, "build: 12 ms")].map {
            .init(id: 0, timestamp: Date(), source: "deploy:s:build", stream: .stdout, level: $0, text: $1)
        }
        #expect(DeployFailureSummaryRequest(
            reason: "npm run build failed (exit 1)", exitCode: 1, log: step, siteID: "s") == nil)
        let request = try #require(DeployFailureSummaryRequest(
            reason: OwnerPhrasing.cloudflareSetupReason + String(repeating: "x", count: 9_000), exitCode: 1,
            log: Self.log, siteID: "s"))
        #expect(request.reason.count == DeployFailureSummaryRequest.maxReasonCharacters)
    }

    // MARK: Before the build

    @Test("the check of the site's name: the owner reads about that check, with no summary to guess from the log")
    func nameCheck() async throws {
        let site = try await Self.site()
        defer { site.remove() }

        let (reason, exitCode) = try Self.failure(of: await site.publish(whileRunning: { throw PublishSequenceTests.Offline() }))

        #expect(OwnerPhrasing.operationKind(for: reason) == .nameCheckUnavailable)
        #expect(DeployFailureSummaryRequest(reason: reason, exitCode: exitCode, log: Self.log, siteID: "s") == nil)
        #expect(!site.executor.steps.contains("build"))
        let sentence = SiteOperations.dialog(forDeploy: .failed(reason: reason, exitCode: exitCode))
        #expect(sentence.hasPrefix("Anglesite couldn't check if another site on your Cloudflare account has this site's name."))
        #expect(sentence.hasSuffix("then publish again."))
    }

    @Test("a sign-in that is missing, that can't be read, or that Cloudflare refuses")
    func signIn() async throws {
        let targets: [(CloudflareDeployTarget, OwnerPhrasing.OperationKind)] = [
            (.init(tokenSource: { nil }), .cloudflareSignInNeeded),
            (.init(tokenSource: { throw Refused() }), .cloudflareSignInUnreadable),
            (.init(tokenSource: { throw CloudflareOAuthError.refreshUnavailable("offline") }), .cloudflareUnreachable),
            (.init(tokenSource: { "tok" }, workerScriptNamesSource: { _ in throw CloudflareError.unauthorized }),
             .cloudflareSignInNeeded),
        ]
        for (target, kind) in targets {
            let site = try await Self.site()
            defer { site.remove() }
            let (reason, _) = try Self.failure(of: await site.publish(to: target))
            #expect(OwnerPhrasing.operationKind(for: reason) == kind, "\(reason)")
            #expect(DeployFailureSummaryRequest(reason: reason, exitCode: nil, log: Self.log, siteID: "s") == nil)
        }
    }

    @Test("keys that this Mac can't read are not Cloudflare's failure")
    func keys() async throws {
        let site = try await Self.site("activitypub")
        defer { site.remove() }

        let (reason, _) = try Self.failure(of: await site.publish(keys: { _ in throw Refused() }))

        #expect(OwnerPhrasing.operationKind(for: reason) == .keysUnavailable)
        #expect(DeployFailureSummaryRequest(reason: reason, exitCode: nil, log: Self.log, siteID: "s") == nil)
    }

    @Test("the reasons that Anglesite makes itself keep their kind, whatever follows them", arguments: [
        ("couldn't save which endpoints this site has: ", OwnerPhrasing.OperationKind.settingsUnavailable),
        ("couldn't write the Worker's configuration: ", .settingsUnavailable),
        ("couldn't write the EmDash Worker's configuration: ", .settingsUnavailable),
        ("couldn't read this site's settings: ", .settingsUnavailable),
        ("couldn't prepare EmDash's encryption key: ", .keysUnavailable),
        ("invalid Worker name: ", .siteNameUnusable),
        ("worker route claims are invalid: ", .featuresConflict),
        ("couldn't copy the site's Cloudflare settings into the container: ", .siteCopyUnavailable),
        ("couldn't read cf's list of D1 databases: ", .cloudflareSetupFailed),
        ("Container isn't running — ", .siteCopyUnavailable),
    ])
    func ownReasons(start: String, kind: OwnerPhrasing.OperationKind) {
        for rest in ["canceled", "cf deploy exited with code 1", "npm run build failed"] {
            #expect(OwnerPhrasing.operationKind(for: start + rest) == kind)
        }
    }

    @Test("a safety check that can't be confirmed is the safety check's failure")
    func safetyCheckNotConfirmed() throws {
        let reason = try #require(AppOwnedScriptsGate.failureReason(
            for: .runtimeUnverifiable(reason: "couldn't get the site's saved history ready to publish: canceled")))
        #expect(OwnerPhrasing.operationKind(for: reason) == .safetyCheckUnavailable)
    }
}
