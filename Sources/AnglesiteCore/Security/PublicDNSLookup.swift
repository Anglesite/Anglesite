import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Reads a domain's DNS answers as the public internet gets them, for ``SiteHostAudit`` (#1994).
///
/// Not the system's resolver, which ``SystemDomainResolutionProbe`` uses: a VPN, a content
/// blocker or a line in the Mac's `hosts` file can answer there with an address that no visitor
/// gets.
public protocol PublicDNSLooking: Sendable {
    /// The IPv4 and IPv6 addresses `host` leads to, with aliases followed. Empty when it has
    /// none; `nil` for "don't know". Never throws.
    func addresses(of host: String) async -> [String]?
    /// The nameservers of `domain`, in lower case with no final dot. Empty when it has none;
    /// `nil` for "don't know". Never throws.
    func nameservers(of domain: String) async -> [String]?
}

/// Live implementation: asks Cloudflare's public resolver over HTTPS
/// ([JSON API](https://developers.cloudflare.com/1.1.1.1/encryption/dns-over-https/make-api-requests/dns-json/)).
public struct PublicDNSLookup: PublicDNSLooking {
    /// The DNS record types asked for, with their numbers in an answer.
    enum RecordType: Int {
        case a = 1
        case ns = 2
        case txt = 16
        case aaaa = 28
    }

    /// Short deliberately, for the reason ``HTTPServedHeadersProbe`` gives: an advisory answer
    /// must not hold the owner hostage.
    private static let timeout: TimeInterval = 5
    private let transport: CloudflareTransport
    private let resolver: URL

    /// - Parameters:
    ///   - transport: Sends the request; `nil` means production.
    ///   - resolver: A DNS-over-HTTPS resolver with Cloudflare's JSON API.
    public init(
        transport: CloudflareTransport? = nil,
        resolver: URL = URL(string: "https://cloudflare-dns.com/dns-query")!
    ) {
        // Optional and resolved here (#1990, `scripts/check-async-closure-default-args.sh`).
        self.transport = transport ?? HTTPCloudflareClient.defaultTransport
        self.resolver = resolver
    }

    public func addresses(of host: String) async -> [String]? {
        async let v4 = values(name: host, type: .a)
        async let v6 = values(name: host, type: .aaaa)
        // One without the other is not the whole answer.
        guard let v4 = await v4, let v6 = await v6 else { return nil }
        return v4 + v6
    }

    public func nameservers(of domain: String) async -> [String]? {
        await values(name: domain, type: .ns)?.map(HostAddress.normalizedName)
    }

    /// The values of `name`'s records of `type`. The resolver follows an alias, so the answer can
    /// hold the alias as well; only records of `type` are returned. `nil` when the resolver
    /// couldn't be asked.
    func values(name: String, type: RecordType) async -> [String]? {
        var components = URLComponents(url: resolver, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "type", value: "\(type)".uppercased()),
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await transport(request), response.statusCode == 200,
              let body = try? JSONDecoder().decode(Response.self, from: data)
        else { return nil }
        // RCODE 0 = NOERROR, 3 = NXDOMAIN (no such name). Anything else is a resolver problem,
        // not an answer about the name.
        guard body.status == 0 || body.status == 3 else { return nil }
        return (body.answer ?? []).filter { $0.type == type.rawValue }.map(\.data)
    }

    /// The resolver's JSON answer; its keys are capitalized.
    private struct Response: Decodable {
        struct Record: Decodable {
            let type: Int
            let data: String
        }
        let status: Int
        let answer: [Record]?

        enum CodingKeys: String, CodingKey {
            case status = "Status"
            case answer = "Answer"
        }
    }
}
