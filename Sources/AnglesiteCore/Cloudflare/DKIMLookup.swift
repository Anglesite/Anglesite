import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Checks that a domain's email signature records (DKIM) answer on the public internet (#2311),
/// so Email Setup can say "your email is signed" only when receiving servers will see it.
///
/// Asks a public DNS-over-HTTPS resolver
/// ([Cloudflare's JSON API](https://developers.cloudflare.com/1.1.1.1/encryption/dns-over-https/make-api-requests/dns-json/))
/// for TXT at `<selector>._domainkey.<domain>`. The resolver follows a CNAME (Fastmail, iCloud+,
/// Proton) to the provider's key, so one question covers both record shapes.
public struct DKIMLookup: Sendable {
    /// What the lookup found for one selector.
    public enum Answer: Equatable, Sendable {
        /// A DKIM key answers.
        case found
        /// Nothing answers yet. New records can take a few hours to reach every resolver, and a
        /// provider's key can take longer to publish (Google: up to 72 hours).
        case notYet
        /// The resolver couldn't be asked (offline, or an unexpected answer).
        case couldNotCheck
    }

    private let transport: GitHubAPITokenVerifier.Transport
    private let resolver: URL

    public init(
        transport: GitHubAPITokenVerifier.Transport? = nil,
        resolver: URL = URL(string: "https://cloudflare-dns.com/dns-query")!
    ) {
        // Optional and resolved here (#1990, `scripts/check-async-closure-default-args.sh`).
        self.transport = transport ?? GitHubAPITokenVerifier.defaultTransport
        self.resolver = resolver
    }

    /// The DKIM selectors a plan's records sign with: the first label of each `_domainkey` name.
    public static func selectors(in records: [EmailSetupPlanner.RecordTemplate]) -> [String] {
        var seen = Set<String>()
        return records.compactMap { record -> String? in
            let name = record.name.lowercased()
            guard let range = name.range(of: "._domainkey") else { return nil }
            let selector = String(name[..<range.lowerBound])
            return seen.insert(selector).inserted ? selector : nil
        }
    }

    /// Looks up `<selector>._domainkey.<domain>`.
    public func check(selector: String, domain: String) async -> Answer {
        var components = URLComponents(url: resolver, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "name", value: "\(selector)._domainkey.\(domain)"),
            URLQueryItem(name: "type", value: "TXT"),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await transport(request), response.statusCode == 200,
              let body = try? JSONDecoder().decode(Response.self, from: data)
        else { return .couldNotCheck }
        // RCODE 0 = NOERROR, 3 = NXDOMAIN (the name doesn't exist yet). Anything else is a
        // resolver problem, not an answer about the record.
        guard body.status == 0 || body.status == 3 else { return .couldNotCheck }
        let found = (body.answer ?? []).contains { answer in
            answer.type == 16 && Self.isDKIMKey(answer.data)
        }
        return found ? .found : .notYet
    }

    /// Checks every selector and returns the weakest answer: `.found` only when all are found.
    public func check(selectors: [String], domain: String) async -> Answer {
        guard !selectors.isEmpty else { return .notYet }
        var answers: [Answer] = []
        for selector in selectors { answers.append(await check(selector: selector, domain: domain)) }
        if answers.contains(.couldNotCheck) { return .couldNotCheck }
        return answers.allSatisfy { $0 == .found } ? .found : .notYet
    }

    /// A TXT answer that carries a public key (`p=` with a value). Quotes from the resolver's
    /// presentation format are ignored.
    static func isDKIMKey(_ data: String) -> Bool {
        let text = data.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: " ", with: "")
        guard let range = text.range(of: "p=", options: .caseInsensitive) else { return false }
        let after = text[range.upperBound...]
        return after.first.map { $0 != ";" } ?? false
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
