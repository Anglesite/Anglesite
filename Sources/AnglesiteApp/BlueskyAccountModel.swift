import AuthenticationServices
import Foundation
import AnglesiteCore

/// State behind the Bluesky box in Site Settings ▸ Social (#1485): which account the site posts
/// to, signing in to it, and disconnecting it.
///
/// The sign-in rules live in `ATProtoOAuthSignIn` and `ATProtoOAuthSessions`; this maps them to
/// what the box shows.
@MainActor
@Observable
final class BlueskyAccountModel {
    enum Status: Equatable {
        case notConnected
        case connected(name: String)
        /// The server ended the sign-in. The account stays the site's, so publishing reports the
        /// problem (`DeployModel.skippedBluesky`) instead of quietly leaving Bluesky out.
        case signInEnded(name: String)
        /// There is a sign-in, but it can't be read. Publishing leaves Bluesky out.
        case signInUnreadable
        /// The older credential. It keeps working until the owner signs in or removes it.
        case appPassword(name: String)
    }

    private(set) var status: Status = .notConnected
    /// The account field: a handle, typed or pasted.
    var account = ""
    private(set) var isSigningIn = false
    /// Whether the owner has signed in and the sign-in is being stored: too late to cancel.
    private(set) var isSaving = false
    /// Shown while a sign-in stays silent, for when macOS opened no window (#1951).
    private(set) var hint: String?
    private(set) var failure: OwnerFacingCopy.Failure?

    /// Whether the site has a Bluesky account at all, also one that needs signing in again.
    var isConnected: Bool { status != .notConnected }

    @ObservationIgnored private let siteID: String?
    @ObservationIgnored private let configDirectory: URL?
    @ObservationIgnored private let store: any SecretStore
    @ObservationIgnored private let sessions: ATProtoOAuthSessions
    @ObservationIgnored private let credentials: POSSECredentialResolver.Provider
    @ObservationIgnored private let signInFlow: ATProtoOAuthSignIn
    @ObservationIgnored private let logCenter: LogCenter
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private let stallHintDelay: Duration
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Bumped by every start and cancel, so a run that ends after the owner moved on can't change
    /// what the box shows or store its session.
    @ObservationIgnored private var generation = 0

    private static let logSource = "bluesky-sign-in"

    init(
        siteID: String?,
        configDirectory: URL?,
        store: (any SecretStore)? = nil,
        sessions: ATProtoOAuthSessions = .shared,
        credentials: @escaping POSSECredentialResolver.Provider = POSSECredentialResolver.provider(),
        signInFlow: ATProtoOAuthSignIn? = nil,
        logCenter: LogCenter = .shared,
        timeout: Duration = .seconds(600),
        stallHintDelay: Duration = .seconds(20)
    ) {
        self.siteID = siteID
        self.configDirectory = configDirectory
        self.store = store ?? PlatformSecretStore.make()
        self.sessions = sessions
        self.credentials = credentials
        self.signInFlow = signInFlow ?? ATProtoOAuthSignIn(present: { authorizeURL in
            try await CloudflareOAuthSignIn.presentSystemSignIn(
                authorizeURL, callback: ATProtoOAuthConfiguration.redirectURI)
        })
        self.logCenter = logCenter
        self.timeout = timeout
        self.stallHintDelay = stallHintDelay
    }

    /// Reads the site's current account. Called each time the Social tab opens, because a publish
    /// can find out that the server ended the sign-in.
    func load() {
        guard let siteID, let configDirectory else {
            status = .notConnected
            return
        }
        do {
            if let session = try store.readATProtoOAuthSession(siteID: siteID) {
                status = session.needsSignIn
                    ? .signInEnded(name: session.displayName) : .connected(name: session.displayName)
            } else if let bluesky = credentials(siteID, configDirectory).bluesky {
                status = .appPassword(name: bluesky.identifier)
            } else {
                status = .notConnected
            }
        } catch {
            status = .signInUnreadable
        }
        if account.isEmpty {
            switch status {
            case .signInEnded(let name), .appPassword(let name): account = name
            case .notConnected, .connected, .signInUnreadable: break
            }
        }
    }

    /// "Sign In…". Does nothing while a sign-in is already running.
    func signIn() {
        guard !isSigningIn, let siteID else { return }
        failure = nil
        guard let identifier = ATProtoIdentityResolver.normalizedIdentifier(account) else {
            failure = OwnerFacingCopy.failure(
                String(localized: "That isn't a Bluesky handle."),
                next: String(localized: "Enter one like you.bsky.social or example.com."))
            return
        }
        generation += 1
        let mine = generation
        isSigningIn = true
        let flow = signInFlow
        let timeout = timeout
        let stallHintDelay = stallHintDelay
        // Holds this model until the run ends: opening a page in the window releases the settings
        // editor, and a sign-in that the owner then finishes must still be stored. The timeout
        // bounds it.
        task = Task {
            do {
                let session = try await SignInDeadline.run(
                    timeout: timeout, stallAfter: stallHintDelay,
                    onStall: { await self.showStallHint(for: mine) },
                    operation: { try await flow.run(identifier: identifier) })
                try await self.finish(session, siteID: siteID, for: mine)
            } catch {
                await self.fail(error, identifier: identifier, for: mine)
            }
        }
    }

