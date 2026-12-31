import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Makes and finds the Cloudflare Turnstile widget of a site, for its forms (#2946). One widget
/// serves all forms of a site. Turnstile is free for 20 widgets in an account:
/// https://developers.cloudflare.com/turnstile/plans/
public struct TurnstileWidgets: Sendable {
    /// What a form and the site's Worker need of a widget.
    public struct Widget: Sendable, Equatable {
        /// The public key in the page.
        public let siteKey: String
        /// The key with which the Worker asks Cloudflare about a visitor's result. It goes only to
        /// the Worker. The app doesn't keep it, because Cloudflare gives it again.
        public let secret: String

        /// Creates a widget's keys.
        public init(siteKey: String, secret: String) {
            self.siteKey = siteKey
            self.secret = secret
        }
    }

    /// Why there is no widget. The text goes to the log.
    public enum Failure: Error, Equatable, CustomStringConvertible {
        /// Turnstile needs the site's address, and the site has none yet.
        case noAddress
        case refused(status: Int, message: String?)

        public var description: String {
            switch self {
            case .noAddress: "the site has no address yet"
            case .refused(let status, let message): message ?? "Cloudflare answered with status \(status)"
            }
        }
    }

    /// The `.site-config` key for the widget's public key. `SiteForm.astro` reads it.
    static let siteKeyName = "TURNSTILE_SITE_KEY"
    /// The Worker's secret for the widget's secret key. `worker/worker.ts` reads it.
    static let secretName = "TURNSTILE_SECRET_KEY"
    /// Where the browser gets Turnstile from, for the site's Content Security Policy:
    /// https://developers.cloudflare.com/turnstile/reference/content-security-policy/
    static let domain = "challenges.cloudflare.com"
    /// How many addresses a widget can have on the free plan.
    private static let maxHosts = 10

    private let baseURL: URL
    private let transport: CloudflareTransport

    /// Creates a client. Both parameters are replaceable for tests.
    public init(
        baseURL: URL = URL(string: "https://api.cloudflare.com/client/v4")!,
        transport: @escaping CloudflareTransport = HTTPCloudflareClient.defaultTransport
    ) {
        self.baseURL = baseURL
        self.transport = transport
    }

    /// The widget of a site. It is found by its key, then by its name, and made when there is none. So
    /// one that the owner deleted at Cloudflare is made again, and a publish that stopped halfway makes
    /// no second one.
    ///
    /// - Parameters:
    ///   - siteName: The name of the site's Worker. It names the widget too.
    ///   - siteKey: The key that the last publish wrote, if there was one.
    ///   - siteURL: The site's address, if it is known.
    ///   - accountID: The Cloudflare account that has the site.
    ///   - token: The owner's Cloudflare sign-in.
    /// - Throws: ``Failure``, or an error of the connection.
    public func widget(
        siteName: String, siteKey: String?, siteURL: String?, accountID: String, token: String
    ) async throws -> Widget {
        let api = API(root: baseURL.appendingPathComponent("accounts/\(accountID)"), token: token, transport: transport)
        let hosts = await hosts(siteName: siteName, siteURL: siteURL, api: api)
        let name = "Forms of \(siteName) (Anglesite)"
        if let found = try await existing(siteKey: siteKey, name: name, api: api) {
            let domains = hosts + found.domains.filter { !hosts.contains($0) }
            if !Set(hosts).isSubset(of: found.domains) {
                _ = try await api.send(
                    "PUT", "challenges/widgets/\(found.sitekey)",
                    body: Settings(name: found.name, mode: found.mode, domains: Array(domains.prefix(Self.maxHosts)))
                ) as Details
            }
            return Widget(siteKey: found.sitekey, secret: found.secret)
        }
        guard !hosts.isEmpty else { throw Failure.noAddress }
        let made: Details = try await api.send(
            "POST", "challenges/widgets", body: Settings(name: name, mode: "managed", domains: hosts))
        return Widget(siteKey: made.sitekey, secret: made.secret)
    }

    private func existing(siteKey: String?, name: String, api: API) async throws -> Details? {
        if let siteKey, !siteKey.isEmpty {
            do {
                return try await api.send("GET", "challenges/widgets/\(siteKey)")
            } catch Failure.refused(status: 404, _) {
                // The owner deleted it.
            }
        }
        // The list has no secrets, so the one that fits is read by itself.
        let list: [Entry] = try await api.send("GET", "challenges/widgets?per_page=1000")
        guard let match = list.first(where: { $0.name == name }) else { return nil }
        return try await api.send("GET", "challenges/widgets/\(match.sitekey)")
    }

    /// The addresses where visitors see the site: its own domain, and the one that Cloudflare gives
    /// each Worker. An address covers its subdomains, so `www` isn't in it.
    private func hosts(siteName: String, siteURL: String?, api: API) async -> [String] {
        var hosts: [String] = []
        if let host = siteURL.flatMap({ URLComponents(string: $0)?.host?.lowercased() }) {
            hosts.append(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
        }
        // An account has no such address before its first Worker. The next publish adds it.
        if let account: Subdomain = try? await api.send("GET", "workers/subdomain"), !account.subdomain.isEmpty {
            let host = "\(siteName).\(account.subdomain).workers.dev".lowercased()
            if !hosts.contains(host) { hosts.append(host) }
        }
        return hosts
    }

    // MARK: - Cloudflare's API

    private struct Subdomain: Decodable { let subdomain: String }
    private struct Entry: Decodable { let sitekey, name: String }
    private struct Details: Decodable {
        let sitekey, secret, name, mode: String
        let domains: [String]
    }
    private struct Settings: Encodable {
        let name, mode: String
        let domains: [String]
    }
    private struct Envelope<Result: Decodable>: Decodable { let result: Result }
    private struct ErrorEnvelope: Decodable {
        struct Item: Decodable { let message: String }
        let errors: [Item]
    }

    private struct API {
        let root: URL
        let token: String
        let transport: CloudflareTransport

        func send<Result: Decodable>(_ method: String, _ path: String, body: Settings? = nil) async throws -> Result {
            guard let url = URL(string: "\(root.absoluteString)/\(path)") else { throw URLError(.badURL) }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONEncoder().encode(body)
            }
            let (data, response) = try await transport(request)
            guard (200..<300).contains(response.statusCode) else {
                let message = try? JSONDecoder().decode(ErrorEnvelope.self, from: data).errors.first?.message
                throw Failure.refused(status: response.statusCode, message: message)
            }
            return try JSONDecoder().decode(Envelope<Result>.self, from: data).result
        }
    }
}
