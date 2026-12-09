import Foundation

/// The Cloudflare access Anglesite has stored on this Mac, and how to remove all of it (#2309).
///
/// `CloudflareAPICredentials.resolve()` tries the `CLOUDFLARE_API_TOKEN` environment variable,
/// then the OAuth sign-in, then a legacy pasted token. Signing out of OAuth alone left an old
/// pasted token as a silent fallback, so Settings' Sign Out removes both stored credentials as
/// one step. The environment variable belongs to the shell that launched the app; Anglesite
/// can't remove it.
public struct CloudflareStoredAccess: Equatable, Sendable {
    /// A usable OAuth sign-in is stored.
    public var hasSignIn: Bool
    /// A legacy pasted API token is stored. No current flow saves one (#1204, #2303).
    public var hasLegacyToken: Bool
    /// Some OAuth slots are stored but they don't make a usable sign-in — for example, a refresh
    /// token left after a sign-out that couldn't clear every slot. Sign Out stays available to
    /// clear them.
    public var hasSignInLeftovers: Bool
    /// A slot couldn't be read (for example, the Keychain refused). The flags above then count it
    /// as stored, so Sign Out stays available, but the row must not claim a connection it couldn't
    /// check (#2340 review).
    public var readFailed: Bool

    public init(hasSignIn: Bool, hasLegacyToken: Bool, hasSignInLeftovers: Bool = false, readFailed: Bool = false) {
        self.hasSignIn = hasSignIn
        self.hasLegacyToken = hasLegacyToken
        self.hasSignInLeftovers = hasSignInLeftovers
        self.readFailed = readFailed
    }

    /// Nothing is stored, so there is nothing for Sign Out to remove.
    public var isEmpty: Bool { !hasSignIn && !hasLegacyToken && !hasSignInLeftovers }

    /// Reads both credentials. A slot that can't be read counts as stored, so Sign Out stays
    /// available to clear it.
    public static func read(from store: any SecretStore) -> CloudflareStoredAccess {
        var readFailed = false
        func stored(_ read: () throws -> Bool) -> Bool {
            do { return try read() } catch { readFailed = true; return true }
        }
        let hasSignIn = stored { try store.readCloudflareOAuthCredential() != nil }
        let anyOAuthSlot = SecretAccounts.cloudflareOAuthSlots.contains { account in
            stored { !(try store.read(account: account) ?? "").isEmpty }
        }
        return CloudflareStoredAccess(
            hasSignIn: hasSignIn,
            hasLegacyToken: stored { !(try store.readCloudflareToken() ?? "").isEmpty },
            hasSignInLeftovers: !hasSignIn && anyOAuthSlot,
            readFailed: readFailed)
    }

    /// Whether `CLOUDFLARE_API_TOKEN` is set in `environment`. Anglesite uses it before anything
    /// it stored, and can't remove it, so Sign Out doesn't end access while it is set.
    public static func hasEnvironmentToken(
        in environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        !(environment["CLOUDFLARE_API_TOKEN"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Clears the OAuth sign-in and the legacy pasted token. Tries every slot even when one
    /// fails, then throws the first error, so one bad slot never leaves the others in place.
    /// Runs through `coordinator`, so a token refresh already in flight can't write the sign-in
    /// back afterwards.
    public static func removeAll(
        from store: any SecretStore,
        coordinator: CloudflareOAuthRefreshCoordinator = .shared
    ) async throws {
        try await coordinator.signOut {
            var firstError: (any Error)?
            do { try store.clearCloudflareOAuthCredential() } catch { firstError = error }
            do { try store.clearCloudflareToken() } catch { firstError = firstError ?? error }
            if let firstError { throw firstError }
        }
    }
}
