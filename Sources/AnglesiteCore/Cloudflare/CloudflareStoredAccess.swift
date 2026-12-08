import Foundation

/// The Cloudflare access Anglesite has stored on this Mac, and how to remove all of it (#2309).
///
/// `CloudflareAPICredentials.resolve()` tries the `CLOUDFLARE_API_TOKEN` environment variable,
/// then the OAuth sign-in, then a legacy pasted token. Signing out of OAuth alone left an old
/// pasted token as a silent fallback, so Settings' Sign Out removes both stored credentials as
/// one step. The environment variable belongs to the shell that launched the app; Anglesite
/// can't remove it.
public struct CloudflareStoredAccess: Equatable, Sendable {
    /// An OAuth sign-in is stored.
    public var hasSignIn: Bool
    /// A legacy pasted API token is stored. No current flow saves one (#1204, #2303).
    public var hasLegacyToken: Bool

    public init(hasSignIn: Bool, hasLegacyToken: Bool) {
        self.hasSignIn = hasSignIn
        self.hasLegacyToken = hasLegacyToken
    }

    /// Nothing is stored, so there is nothing for Sign Out to remove.
    public var isEmpty: Bool { !hasSignIn && !hasLegacyToken }

    /// Reads both slots. A slot that can't be read counts as stored, so Sign Out stays available
    /// to clear it.
    public static func read(from store: any SecretStore) -> CloudflareStoredAccess {
        func stored(_ read: () throws -> Bool) -> Bool { (try? read()) ?? true }
        return CloudflareStoredAccess(
            hasSignIn: stored { try store.readCloudflareOAuthCredential() != nil },
            hasLegacyToken: stored { !(try store.readCloudflareToken() ?? "").isEmpty })
    }

    /// Clears the OAuth sign-in and the legacy pasted token. Tries both even when one fails, then
    /// throws the first error, so one bad slot never leaves the other in place.
    public static func removeAll(from store: any SecretStore) throws {
        var firstError: (any Error)?
        do { try store.clearCloudflareOAuthCredential() } catch { firstError = error }
        do { try store.clearCloudflareToken() } catch { firstError = firstError ?? error }
        if let firstError { throw firstError }
    }
}