    /// Cancel: closes the system sign-in window too (see `CloudflareOAuthSignIn.defaultPresenter`).
    /// Does nothing once the sign-in is being stored, so the box can't say "Not Connected" about
    /// an account that the next publish would post to.
    func cancel() {
        guard !isSaving else { return }
        endRun()
        task?.cancel()
        task = nil
    }

    /// Disconnect, or Remove for an app password. Records and posts already on Bluesky stay there.
    func disconnect() async {
        guard let siteID else { return }
        failure = nil
        do {
            if case .appPassword = status {
                try store.delete(account: SecretAccounts.blueskyAppPassword(siteID: siteID))
            } else {
                try await sessions.remove(siteID: siteID, from: store)
            }
            account = ""
        } catch {
            failure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't disconnect the Bluesky account."),
                safe: String(localized: "It is still connected."),
                next: String(localized: "Try again."),
                error: error)
        }
        load()
    }

    // MARK: - Steps

    private func endRun() {
        generation += 1
        isSigningIn = false
        isSaving = false
        hint = nil
    }

    private func showStallHint(for run: Int) {
        guard run == generation else { return }
        hint = String(localized: "Still waiting for Bluesky. If no sign-in window appeared, click Cancel and try again.")
    }

    private func finish(_ session: ATProtoOAuthSession, siteID: String, for run: Int) async throws {
        guard run == generation else {
            // Canceled just as the server granted it.
            await sessions.discard(session)
            return
        }
        isSaving = true
        try await sessions.save(session, siteID: siteID, in: store)
        endRun()
        account = ""
        load()
    }

    private func fail(_ error: any Error, identifier: String, for run: Int) async {
        guard run == generation else { return }
        endRun()
        guard !Self.isCancel(error) else { return }
        failure = Self.failure(for: error, account: identifier)
        await logCenter.append(source: Self.logSource, stream: .stderr, text: Self.logLine(for: error))
    }

    /// The owner closed the window or declined on the server's page. Nothing to report.
    private static func isCancel(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin { return true }
        if case .callbackDenied = error as? ATProtoOAuthError { return true }
        return false
    }

    /// Whether macOS never showed the sign-in window (#1766, #1951).
    private static func didNotOpen(_ error: any Error) -> Bool {
        error is CloudflareOAuthPresentationError || error is SignInDeadline.TimedOut
    }

    private static func logLine(for error: any Error) -> String {
        guard didNotOpen(error) else { return "Bluesky sign-in failed: \(error)" }
        return "The Bluesky sign-in window didn't open or never reported back (\(error)). Most likely macOS hasn't "
            + "verified this build's Associated Domains (webcredentials:\(ATProtoOAuthConfiguration.callbackHost)), "
            + "or the build lacks the entitlement. Fix: launch a copy signed with a real Team from /Applications "
            + "or ~/Applications."
    }

    /// What happened, what is safe, and the next step (#2292). The error itself goes behind Show
    /// Details.
    static func failure(for error: any Error, account: String) -> OwnerFacingCopy.Failure {
        let safe = String(localized: "Your site is unchanged.")
        if didNotOpen(error) {
            return OwnerFacingCopy.failure(
                String(localized: "The Bluesky sign-in window didn't open."), safe: safe,
                next: String(localized: "Try again."))
        }
        switch error as? ATProtoOAuthError {
        case .identityResolutionFailed:
            return OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't find the Bluesky account “\(account)”."), safe: safe,
                next: String(localized: "Check the handle, then try again."), error: error)
        case .oauthUnsupported:
            return OwnerFacingCopy.failure(
                String(localized: "The server that hosts “\(account)” doesn't offer this kind of sign-in."), safe: safe,
                error: error)
        case .network:
            return OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't reach the server that hosts “\(account)”."), safe: safe,
                next: String(localized: "Check your internet connection, then try again."), error: error)
        case .accountMismatch:
            return OwnerFacingCopy.failure(
                String(localized: "You signed in to another account than “\(account)”."), safe: safe,
                next: String(localized: "Try again with that account, or enter the other one's handle."))
        default:
            return OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't sign in to Bluesky."), safe: safe,
                next: String(localized: "Try again in a moment."), error: error)
        }
    }
}
