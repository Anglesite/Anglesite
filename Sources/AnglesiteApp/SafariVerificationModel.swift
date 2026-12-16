import SwiftUI
import AnglesiteCore

/// Type-erased seam over `SafariVerificationPass.run(previewURL:port:connectTimeout:)` so tests
/// can stub the Safari MCP bridge without a live `safaridriver --mcp` session. Mirrors
/// `AgentReadinessScanning`'s role for `AgentReadinessModel`.
protocol SafariVerifying: Sendable {
    func run(previewURL: URL, port: Int, connectTimeout: TimeInterval) async throws -> SafariVerificationReport
}

extension SafariVerificationPass: SafariVerifying {}

/// App-layer glue for #1911: runs one on-demand `SafariVerificationPass` against the site's
/// current live preview URL over the already-connected Safari MCP bridge from #1910, and
/// surfaces the resulting `SafariVerificationReport`. Mirrors `AgentReadinessModel`'s shape — no
/// user input, single async step, sheet-only surface (no toolbar item, matching the codebase's
/// existing menu-only "Quality" items like Onion Routing and Moderation). The live preview URL is
/// resolved by the caller (`SiteWindowModel`, which owns `PreviewModel`) rather than by this
/// model, so `run(previewURL:)` takes it as a parameter — `nil` means the caller couldn't resolve
/// one (e.g. the dev server isn't running yet), reported as a clear failure rather than a silent
/// no-op, matching `AgentReadinessModel.runScan()`'s "no deployed URL" case.
@MainActor
@Observable
final class SafariVerificationModel {
    enum Phase: Equatable {
        case idle
        case running(previewURL: URL)
        case succeeded(report: SafariVerificationReport, previewURL: URL)
        /// Owner copy (#2292): what happened, what is safe, the next step; the bridge's own words
        /// and any thrown error go only in `detail` (Show Details).
        case failed(OwnerFacingCopy.Failure)
    }

    private(set) var phase: Phase = .idle
    var sheetPresented = false

    private let pass: any SafariVerifying
    private let portProvider: @Sendable () -> Int
    private var inFlight: Task<Void, Never>?

    init(
        pass: any SafariVerifying = SafariVerificationPass(),
        portProvider: @escaping @Sendable () -> Int = { AppSettings.shared.safariMCPBridgePort }
    ) {
        self.pass = pass
        self.portProvider = portProvider
    }

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    func openSheet() {
        guard !isRunning else { return }
        phase = .idle
        sheetPresented = true
    }

    /// Cancels any in-flight pass and resets `phase` back to `.idle` — without the reset, closing
    /// the sheet mid-run would leave `phase` stuck at `.running` forever, since `performRun`'s
    /// cancellation guards mean a cancelled task never writes another phase transition. That in
    /// turn would permanently disable `isRunning`-gated call sites (`canRunSafariVerification`,
    /// `openSheet()`) for the rest of the window's session (review finding on #1989).
    func dismissSheet() {
        inFlight?.cancel()
        inFlight = nil
        sheetPresented = false
        phase = .idle
    }

    /// Validates synchronously (a resolvable preview URL) and, only once that succeeds, flips
    /// `phase` to `.running` before spawning the async pass — same synchronous-then-async split
    /// as `AgentReadinessModel.runScan()`, so a caller polling `isRunning` right after calling
    /// this never races the task's own first `phase` write.
    func run(previewURL: URL?) {
        guard !isRunning else { return }
        guard let previewURL else {
            phase = .failed(SafariVerificationFailure.noPreview)
            return
        }
        phase = .running(previewURL: previewURL)

        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.performRun(previewURL: previewURL)
        }
    }

    // MARK: - Private

    private func performRun(previewURL: URL) async {
        do {
            let report = try await pass.run(
                previewURL: previewURL,
                port: portProvider(),
                connectTimeout: NetworkTimeouts.safariMCPBridgeProbe
            )
            guard !Task.isCancelled else { return }
            phase = .succeeded(report: report, previewURL: previewURL)
        } catch let error as SafariVerificationPass.PassError {
            guard !Task.isCancelled else { return }
            phase = .failed(SafariVerificationFailure.pass(error))
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(SafariVerificationFailure.bridge(error))
        }
    }
}

/// Owner-facing failure copy for the Safari Verification sheet (#2292). The pass only reads the
/// preview, so every failure leaves the site unchanged. The bridge's own words go in `detail`.
enum SafariVerificationFailure {
    private static var safe: String { String(localized: "Your site is unchanged.") }
    private static var happenedBridge: String { String(localized: "Anglesite couldn't connect to Safari.") }
    /// The bridge is set up by hand (a Terminal command). Its steps are in Settings ▸ Advanced,
    /// which shows them only when "Show developer tools" is on, and the Safari Verification menu
    /// item isn't behind that toggle, so the copy names it.
    private static var checkBridge: String {
        String(localized: "Check that the Safari bridge is running. To see the steps, turn on Show developer tools in Settings → Advanced. Then try again.")
    }

    /// No preview URL: the preview is still starting, or it stopped or failed to start. The
    /// next step covers both, and names the menu item that starts it again.
    static var noPreview: OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "The preview isn't running, so there is nothing for Safari to check."),
            next: String(localized: "Wait until the preview shows your site. If the preview stopped, choose Website ▸ Live Preview ▸ Start. Then try again."))
    }

    static func pass(_ error: SafariVerificationPass.PassError) -> OwnerFacingCopy.Failure {
        switch error {
        case .toolListUnavailable(let detail):
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(happened: happenedBridge, safe: safe, next: checkBridge),
                detail: detail)
        case .navigateToolUnavailable:
            // The bridge is Safari Technology Preview's MCP (see the setup text in Settings), so
            // regular Safari's Software Update doesn't add the missing tool.
            return OwnerFacingCopy.failure(
                String(localized: "This version of Safari Technology Preview can't open the preview for a check."),
                safe: safe,
                next: String(localized: "Update Safari Technology Preview, then try again."))
        case .navigateFailed(let detail):
            // Any error from the navigate call: the page didn't load, or the bridge dropped or
            // timed out during the call. The next step covers both causes.
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: String(localized: "Safari couldn't open the preview."),
                    safe: safe,
                    next: String(localized: "Check that the preview shows your site and that the Safari bridge is running, then try again.")),
                detail: detail)
        }
    }

    /// Any other thrown error: the bridge didn't answer.
    static func bridge(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(happenedBridge, safe: safe, next: checkBridge, error: error)
    }
}
