import Foundation

/// Keeps a stored GitHub App sign-in usable (#2310): refreshes it before it expires, and removes
/// it when GitHub no longer accepts it.
///
/// Every GitHub caller reads its token synchronously (``SecretStore/readGitHubToken()``), so none
/// of them can refresh or recover. This runs on the async paths in front of them — today, the
/// start of a publish — and leaves either a valid token or no sign-in in the Keychain. No sign-in
/// makes the publish report `.needsAuth`, so the sign-in sheet comes back. Without this, a token
/// the owner revoked on GitHub (or an App they uninstalled) would make every publish fail with
/// no way back except Settings ▸ Sign Out.
///
/// An actor with one shared instance: GitHub retires a refresh token when it is used, so two
/// refreshes that both read the same stored refresh token would make the second one fail. The
/// actor runs one refresh at a time, and each one re-reads the store first.
public actor GitHubOAuthTokenSource {
    public static let shared = GitHubOAuthTokenSource()

    /// One refresh round trip. Injected so tests can stub it.
    public typealias Refresh = @Sendable (_ refreshToken: String) async throws -> GitHubOAuthToken

    /// What ``refreshIfNeeded(in:refresh:verifier:now:)`` did.
    public enum Outcome: Equatable, Sendable {
        /// No sign-in is stored, or it doesn't expire soon (and, when checked, GitHub accepts it).
        case unchanged
        /// A new token was stored.
        case refreshed
        /// GitHub refused the refresh token (expired after six months, or already used) or the
        /// access token (revoked, or the App uninstalled), so the sign-in was removed. The next GitHub call finds no sign-in and asks the owner to sign in
        /// again, instead of failing with a token GitHub will never accept.
        case signedOut
        /// The refresh or check didn't reach GitHub. The stored sign-in is kept for the next try.
        case failed
    }

    /// Refresh this long before the real expiry, so a token doesn't expire in the middle of a
    /// publish that runs for minutes.
    static let refreshLeeway: TimeInterval = 10 * 60

    private var inFlight: Task<Outcome, Never>?

    public init() {}

    /// Refreshes the stored sign-in in `store` when it expires within `refreshLeeway` (10 minutes), then,
    /// when `verifier` is given, asks GitHub whether it still accepts the token (`GET /user`, one
    /// request) and removes the sign-in when GitHub answers 401. A caller that arrives while a
    /// run is in progress waits for it and gets its outcome, instead of starting a second refresh
    /// with the same refresh token.
    public func refreshIfNeeded(
        in store: any SecretStore,
        refresh: @escaping Refresh,
        verifier: (any GitHubTokenVerifying)? = nil,
        now: (@Sendable () -> Date)? = nil
    ) async -> Outcome {
        // An actor is re-entrant across `await`, so the single flight needs an explicit task.
        if let inFlight { return await inFlight.value }
        let now = now ?? { Date() }
        let task = Task {
            let outcome = await Self.perform(store: store, refresh: refresh, now: now)
            guard outcome == .unchanged || outcome == .refreshed, let verifier else { return outcome }
            return await Self.verify(store: store, verifier: verifier, after: outcome)
        }
        inFlight = task
        defer { inFlight = nil }
        return await task.value
    }

    /// ``refreshIfNeeded(in:refresh:verifier:now:)`` with the app's own registration. Without one, every
    /// sign-in is a pasted token, and there is nothing to refresh.
    ///
    /// - Parameters:
    ///   - registration: The app's registration with GitHub.
    ///   - store: Where the sign-in is.
    ///   - client: Asks GitHub for the new token.
    ///   - verifier: Also asks GitHub whether it still accepts the sign-in.
    @discardableResult
    public func refreshIfNeeded(
        for registration: GitHubAppRegistration?, in store: any SecretStore, client: GitHubDeviceFlowClient = GitHubDeviceFlowClient(),
        verifier: (any GitHubTokenVerifying)? = nil
    ) async -> Outcome {
        guard let registration else { return .unchanged }
        return await refreshIfNeeded(
            in: store, refresh: { try await client.refresh(clientID: registration.clientID, refreshToken: $0) }, verifier: verifier)
    }

    private static func perform(
        store: any SecretStore,
        refresh: Refresh,
        now: @Sendable () -> Date
    ) async -> Outcome {
        guard let credential = try? store.readGitHubOAuthCredential(),
              let expiresAt = credential.expiresAt,
              expiresAt <= now().addingTimeInterval(refreshLeeway)
        else { return .unchanged }
        guard let refreshToken = credential.refreshToken else {
            try? store.clearGitHubOAuthCredential()
            return .signedOut
        }
        do {
            let token = try await refresh(refreshToken)
            try store.writeGitHubOAuthCredential(token.credential(issuedAt: now()))
            return .refreshed
        } catch GitHubDeviceFlowError.rejected, GitHubDeviceFlowError.expired {
            try? store.clearGitHubOAuthCredential()
            return .signedOut
        } catch {
            return .failed
        }
    }

    /// Asks GitHub whether the stored sign-in still works. Only a 401 removes it: offline or a
    /// rate limit says nothing about the token.
    private static func verify(
        store: any SecretStore,
        verifier: any GitHubTokenVerifying,
        after outcome: Outcome
    ) async -> Outcome {
        guard let token = try? store.readGitHubOAuthCredential()?.accessToken else { return outcome }
        switch await verifier.verify(token: token) {
        case .success:
            return outcome
        case .failure(.invalidToken):
            try? store.clearGitHubOAuthCredential()
            return .signedOut
        case .failure:
            return .failed
        }
    }
}
