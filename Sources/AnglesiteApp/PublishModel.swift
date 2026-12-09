import SwiftUI
import AnglesiteCore

/// SwiftUI-facing wrapper around `RepoBootstrap`. Drives one publish at a time, mirrors the
/// `DeployModel` shape (a `Phase`, an `isRunning` flag, a sheet-presentation flag). All decision
/// logic lives in `RepoBootstrap`; this only maps events to view state.
@MainActor
@Observable
final class PublishModel {
    enum Phase: Equatable {
        case idle
        case running(milestone: String)
        case needsAuth
        case published(RemoteRepo)
        case failed(reason: String)
        /// The source push gate refused the publish (#1959). Rendered by the same
        /// `BlockedDeploySheetView` the deploy uses, with no override.
        case blocked(failures: [PreDeployCheck.ScanFailure], warnings: [PreDeployCheck.ScanWarning])
    }

    /// Progress of verifying a pasted GitHub token, consumed by `GitHubTokenPromptView`'s status
    /// line and button-enabled logic. Shaped like `CloudflareTokenVerification`
    /// (`CloudflareTokenVerification.swift`) — kept as a separate type rather than shared, since the
    /// two prompts (GitHub vs. Cloudflare tokens) have no other coupling.
    enum TokenVerification: Equatable {
        case idle
        case checking
        case connected(accountName: String?)
        case failed(message: String)
    }

    private(set) var phase: Phase = .idle
    /// Remote read on window open; drives the toolbar label (Publish vs View on GitHub).
    private(set) var existingRemote: RemoteRepo?

    /// Bound to the progress/result sheet in `SiteWindow`.
    var sheetPresented: Bool = false
    /// Bound to the blocked sheet in `SiteWindow` for the `.blocked` phase (#1959) — dismiss-only,
    /// like `DeployModel.blockedPresented`.
    var blockedPresented: Bool = false
    /// Bound to `GitHubTokenPromptView` when the provider needs a GitHub token.
    var tokenPromptPresented: Bool = false
    private(set) var tokenVerification: TokenVerification = .idle

    var isRunning: Bool { if case .running = phase { return true }; return false }

    private let bootstrap: RepoBootstrap
    private let onboarding: GitHubTokenOnboarding
    private let keychain: KeychainStore
    private var inFlight: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    /// Site parked while the token prompt is open; retried once a token verifies. `nil` outside
    /// that flow.
    /// `snapshot` carries "Publish Current Files Only" across the prompt (#2350).
    private var pendingPublish: (siteID: String, source: URL, repoName: String, snapshot: Bool)?
    /// The most recent publish, for "Publish Current Files Only" (#2350).
    private var lastPublish: (siteID: String, source: URL, repoName: String, snapshot: Bool)?

    init(
        bootstrap: RepoBootstrap = .live(),
        verifier: GitHubTokenVerifying = GitHubAPITokenVerifier(),
        keychain: KeychainStore = KeychainStore()
    ) {
        self.bootstrap = bootstrap
        self.onboarding = GitHubTokenOnboarding(verifier: verifier)
        self.keychain = keychain
    }

    /// Cheap read of `origin` to decide the toolbar label. Safe to call on window open; a rapid
    /// re-open cancels the prior read so a late-completing one can't clobber a newer result.
    func refreshRemote(source: URL) {
        refreshTask?.cancel()
        refreshTask = Task { self.existingRemote = await bootstrap.remote(of: source) }
    }

    /// Toolbar action. No-op if a publish is already running. `siteID` keys the source push
    /// gate's runtime lookup (#1959).
    func publish(siteID: String, source: URL, repoName: String) {
        start(siteID: siteID, source: source, repoName: repoName)
    }

