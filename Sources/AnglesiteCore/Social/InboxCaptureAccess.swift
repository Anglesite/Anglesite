import Foundation

/// Whether the Cloudflare sign-in lets the next publish make the storage that Inbox Capture needs.
/// Turning Inbox Capture on without it makes the whole publish fail, so Site Settings and the
/// contact form setup both check first.
public enum InboxCaptureAccess: Sendable, Equatable {
    case allowed
    /// Not signed in to Cloudflare. A new site may not be connected yet.
    case notSignedIn
    /// Signed in, without the permission to store messages (Workers KV).
    case notAllowed
    /// Cloudflare didn't answer every question, for example because the connection dropped.
    case unknown

    /// Asks Cloudflare what the sign-in allows.
    /// - Parameters:
    ///   - capability: The permission to look for: the storage of messages, or the one for Turnstile
    ///     when the owner turns it on for a form.
    ///   - token: The sign-in; `nil` for none.
    ///   - prober: Replaceable for tests.
    public static func check(
        _ capability: TokenCapability = .kv, token: String?, prober: CloudflareCapabilityProber = CloudflareCapabilityProber()
    ) async -> InboxCaptureAccess {
        guard let token, !token.isEmpty else { return .notSignedIn }
        let capabilities = await prober.probe(token: token, zoneID: nil)
        if capabilities.contains(capability) { return .allowed }
        return capabilities.contains(.account) ? .notAllowed : .unknown
    }
}
