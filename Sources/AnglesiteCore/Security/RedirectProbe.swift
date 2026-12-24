import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where an address sends a visitor in one step. Unlike ``LandingAddressProbing``, which follows
/// every redirect and names the host at the end, this gives the whole address of the first one,
/// because Mastodon reads no further (#2695).
public enum RedirectAnswer: Equatable, Sendable {
    /// The `Location` header, letter by letter.
    case leads(to: String)
    /// It shows a page of its own, or there is nothing at that address.
    case staysThere
    /// This Mac couldn't ask.
    case unknown
}

/// Reads one redirect.
public protocol RedirectProbing: Sendable {
    /// `HEAD address`, 5s timeout, following nothing. Never throws.
    func redirect(from address: String) async -> RedirectAnswer
}

/// Live implementation.
public struct HTTPRedirectProbe: RedirectProbing {
    private static let timeout: TimeInterval = 5
    private let transport: CloudflareTransport

    /// The transport parameter exists for tests; production uses a session that follows no redirect.
    public init(transport: @escaping CloudflareTransport = MTAStsPolicyHostCommand.noRedirectTransport) {
        self.transport = transport
    }

    public func redirect(from address: String) async -> RedirectAnswer {
        guard let url = URL(string: address) else { return .staysThere }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.timeout)
        request.httpMethod = "HEAD"
        do {
            let (_, response) = try await transport(request)
            guard (300..<400).contains(response.statusCode),
                  let location = response.value(forHTTPHeaderField: "Location") else { return .staysThere }
            return .leads(to: location)
        } catch let error as URLError where Self.meansNoSuchAddress.contains(error.code) {
            return .staysThere
        } catch {
            return .unknown
        }
    }

    /// The address has no DNS record, no server or no certificate, so no service gets past it either.
    private static let meansNoSuchAddress: Set<URLError.Code> = [
        .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .secureConnectionFailed,
        .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
        .serverCertificateHasUnknownRoot,
    ]
}
