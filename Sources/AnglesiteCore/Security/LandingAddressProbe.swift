import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Finds which address a visitor ends up at, so ``MainAddressAudit`` can tell whether a site's
/// other address leads to its main one (#1994).
public protocol LandingAddressProbing: Sendable {
    /// `GET https://{host}/`, 5s timeout, following redirects. Returns the host of the page the
    /// visitor sees, or `nil` for "don't know". Never throws.
    func landingHost(from host: String) async -> String?
}

/// Live implementation, shaped like ``HTTPServedHeadersProbe``.
///
/// A redirect counts whatever the last answer's status is: the visitor was sent there, also when
/// that page refuses a request that isn't from a browser. Without a redirect only a page that
/// loads counts, because an error page says nothing about where the address will lead.
///
/// Asks over `https` only. App Transport Security blocks `http` requests, so an address that sends
/// visitors on over `http` gives "don't know".
public struct HTTPLandingAddressProbe: LandingAddressProbing {
    /// Short deliberately, for the reason ``HTTPServedHeadersProbe`` gives: an advisory answer
    /// must not hold the owner hostage.
    private static let timeout: TimeInterval = 5
    private let transport: CloudflareTransport

    /// The transport parameter exists for tests; production uses a plain `URLSession` request,
    /// which follows redirects.
    public init(transport: @escaping CloudflareTransport = HTTPServedHeadersProbe.defaultTransport) {
        self.transport = transport
    }

    public func landingHost(from host: String) async -> String? {
        guard let url = URL(string: "https://\(host)/") else { return nil }
        // A permanent redirect is cacheable, and the owner checks again to see that a fix worked.
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.timeout)
        guard let (_, response) = try? await transport(request),
              let landed = response.url?.host?.lowercased()
        else { return nil }
        if landed == WebAddress.asciiHost(host), !(200..<300).contains(response.statusCode) { return nil }
        return landed
    }
}
