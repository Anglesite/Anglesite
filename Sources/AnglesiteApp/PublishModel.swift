import AppKit
import SwiftUI
import AnglesiteCore

/// SwiftUI-facing wrapper around `RepoBootstrap`, for "Keep a Copy on Cloudflare" (#1266, the
/// default) and "Publish to GitHub". Drives one publish at a time, mirrors the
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
        /// Owner copy; the pipeline's own reason is the Show Details text (#2292).
        case failed(OwnerFacingCopy.Failure)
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
        /// `detail` is the technical text for Show Details (#2292), `nil` when `message` says
        /// everything.
        case failed(message: String, detail: String? = nil)
    }

    /// One publish: what to send, and where.
    private struct Request {
        let siteID: String
        let source: URL
        let repoName: String
        let destination: RepoHost
        /// "Publish Current Files Only" (#2350).
        var snapshot = false
        /// The owner just signed in to Cloudflare for this one, so don't ask again.
        var signedInAgain = false
    }

    private(set) var phase: Phase = .idle
    /// Remote read on window open; drives the toolbar label (Publish vs View on GitHub).
    private(set) var existingRemote: RemoteRepo?
    /// Where the current (or last) publish goes; the sheet's wording follows it.
    private(set) var destination: RepoHost = .cloudflareArtifacts
    /// True when a copy on Cloudflare failed for a reason GitHub could avoid (no room, no access,
    /// an outage), so the sheet offers it under Other Options (#1266).
    private(set) var offersGitHubInstead = false

    /// Bound to the progress/result sheet in `SiteWindow`.
    var sheetPresented: Bool = false
    /// Bound to the blocked sheet in `SiteWindow` for the `.blocked` phase (#1959) — dismiss-only,
    /// like `DeployModel.blockedPresented`.
    var blockedPresented: Bool = false
    /// Bound to `GitHubTokenPromptView` when the provider needs a GitHub token and no GitHub App
    /// is registered for sign-in.
    var tokenPromptPresented: Bool = false
    /// Bound to `GitHubSignInView` when the provider needs a GitHub token and the Anglesite GitHub
    /// App is registered (#2310).
    var signInPresented: Bool = false
    /// Bound to `CloudflareOAuthSignInView` when Cloudflare needs a sign-in, or a newer one (#1266).
    var cloudflareSignInPresented: Bool = false
    /// Why the Cloudflare sign-in is needed, for that sheet.
    private(set) var cloudflareSignInReason = ""
    private(set) var cloudflareVerification: CloudflareTokenVerification = .idle
    /// Shown under the sheet's spinner while a sign-in stays silent (#1951).
    var cloudflareSignInHint: String? { cloudflareSignInAttempt.hint }
    /// True from the moment the Cloudflare sheet is asked for until the owner answers it.
    @ObservationIgnored private var waitsForCloudflareSignIn = false
    /// The running Cloudflare sign-in; read by tests to await it.
    @ObservationIgnored private(set) var cloudflareSignInTask: Task<Void, Never>?
    /// The GitHub sign-in, or `nil` while no GitHub App is registered
    /// (`GitHubAppRegistration.anglesite`) — then the pasted-token prompt stays.
    let gitHubSignIn: GitHubSignInModel?
    private(set) var tokenVerification: TokenVerification = .idle

    var isRunning: Bool { if case .running = phase { return true }; return false }

    private let bootstrap: RepoBootstrap
    private let cloudflareBootstrap: RepoBootstrap
    private let cloudflareStatus: @Sendable () async -> ArtifactsGitAccess.Status
    private let cloudflareSignInAttempt: CloudflareSignInAttempt
    private let cloudflareSignIn: @MainActor () async -> CloudflareStandaloneSignIn.Outcome
    private let onboarding: GitHubTokenOnboarding
    private let keychain: KeychainStore
    private var inFlight: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    /// Site parked while the token prompt is open; retried once a token verifies. `nil` outside
    /// that flow.
    private var pendingPublish: Request?
    /// The most recent publish, for "Publish Current Files Only" (#2350).
    private var lastPublish: Request?
    /// Refreshes a GitHub sign-in that is about to expire, before each publish reads the token.
    private let refreshSignIn: @MainActor () async -> Void

    /// - cloudflareBootstrap, cloudflareStatus, cloudflareSignIn: the same pipeline for the owner's
    ///   Cloudflare account, what stops it when it asks for access, and the sign-in that gives it.
    /// - gitHubApp: the GitHub App to sign in with; `nil` keeps the pasted-token prompt.
    /// - gitHubSignIn: tests inject a model; production builds one from `gitHubApp`.
    /// - refreshSignIn: tests inject a stub; production refreshes and checks the sign-in through
    ///   `GitHubOAuthTokenSource.shared`.
    init(
        bootstrap: RepoBootstrap = .live(),
        cloudflareBootstrap: RepoBootstrap = .live(host: .cloudflareArtifacts),
        cloudflareStatus: (@Sendable () async -> ArtifactsGitAccess.Status)? = nil,
        cloudflareSignIn: (@MainActor () async -> CloudflareStandaloneSignIn.Outcome)? = nil,
        verifier: GitHubTokenVerifying = GitHubAPITokenVerifier(),
        keychain: KeychainStore = KeychainStore(),
        gitHubApp: GitHubAppRegistration? = GitHubAppRegistration.anglesite,
        gitHubSignIn: GitHubSignInModel? = nil,
        refreshSignIn: (@MainActor () async -> Void)? = nil
    ) {
        self.bootstrap = bootstrap
        self.cloudflareBootstrap = cloudflareBootstrap
        // Optional and resolved here, like `SourcePublishGate`'s async closures (#1990).
        self.cloudflareStatus = cloudflareStatus ?? { await ArtifactsGitAccess.live.status() }
        let attempt = CloudflareSignInAttempt()
        self.cloudflareSignInAttempt = attempt
        self.cloudflareSignIn = cloudflareSignIn
            ?? { await CloudflareStandaloneSignIn.signIn(context: "Keep a Copy", attempt: attempt) }
        self.onboarding = GitHubTokenOnboarding(verifier: verifier)
        self.keychain = keychain
        self.gitHubSignIn = gitHubSignIn ?? gitHubApp.map { registration in
            GitHubSignInModel(
                registration: registration,
                copyToClipboard: { code in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                },
                openURL: { NSWorkspace.shared.open($0) })
        }
        self.refreshSignIn = refreshSignIn ?? {
            guard let gitHubApp else { return }
            let client = GitHubDeviceFlowClient()
            // Also checks that GitHub still accepts the sign-in, so a revoked one brings the
            // sign-in sheet back instead of failing every publish.
            _ = await GitHubOAuthTokenSource.shared.refreshIfNeeded(
                in: keychain,
                refresh: { try await client.refresh(clientID: gitHubApp.clientID, refreshToken: $0) },
                verifier: verifier)
        }
        self.gitHubSignIn?.onConnected = { [weak self] account in self?.signInConnected(account) }
    }

    /// Cheap read of `origin` to decide the toolbar label. Safe to call on window open; a rapid
    /// re-open cancels the prior read so a late-completing one can't clobber a newer result.
    func refreshRemote(source: URL) {
        refreshTask?.cancel()
        refreshTask = Task { self.existingRemote = await bootstrap.remote(of: source) }
    }

    /// Toolbar and menu action. No-op if a publish is already running. `siteID` keys the source
    /// push gate's runtime lookup (#1959). `destination` is `AppSettings.siteCopyHost`: Cloudflare,
    /// unless the owner chose GitHub.
    func publish(siteID: String, source: URL, repoName: String, to destination: RepoHost) {
        start(Request(siteID: siteID, source: source, repoName: repoName, destination: destination))
    }

    /// "Use GitHub Instead" under Other Options: sends this site to GitHub, this once. The default
    /// for other sites stays in Settings.
    func useGitHubInstead() {
        guard let request = pendingPublish ?? lastPublish, !isRunning else { return }
        cancelCloudflareSignIn()
        start(Request(
            siteID: request.siteID, source: request.source, repoName: request.repoName, destination: .github,
            snapshot: request.snapshot))
    }

    /// The Cloudflare sheet's sign-in button. Runs in a task this model owns, so Cancel can stop a
    /// sign-in still waiting on the system window. On success the parked copy goes on by itself.
    func beginCloudflareSignIn() {
        guard cloudflareSignInTask == nil, var pending = pendingPublish else { return }
        cloudflareVerification = .checking
        cloudflareSignInTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await cloudflareSignIn()
            // Cancel already reset the sheet; a late outcome must not touch it, or a newer attempt.
            guard !Task.isCancelled else { return }
            cloudflareSignInTask = nil
            switch outcome {
            case .signedIn:
                cloudflareVerification = .idle
                waitsForCloudflareSignIn = false
                pendingPublish = nil
                cloudflareSignInPresented = false
                pending.signedInAgain = true
                start(pending)
            case .cancelled:
                cloudflareVerification = .idle
            case .failed(let message, let detail):
                cloudflareVerification = .failed(message: message, detail: detail)
            }
        }
    }

    /// The Cloudflare sheet went away (`SiteWindow`'s `onDismiss`). That comes after the animation,
    /// when a sign-in or Use GitHub Instead may already have parked something of its own, so it
    /// cancels only while this sheet is still what the owner was asked.
    func cloudflareSignInSheetClosed() {
        if waitsForCloudflareSignIn { cancelCloudflareSignIn() }
    }

    /// Cancel on the Cloudflare sheet.
    func cancelCloudflareSignIn() {
        waitsForCloudflareSignIn = false
        cloudflareSignInTask?.cancel()
        cloudflareSignInTask = nil
        pendingPublish = nil
        cloudflareSignInPresented = false
        cloudflareVerification = .idle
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
            start(pending)
        case .stay(let message, let detail):
            tokenVerification = .failed(message: message, detail: detail)
        case .abort:
            // `cancelTokenPrompt` already clears `pendingPublish`, but clearing it again here too
            // makes this branch self-contained rather than relying on that ordering — a future
            // dismissal path that skips `cancelTokenPrompt` shouldn't be able to leave a stale
            // parked publish behind.
            pendingPublish = nil
            tokenVerification = .idle
        }
    }

    /// The sign-in sheet finished: remember the account and continue the parked publish.
    private func signInConnected(_ account: GitHubAccount) {
        AppSettings.shared.gitHubAccount = account
        signInPresented = false
        guard let pending = pendingPublish else { return }
        pendingPublish = nil
        start(pending)
    }

    /// Cancel on the sign-in sheet, or the sheet closing any other way (`SiteWindow`'s
    /// `onDismiss`). After a successful sign-in the parked publish has already restarted, so this
    /// only resets the sheet's model.
    func cancelSignIn() {
        pendingPublish = nil
        signInPresented = false
        gitHubSignIn?.cancel()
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
        guard var request = lastPublish else { return }
        request.snapshot = true
        start(request)
    }

    /// Single entry point for kicking off a publish. The `guard` is the only concurrency gate —
    /// it prevents both a second toolbar tap and `verifyAndSaveToken` from opening a second
    /// `consume` loop over the same window.
    private func start(_ request: Request) {
        guard !isRunning else { return }
        lastPublish = request
        destination = request.destination
        phase = .running(milestone: "Starting…")
        sheetPresented = true
        blockedPresented = false
        offersGitHubInstead = false
        inFlight = Task {
            let pipeline: RepoBootstrap
            switch request.destination {
            case .github:
                await self.refreshSignIn()
                pipeline = bootstrap
            case .cloudflareArtifacts:
                pipeline = cloudflareBootstrap
            }
            await self.consume(
                pipeline.publish(
                    siteID: request.siteID, source: request.source, repoName: request.repoName, isPrivate: true,
                    snapshot: request.snapshot),
                for: request)
        }
    }

    private func consume(_ stream: AsyncStream<RepoBootstrap.Event>, for request: Request) async {
        for await event in stream {
            switch event {
            case .progress(_, let message): phase = .running(milestone: message)
            case .needsAuth where request.destination == .cloudflareArtifacts:
                await askForCloudflareSignIn(for: request)
            case .needsAuth:
                phase = .needsAuth
                pendingPublish = request
                sheetPresented = false
                if let gitHubSignIn {
                    // Start from the explanation, whatever an earlier sign-in left behind.
                    gitHubSignIn.cancel()
                    signInPresented = true
                } else {
                    tokenVerification = .idle
                    tokenPromptPresented = true
                }
            case .published(let repo):
                phase = .published(repo)
                existingRemote = repo
            case .failed(let reason, let kind) where request.destination == .cloudflareArtifacts:
                failCloudflareCopy(reason: reason, kind: kind)
            case .failed(let reason, let kind):
                phase = .failed(GitHubPublishFailure.failure(reason: reason, kind: kind))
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

    /// Cloudflare isn't ready to take this site. Asks for the sign-in when that can help: once, so
    /// an account that doesn't allow Artifacts gets an answer instead of the same sheet again.
    private func askForCloudflareSignIn(for request: Request) async {
        switch await cloudflareStatus() {
        case .signedOut where !request.signedInAgain:
            parkForCloudflareSignIn(request, reason: String(
                localized: "Keeping a copy needs a one-time sign-in to your Cloudflare account."))
        case .notAllowed where !request.signedInAgain:
            parkForCloudflareSignIn(request, reason: String(
                localized: "Your Cloudflare sign-in doesn't let Anglesite keep copies of sites yet. Sign in again to allow it."))
        case .signedOut:
            failCloudflareCopy(reason: "Cloudflare gave no usable sign-in.", kind: .noToken)
        case .notAllowed:
            failCloudflareCopy(reason: "Cloudflare refused access to Artifacts, right after a new sign-in.", kind: .noToken)
        case .unreachable(let reason):
            failCloudflareCopy(reason: reason, kind: .hostRefused)
        case .available:
            // The pipeline's own check failed a moment ago, and this one passed.
            failCloudflareCopy(reason: "Cloudflare didn't answer the first check.", kind: .hostRefused)
        }
    }

    private func parkForCloudflareSignIn(_ request: Request, reason: String) {
        phase = .needsAuth
        pendingPublish = request
        cloudflareSignInReason = reason
        cloudflareVerification = .idle
        sheetPresented = false
        waitsForCloudflareSignIn = true
        cloudflareSignInPresented = true
    }

    private func failCloudflareCopy(reason: String, kind: RepoPublishFailureKind) {
        phase = .failed(CloudflareCopyFailure.failure(reason: reason, kind: kind))
        offersGitHubInstead = CloudflareCopyFailure.gitHubCouldHelp(kind)
    }
}
