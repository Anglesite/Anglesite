import SwiftUI
import AnglesiteCore

/// App-layer glue for #1248: fetches Cloudflare's Agent Readiness score for this site's deployed
/// URL and translates its checks into owner-friendly language. Mirrors `DomainConfigAuditModel`'s
/// shape (no user input — the target is resolved from the site itself, not typed in), simplified
/// to a single async step since there's nothing here to apply/reconcile, only to read.
@MainActor
@Observable
final class AgentReadinessModel {
    enum Phase: Equatable {
        case idle
        case scanning(url: URL)
        case succeeded(report: AgentReadinessReport, scannedURL: URL)
        /// Owner copy (#2292): what happened, what is safe, the next step; the thrown error goes
        /// only in `detail` (Show Details).
        case failed(OwnerFacingCopy.Failure)
    }

    private(set) var phase: Phase = .idle

    var sheetPresented: Bool = false

    private let scanner: any AgentReadinessScanning
    private let tokenSource: CloudflareDeployTarget.TokenSource
    private var inFlight: Task<Void, Never>?

    private var currentSite: CurrentSite?

    init(
        scanner: any AgentReadinessScanning = HTTPCloudflareClient(),
        tokenSource: @escaping CloudflareDeployTarget.TokenSource = CloudflareDeployTarget.keychainTokenSource
    ) {
        self.scanner = scanner
        self.tokenSource = tokenSource
    }

    /// Threaded from `SiteWindowModel.loadAndStart`, mirroring `HardenModel.configure(site:)`.
    func configure(site: CurrentSite) {
        currentSite = site
    }

    var isRunning: Bool {
        if case .scanning = phase { return true }
        return false
    }

    func openSheet() {
        guard !isRunning else { return }
        phase = .idle
        sheetPresented = true
    }

    func retryFromFailed() {
        guard !isRunning else { return }
        phase = .idle
    }

    /// Validates synchronously (site open, deployed URL known) and, only once that succeeds,
    /// flips `phase` to `.scanning` before spawning the network task — same
    /// synchronous-then-async split as `DomainConfigAuditModel.runAudit()`, so a caller polling
    /// `isRunning` right after calling this never races the task's own first `phase` write.
    func runScan() {
        guard !isRunning else { return }
        guard let site = currentSite else {
            phase = .failed(AgentReadinessFailure.noSite)
            return
        }
        guard let urlString = DeployCoordinator.resolveSiteURL(siteDirectory: site.sourceDirectory),
              let url = URL(string: urlString) else {
            phase = .failed(AgentReadinessFailure.notPublished)
            return
        }

        phase = .scanning(url: url)

        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.performScan(url: url)
        }
    }

    func dismissSheet() {
        inFlight?.cancel()
        inFlight = nil
        sheetPresented = false
        phase = .idle
    }

    // MARK: - Private

    private func performScan(url: URL) async {
        do {
            guard let token = try await tokenSource() else {
                phase = .failed(AgentReadinessFailure.noToken)
                return
            }
            let scanID = try await scanner.submitAgentReadinessScan(url: url, apiToken: token)
            guard let report = try await poll(scanID: scanID, apiToken: token) else {
                if !Task.isCancelled {
                    phase = .failed(AgentReadinessFailure.timedOut)
                }
                return
            }
            guard !Task.isCancelled else { return }
            phase = .succeeded(report: report, scannedURL: url)
        } catch {
            if !Task.isCancelled {
                phase = .failed(AgentReadinessFailure.scan(error))
            }
        }
    }

    /// Polls every 3s, up to 20 times (~60s). A full Agent Readiness pass (page render plus 14
    /// checks) is slower than the Registrar's 15s registration poll elsewhere in this codebase,
    /// so this window is wider. Returns `nil` — not an error — on a cancelled task or a timeout;
    /// both are "try again", not "something's wrong".
    private func poll(scanID: UUID, apiToken: String) async throws -> AgentReadinessReport? {
        for _ in 0..<20 {
            if Task.isCancelled { return nil }
            if let report = try await scanner.agentReadinessResult(scanID: scanID, apiToken: apiToken) {
                return report
            }
            try? await Task.sleep(for: .seconds(3))
        }
        return nil
    }
}

/// Owner-facing failure copy for the Agent Readiness sheet (#2292). The scan only reads the
/// published site, so every failure leaves it unchanged. The sheet's header already says
/// "Couldn't check Agent Readiness", and its Try Again button goes back to Check Score.
enum AgentReadinessFailure {
    private static var safe: String { String(localized: "Your site is unchanged.") }

    static var noSite: OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "No site is open."),
            next: String(localized: "Open a site, then try again."))
    }

    static var notPublished: OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "This site isn't published yet, so there is nothing for Cloudflare to check."),
            next: String(localized: "Publish your site, then try again."))
    }

    static var noToken: OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(CloudflareTokenMessage.notFoundWithHint)
    }

    static var timedOut: OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Cloudflare didn't finish the scan in time."),
            safe: safe,
            next: String(localized: "Try again in a few minutes."))
    }

    /// A thrown failure. The next step depends on the cause (`CloudflareFailureCopy`).
    static func scan(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't get your site's Agent Readiness score from Cloudflare."),
            safe: safe,
            next: CloudflareFailureCopy.nextStep(
                for: error,
                tokenStep: String(localized: "Check your Cloudflare API token in Settings ▸ Advanced ▸ Credentials. It needs Account Settings Read permission. Then try again.")),
            error: error)
    }
}
