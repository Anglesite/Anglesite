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
    /// Cloudflare didn't answer any question, for example offline.
    case unknown

    public static func check(
        token: String?, prober: CloudflareCapabilityProber = CloudflareCapabilityProber()
    ) async -> InboxCaptureAccess {
        guard let token, !token.isEmpty else { return .notSignedIn }
        let capabilities = await prober.probe(token: token, zoneID: nil)
        if capabilities.contains(.kv) { return .allowed }
        return capabilities.isEmpty ? .unknown : .notAllowed
    }
}
