import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Errors surfaced by the Cloudflare read client.
public enum CloudflareError: Error, Equatable, Sendable {
    /// Cloudflare answered 401/403 — the token is invalid, expired, or missing a scope. Kept
    /// distinct from ``http(status:)`` so callers can point the user at the token, not the network.
    case unauthorized
    /// Any other non-2xx status. Most callers don't consult the body for this case — Cloudflare's
    /// error envelope is normally decoded only for 2xx responses whose `success` flag is false
    /// (see ``api(message:)``) — but a caller may choose to inspect a non-2xx body first and
    /// throw ``api(message:)`` instead when it decodes as that envelope (e.g.
    /// `WebmentionInboxD1Client`, which needs to recognize a D1 "no such column" error
    /// regardless of which HTTP status Cloudflare reports it under). This case is only thrown
    /// when the body either wasn't consulted or didn't decode as the expected envelope.
    case http(status: Int)
    /// The request reached the API but Cloudflare reported failure in its response envelope
    /// (`success: false`); `message` is the first error message Cloudflare returned.
    case api(message: String)
    /// The response couldn't be interpreted at all — not HTTP, an unbuildable URL, or a body
    /// that doesn't decode as the expected envelope.
    case malformedResponse

    /// What ``api(message:)`` says when the token is good but gives access to no account.
    static let noAccountMessage = "no Cloudflare account visible to this token"

    /// Whether `error` says that Cloudflare doesn't accept the token it was sent, so that only a new
    /// sign-in helps. Meant for a request that only reads: there, a 400 is a token that Cloudflare
    /// can't read at all, not a mistake in what was asked.
    ///
    /// - Parameter error: What a Cloudflare read threw.
    /// - Returns: `false` also for every error that isn't a ``CloudflareError``, such as no connection.
    public static func isRefusedSignIn(_ error: any Error) -> Bool {
        guard let error = error as? CloudflareError else { return false }
        return [.unauthorized, .http(status: 400), .api(message: noAccountMessage)].contains(error)
    }
}

/// A single DNS record as returned by the Cloudflare API. Distinct from `DNSRecordPayload`
/// (write-only, no `id`/`proxied`) — this is the read-side shape used to list and display
/// existing records.
public struct DNSRecord: Sendable, Equatable, Identifiable {
    /// Cloudflare's record id — the handle `CloudflareWriting.deleteDNSRecord` needs, and the
    /// `Identifiable` identity SwiftUI lists key on.
    public let id: String
    /// Record type as Cloudflare reports it (`A`, `CNAME`, `MX`, `TXT`, …). Left as a string
    /// rather than an enum so unrecognized types still round-trip for display.
    public let type: String
    /// Fully-qualified record name (e.g. `www.example.com`), not the zone-relative label.
    public let name: String
    /// Raw record content exactly as stored (target hostname, IP, TXT payload, …).
    public let content: String
    /// TTL in seconds; `1` is Cloudflare's sentinel for "automatic".
    public let ttl: Int
    /// Whether traffic for this record routes through Cloudflare's proxy (the orange cloud).
    /// Read-side only — `DNSRecordPayload` deliberately doesn't carry it.
    public let proxied: Bool
    /// Cloudflare's free-text `comment` field, as read back. When it starts with `"anglesite:"`
    /// the app stamped it (`DNSRecordPayload.comment`, #1170); `DomainConfigAudit` (#1171) uses
    /// it to join this live record to its declared `anglesite.json` counterpart. `nil` when the
    /// record has no comment.
    public let comment: String?
    /// Memberwise initializer; the HTTP client and test fixtures build records directly.
    public init(id: String, type: String, name: String, content: String, ttl: Int, proxied: Bool, comment: String? = nil) {
        self.id = id
        self.type = type
        self.name = name
        self.content = content
        self.ttl = ttl
        self.proxied = proxied
        self.comment = comment
    }
}

/// Read-only Cloudflare API seam. The concrete `HTTPCloudflareClient` talks to the
/// v4 REST API; tests provide a fake. Token is passed per call (no Keychain coupling).
public protocol CloudflareReading: Sendable {
    /// Resolve a zone's id from its apex domain, or nil if the token can't see it.
    func resolveZoneID(domain: String, apiToken: String) async throws -> String?
    /// Fetch the security-relevant state for a zone. `domain` is the zone's apex hostname
    /// (already known to callers via `resolveZoneID`) — used to scope CAA/MX/SPF/DMARC
    /// grading to the apex, so a record on an unrelated subdomain can't count toward it.
    func zoneState(zoneID: String, domain: String, apiToken: String) async throws -> CloudflareZoneState
    /// Full DNS record listing for a zone — distinct from `zoneState`'s narrow security-relevant
    /// subset (CAA/MX/SPF/DMARC only). Used by the Domain DNS management feature.
    func listDNSRecords(zoneID: String, apiToken: String) async throws -> [DNSRecord]
    /// Every Worker script name (the `id` field) visible to the token's first account. Used to
    /// detect a Worker-name collision before a site's first deploy (#740).
    func workerScriptNames(apiToken: String) async throws -> [String]
    /// The zone's Workers routes, the second way for a Worker to answer at an address beside a
    /// custom domain (``CloudflareWriting/workerAttached(to:apiToken:)``). `nil`, the default
    /// answer, is from a client that can't look, so it never vouches that there are none (#1994).
    func workerRoutes(zoneID: String, apiToken: String) async throws -> [WorkerRoute]?
}

extension CloudflareReading {
    /// Can't look. See the requirement.
    public func workerRoutes(zoneID: String, apiToken: String) async throws -> [WorkerRoute]? { nil }
}

/// One Workers route of a Cloudflare zone: the requests that a Worker answers
/// ([Cloudflare's rules](https://developers.cloudflare.com/workers/configuration/routing/routes/#matching-behavior)).
public struct WorkerRoute: Sendable, Equatable {
    /// A host with an optional path, such as `example.com/*`. A `*` can begin the host and end the
    /// path.
    public let pattern: String
    /// The Worker's name. `nil` for a route that keeps Workers away from what it matches.
    public let script: String?

    /// Memberwise initializer; the HTTP client and test fixtures build routes directly.
    public init(pattern: String, script: String?) {
        self.pattern = pattern
        self.script = script
    }

    /// Whether the route matches some page of `host`.
    func matches(host: String) -> Bool {
        let pattern = parts.host.lowercased(), host = host.lowercased()
        return pattern.hasPrefix("*") ? host.hasSuffix(pattern.dropFirst()) : host == pattern
    }

    /// Whether the route matches the home page of `host`.
    func matchesHomePage(of host: String) -> Bool {
        matches(host: host) && ["", "*", "/", "/*"].contains(parts.path)
    }

    private var parts: (host: String, path: String) {
        var pattern = Substring(pattern)
        if let scheme = pattern.range(of: "://") { pattern = pattern[scheme.upperBound...] }
        let slash = pattern.firstIndex(of: "/") ?? pattern.endIndex
        var host = pattern[..<slash], path = pattern[slash...]
        // `example.com*` has its path's star next to the host.
        if path.isEmpty, host.count > 1, host.hasSuffix("*") {
            host.removeLast()
            path = "*"
        }
        return (String(host), String(path))
    }
}

/// Injectable HTTP boundary shared by every Cloudflare v4 REST client in this module.
public typealias CloudflareTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
