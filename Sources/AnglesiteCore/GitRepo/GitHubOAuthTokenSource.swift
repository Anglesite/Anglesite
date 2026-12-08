import Foundation

/// Refreshes a stored GitHub App sign-in before it expires (#2310).
///
/// Every GitHub caller reads its token synchronously (``SecretStore/readGitHubToken()``), so none
/// of them can refresh. This runs on the async paths in front of them — today, the start of a
/// publish — and leaves a valid token in the Keychain for the synchronous readers. With the App's
/// token expiration turned off (see ``GitHubAppRegistration``) the stored token has no expiry and
/// this does nothing.
///
/// An actor with one shared instance: GitHub retires a refresh token when it is used, so two
/// refreshes that both read the same stored refresh token would make the second one fail. The
/// actor runs one refresh at a time, and each one re-reads the store first.
public actor GitHubOAuthTokenSource {
    public static let shared = GitHubOAuthTokenSource()

    /// One refresh round trip. Injected so tests can stub it.
    public typealias Refresh = @Sendable (_ refreshToken: String) async throws -> GitHubOAuthToken

    /// What ``refreshIfNeeded(in:refresh:now:)`` did.
    public enum Outcome: Equatable, Sendable {
        /// No sign-in is stored, or it doesn't expire soon.
        case unchanged
        /// A new token was stored.
        case refreshed
        /// GitHub refused the refresh token (expired after six months, or already used), so the
        /// sign-in was removed. The next GitHub call finds no sign-in and asks the owner to sign in
        /// again, instead of failing with a token GitHub will never accept.
        case signedOut
        /// The refresh didn't reach GitHub. The stored sign-in is kept for the next try.
        case failed
    }

    /// Refresh this long before the real expiry, so a token doesn't expire in the middle of a
    /// publish that runs for minutes.
    static let refreshLeeway: TimeInterval = 10 * 60

    private var inFlight: Task<Outcome, Never>?

    public init() {}

    /// Refreshes the stored sign-in in `store` when it expires within ``refreshLeeway``. A caller
    /// that arrives while a refresh runs waits for it and gets its outcome, instead of starting a
    /// second refresh with the same refresh token.
    public func refreshIfNeeded(
        in store: any SecretStore,
        refresh: @escaping Refresh,
        now: (@Sendable () -> Date)? = nil
    ) async -> Outcome {
        // An actor is re-entrant across `await`, so the single flight needs an explicit task.
        if let inFlight { return await inFlight.value }
        let now = now ?? { Date() }
        let task = Task { await Self.perform(store: store, refresh: refresh, now: now) }
        inFlight = task
        defer { inFlight = nil }
        return await task.value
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
        } catch GitHubDeviceFlowError.rejected {
            try? store.clearGitHubOAuthCredential()
            return .signedOut
        } catch {
            return .failed
        }
    }
}