    /// Called by the token-prompt sheet's "Connect and Publish" button. Verifies the token against
    /// GitHub before persisting it — so a bad token is caught here rather than failing later
    /// inside the publish — then retries the parked publish.
    func verifyAndSaveToken(_ token: String) async {
        guard let pending = pendingPublish else {
            // The prompt is only shown with a parked publish; guard defensively.
            tokenVerification = .failed(message: "No publish is waiting — close this and click Publish again.")
            return
        }

        tokenVerification = .checking
        // `onConnected` can fire after the user has already hit Cancel (mid-verify or mid-delay) —
        // `isCancelled` is only re-checked once, after `delay()`. That's harmless: the token really
        // did verify, so persisting it and flashing `.connected`/`AppSettings.gitHubAccount` here
        // is no different from the identity a Settings-row verify would show, and `.abort` below
        // resets `tokenVerification` back to `.idle` before the (already-dismissed) sheet could
        // display it.
        let outcome = await onboarding.run(
            token: token,
            persist: { try keychain.writeGitHubToken($0) },
            onConnected: { account in
                AppSettings.shared.gitHubAccount = account
                tokenVerification = .connected(accountName: account.login)
            },
            delay: { try? await Task.sleep(for: .milliseconds(700)) },
            isCancelled: { Task.isCancelled || !tokenPromptPresented }
        )

        switch outcome {
        case .proceed:
            pendingPublish = nil
            tokenPromptPresented = false
            tokenVerification = .idle
            start(siteID: pending.siteID, source: pending.source, repoName: pending.repoName, snapshot: pending.snapshot)
        case .stay(let message):
            tokenVerification = .failed(message: message)
        case .abort:
            // `cancelTokenPrompt` already clears `pendingPublish`, but clearing it again here too
            // makes this branch self-contained rather than relying on that ordering — a future
            // dismissal path that skips `cancelTokenPrompt` shouldn't be able to leave a stale
            // parked publish behind.
            pendingPublish = nil
            tokenVerification = .idle
        }
    }

    func cancelTokenPrompt() {
        pendingPublish = nil
        tokenPromptPresented = false
        tokenVerification = .idle
    }

    /// Awaits this model's current publish, if one is running — used by `SiteWindowModel.close()`
    /// to defer unregistering this site's source-publish-gate provider until an in-flight publish
    /// (started before the window closed) reaches its own gate check and push (#1959, PR #1981
    /// review) instead of being stranded with a misleading refusal. Returns immediately when
    /// nothing is running.
    func awaitCompletion() async {
        await inFlight?.value
    }

    func dismiss() { sheetPresented = false }

    /// The blocked sheet's "Later" (#1959).
    func dismissBlocked() { blockedPresented = false }

    /// The blocked sheet's "Publish Current Files Only" (#2350): closes the sheet and publishes
    /// again, sending the current files without the earlier versions.
    func publishCurrentFilesOnly() {
        blockedPresented = false
        guard let lastPublish else { return }
        start(siteID: lastPublish.siteID, source: lastPublish.source, repoName: lastPublish.repoName, snapshot: true)
    }

    /// Single entry point for kicking off a publish. The `guard` is the only concurrency gate —
    /// it prevents both a second toolbar tap and `verifyAndSaveToken` from opening a second
    /// `consume` loop over the same window.
    private func start(siteID: String, source: URL, repoName: String, snapshot: Bool = false) {
        guard !isRunning else { return }
        lastPublish = (siteID, source, repoName, snapshot)
        phase = .running(milestone: "Starting…")
        sheetPresented = true
        blockedPresented = false
        inFlight = Task {
            await self.consume(
                bootstrap.publish(siteID: siteID, source: source, repoName: repoName, isPrivate: true, snapshot: snapshot),
                siteID: siteID,
                source: source,
                repoName: repoName
            )
        }
    }

    private func consume(_ stream: AsyncStream<RepoBootstrap.Event>, siteID: String, source: URL, repoName: String) async {
        for await event in stream {
            switch event {
            case .progress(_, let message): phase = .running(milestone: message)
            case .needsAuth:
                phase = .needsAuth
                pendingPublish = lastPublish ?? (siteID, source, repoName, false)
                tokenVerification = .idle
                tokenPromptPresented = true
                sheetPresented = false
            case .published(let repo):
                phase = .published(repo)
                existingRemote = repo
            case .failed(let reason):
                phase = .failed(reason: reason)
            case .blocked(let failures, let warnings):
                // The modal blocked sheet carries the actionable findings; the progress sheet
                // would just be noise behind it (mirrors `DeployModel`'s `.blocked` handling).
                phase = .blocked(failures: failures, warnings: warnings)
                sheetPresented = false
                blockedPresented = true
            }
        }
        // If the task was cancelled without a terminal event, the stream finishes while phase is
        // still .running — reset so isRunning clears and the toolbar button re-enables.
        if case .running = phase { phase = .idle }
    }
}
