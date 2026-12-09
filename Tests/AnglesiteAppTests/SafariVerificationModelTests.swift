import Foundation
import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

private actor StubPass: SafariVerifying {
    private let result: Result<SafariVerificationReport, Error>
    private(set) var capturedPreviewURL: URL?
    private(set) var capturedPort: Int?

    init(result: Result<SafariVerificationReport, Error>) {
        self.result = result
    }

    func run(previewURL: URL, port: Int, connectTimeout: TimeInterval) async throws -> SafariVerificationReport {
        capturedPreviewURL = previewURL
        capturedPort = port
        return try result.get()
    }
}

/// A `SafariVerifying` whose `run` suspends until the test explicitly resolves it — used to
/// exercise a pass still in flight when the sheet is dismissed out from under it, mirroring
/// `DomainModelTests.ControllableATProtoDIDTransport`/`HardenModelTests.ControllableReader`.
private actor ControllablePass: SafariVerifying {
    private var continuation: CheckedContinuation<SafariVerificationReport, Error>?

    func run(previewURL: URL, port: Int, connectTimeout: TimeInterval) async throws -> SafariVerificationReport {
        try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func resolve(with report: SafariVerificationReport) {
        continuation?.resume(returning: report)
        continuation = nil
    }
}

private let sampleReport = SafariVerificationReport(
    console: .available(.init(entries: [.init(level: "error", text: "boom")], truncated: false)),
    network: .available(.init(entries: [], truncated: false)),
    pageContent: .available("<html></html>"),
    screenshot: .unavailable(reason: "no screenshot tool found in tools/list")
)

/// `.timeLimit`: mirrors `AgentReadinessModelTests` — a wedged run fails fast as a time-limit
/// violation instead of hanging the suite under machine contention (#1349).
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SafariVerificationModelTests {
    @MainActor
    @Test("run(previewURL:) fails clearly when there's no live preview URL")
    func runNoPreviewURL() async {
        let model = SafariVerificationModel(pass: StubPass(result: .success(sampleReport)), portProvider: { 9222 })
        model.run(previewURL: nil)
        guard case .failed(let failure) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(failure.summary
            == "The preview isn't running, so there is nothing for Safari to check. Wait until the preview shows your site. If the preview stopped, choose Website ▸ Live Preview ▸ Start. Then try again.")
    }

    @MainActor
    @Test("run(previewURL:) submits the given URL and configured port, and surfaces the report")
    func runSucceeds() async throws {
        let stub = StubPass(result: .success(sampleReport))
        let model = SafariVerificationModel(pass: stub, portProvider: { 9222 })
        let url = try #require(URL(string: "http://localhost:4321/"))

        model.run(previewURL: url)
        while model.isRunning { await Task.yield() }

        let capturedURL = await stub.capturedPreviewURL
        let capturedPort = await stub.capturedPort
        #expect(capturedURL == url)
        #expect(capturedPort == 9222)
        guard case .succeeded(let report, let previewURL) = model.phase else {
            Issue.record("expected .succeeded, got \(model.phase)")
            return
        }
        #expect(report == sampleReport)
        #expect(previewURL == url)
    }

    @MainActor
    @Test("run(previewURL:) surfaces a navigateFailed PassError with a readable reason")
    func runNavigateFailed() async throws {
        let stub = StubPass(result: .failure(SafariVerificationPass.PassError.navigateFailed("connection refused")))
        let model = SafariVerificationModel(pass: stub, portProvider: { 9222 })
        let url = try #require(URL(string: "http://localhost:4321/"))

        model.run(previewURL: url)
        while model.isRunning { await Task.yield() }

        guard case .failed(let failure) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(failure.summary
            == "Safari couldn't open the preview. Your site is unchanged. Check that the preview shows your site and that the Safari bridge is running, then try again.")
        #expect(failure.detail == "connection refused")
    }

    @MainActor
    @Test("run(previewURL:) surfaces a toolListUnavailable PassError with the bridge's detail")
    func runToolListUnavailable() async throws {
        let stub = StubPass(result: .failure(SafariVerificationPass.PassError.toolListUnavailable("timed out after 30s")))
        let model = SafariVerificationModel(pass: stub, portProvider: { 9222 })
        let url = try #require(URL(string: "http://localhost:4321/"))

        model.run(previewURL: url)
        while model.isRunning { await Task.yield() }

        guard case .failed(let failure) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(failure.summary
            == "Anglesite couldn't connect to Safari. Your site is unchanged. Check that the Safari bridge is running. To see the steps, turn on Show developer tools in Settings → Advanced. Then try again.")
        #expect(failure.detail == "timed out after 30s")
    }

    @MainActor
    @Test("run(previewURL:) surfaces a navigateToolUnavailable PassError with a readable reason")
    func runNavigateToolUnavailable() async throws {
        let stub = StubPass(result: .failure(SafariVerificationPass.PassError.navigateToolUnavailable))
        let model = SafariVerificationModel(pass: stub, portProvider: { 9222 })
        let url = try #require(URL(string: "http://localhost:4321/"))

        model.run(previewURL: url)
        while model.isRunning { await Task.yield() }

        guard case .failed(let failure) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(failure.summary
            == "This version of Safari Technology Preview can't open the preview for a check. Your site is unchanged. Update Safari Technology Preview, then try again.")
        #expect(failure.detail == nil)
    }

    @MainActor
    @Test("run(previewURL:) keeps another thrown error's text out of the summary (#2292)")
    func runOtherError() async throws {
        let stub = StubPass(result: .failure(URLError(.cannotConnectToHost)))
        let model = SafariVerificationModel(pass: stub, portProvider: { 9222 })
        let url = try #require(URL(string: "http://localhost:4321/"))

        model.run(previewURL: url)
        while model.isRunning { await Task.yield() }

        guard case .failed(let failure) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(failure.summary.hasPrefix("Anglesite couldn't connect to Safari."))
        #expect(failure.detail != nil)
        #expect(!failure.summary.contains(URLError(.cannotConnectToHost).localizedDescription))
    }

    @MainActor
    @Test("openSheet() resets phase and presents")
    func openSheetResets() {
        let model = SafariVerificationModel(pass: StubPass(result: .success(sampleReport)), portProvider: { 9222 })
        model.openSheet()
        #expect(model.sheetPresented == true)
        #expect(model.phase == .idle)
    }

    @MainActor
    @Test("dismissSheet() clears the presented flag")
    func dismissSheetClearsPresented() {
        let model = SafariVerificationModel(pass: StubPass(result: .success(sampleReport)), portProvider: { 9222 })
        model.openSheet()
        model.dismissSheet()
        #expect(model.sheetPresented == false)
    }

    @MainActor
    @Test("dismissSheet() while a pass is running resets phase to idle, so the feature isn't permanently disabled")
    func dismissSheetDuringRunResetsPhase() async throws {
        let pass = ControllablePass()
        let model = SafariVerificationModel(pass: pass, portProvider: { 9222 })
        let url = try #require(URL(string: "http://localhost:4321/"))

        model.run(previewURL: url)
        #expect(model.isRunning == true)

        model.dismissSheet()

        #expect(model.sheetPresented == false)
        #expect(model.phase == .idle)
        #expect(model.isRunning == false)

        // The stale in-flight task's eventual resolution must not clobber the reset phase.
        await pass.resolve(with: sampleReport)
        await Task.yield()
        #expect(model.phase == .idle)

        // Confirms the reset actually un-bricks the feature: openSheet()/run() work again.
        model.openSheet()
        #expect(model.sheetPresented == true)
    }
}
