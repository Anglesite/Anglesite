import Foundation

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

    private let dns: PublicDNSLookup

    public init(
        transport: CloudflareTransport? = nil,
        resolver: URL = URL(string: "https://cloudflare-dns.com/dns-query")!
    ) {
        dns = PublicDNSLookup(transport: transport, resolver: resolver)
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
        guard let values = await dns.values(name: "\(selector)._domainkey.\(domain)", type: .txt)
        else { return .couldNotCheck }
        return values.contains(where: Self.isDKIMKey) ? .found : .notYet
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
}
