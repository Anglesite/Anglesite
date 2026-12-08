import Foundation

/// A value only the email provider can give: a signature key (DKIM) or a domain-verification
/// token, created per account in the provider's dashboard (#2311).
///
/// The owner pastes the value into one field; Anglesite checks its shape, builds the DNS record
/// itself, and adds it with the rest of the plan. The owner never types a record name or type.
///
/// Why a paste and not something fully automatic (checked 2026-12-08, see #2311):
/// - [Domain Connect](https://developers.cloudflare.com/dns/reference/domain-connect/) on
///   Cloudflare works only when the email provider itself starts the flow: each request is signed
///   with the provider's own key. Anglesite can't start it on a provider's behalf.
/// - Of these providers only Zoho has an API that returns the DKIM key
///   ([Zoho Mail Domain API](https://www.zoho.com/mail/help/api/domain-api.html)); using it needs a
///   registered Zoho app (a follow-up). Google, Apple and Proton document no such API.
/// - Where the value follows a documented pattern from the domain name alone (Fastmail's three
///   signature records, iCloud+'s `sig1` record), the plan adds it with no paste at all.
public struct EmailProviderValue: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// A DKIM public key, added as TXT at `<selector>._domainkey`. `selector` is `nil` when the
        /// owner chose it at the provider (Zoho), so the owner gives it too.
        case signatureKey(selector: String?)
        /// One DKIM record that points at the provider (CNAME `name` → the pasted host).
        case signatureHost(name: String)
        /// The domain-verification token, added as TXT at the apex. `prefix` is the start every
        /// token has, when the provider documents one.
        case verification(prefix: String?)
    }

    /// Stable within a plan; keys the owner's input. The app words each value from its `id`,
    /// `kind` and the plan's provider (AnglesiteCore carries no owner-facing copy).
    public let id: String
    public let kind: Kind

    public init(id: String, kind: Kind) {
        self.id = id
        self.kind = kind
    }

    /// Whether the value signs mail. A missing signature sends more mail to spam folders.
    public var isSignature: Bool {
        if case .verification = kind { return false }
        return true
    }

    /// The DKIM selector this value signs with, when the plan fixes it.
    public var selector: String? {
        switch kind {
        case .signatureKey(let selector): return selector
        case .signatureHost(let name): return Self.selectorLabel(name)
        case .verification: return nil
        }
    }

    /// Whether the zone already holds this value's record, so a second run of Email Setup
    /// doesn't ask for it again (#2311). `existing` names are fully qualified. `purpose` is the
    /// provider's record purpose (`email:<provider>`), stamped in each record's comment.
    ///
    /// - A fixed-selector key or a signature host: any record at that name (a CNAME can't share
    ///   its name, and one DKIM key per selector is the rule).
    /// - A key whose selector the owner chooses: a DKIM key Anglesite added for this provider.
    /// - A verification token: an apex TXT with the provider's prefix, or, with no known prefix,
    ///   an apex TXT (not SPF) Anglesite added for this provider.
    public func isSet(in existing: [DNSRecord], domain: String, purpose: String) -> Bool {
        let domain = domain.lowercased()
        func fqdn(_ record: DNSRecord) -> String {
            var name = record.name.lowercased()
            if name.hasSuffix(".") { name.removeLast() }
            return name
        }
        func ours(_ record: DNSRecord) -> Bool { record.comment == "anglesite:\(purpose)" }
        switch kind {
        case .signatureKey(let selector?):
            return existing.contains { fqdn($0) == "\(selector)._domainkey.\(domain)" }
        case .signatureHost(let name):
            return existing.contains { fqdn($0) == "\(name.lowercased()).\(domain)" }
        case .signatureKey(nil):
            return existing.contains {
                $0.type.uppercased() == "TXT" && fqdn($0).hasSuffix("._domainkey.\(domain)") && ours($0)
            }
        case .verification(let prefix):
            return existing.contains { record in
                guard record.type.uppercased() == "TXT", fqdn(record) == domain else { return false }
                let content = Self.unquoted(record.content).lowercased()
                if let prefix { return content.hasPrefix(prefix.lowercased()) }
                return !content.hasPrefix("v=spf1") && ours(record)
            }
        }
    }

    /// Why a pasted value can't be used. The app words each case.
    public enum Problem: Error, Equatable, Sendable {
        /// Not a DKIM key (`v=DKIM1; … p=…`, or the bare key).
        case notASignatureKey
        /// Not a host name (`something.provider.example`).
        case notAHostName
        /// Doesn't start the way this provider's tokens start.
        case wrongPrefix(expected: String)
        /// Has spaces or is too short to be a token.
        case notAToken
        /// The selector isn't a single DNS label.
        case notASelector
    }

    /// The DNS record for `input`, or why it can't be used. `selector` is read only for a
    /// ``Kind/signatureKey(selector:)`` without its own selector. Quotes, spaces at the ends and a
    /// pasted record name in front are tolerated: owners paste what the dashboard shows.
    public func record(for input: String, selector: String? = nil) -> Result<EmailSetupPlanner.RecordTemplate, Problem> {
        let value = Self.unquoted(input)
        switch kind {
        case .signatureKey(let fixed):
            guard let label = Self.selectorLabel(fixed ?? selector ?? "") else { return .failure(.notASelector) }
            guard let key = Self.dkimKey(value) else { return .failure(.notASignatureKey) }
            return .success(.init(type: "TXT", name: "\(label)._domainkey", content: key))
        case .signatureHost(let name):
            guard let host = Self.hostName(value) else { return .failure(.notAHostName) }
            return .success(.init(type: "CNAME", name: name, content: host))
        case .verification(let prefix):
            guard let token = Self.token(value) else { return .failure(.notAToken) }
            if let prefix, !token.lowercased().hasPrefix(prefix.lowercased()) {
                return .failure(.wrongPrefix(expected: prefix))
            }
            return .success(.init(type: "TXT", name: "@", content: token))
        }
    }

    // MARK: - Shapes

    /// Joins a TXT value the dashboard shows as several quoted strings, and drops the quotes.
    static func unquoted(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let quotes = text.filter { $0 == "\"" }.count
        if quotes > 0, quotes % 2 == 0 {
            // `"v=DKIM1; k=rsa; " "p=MIIB…"` → the strings joined, as DNS joins them.
            let parts = text.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
            if !parts.isEmpty { text = parts.joined() }
        } else if quotes > 0 {
            // A stray quote (half a copy): drop the quotes and keep the rest.
            text = text.replacingOccurrences(of: "\"", with: "")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A full `v=DKIM1` record, or a bare base64 key wrapped into one.
    static func dkimKey(_ value: String) -> String? {
        var compact = value.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
        if let start = compact.range(of: "v=DKIM1", options: .caseInsensitive)?.lowerBound {
            // A pasted `google._domainkey TXT v=DKIM1; …` row: keep only the value.
            compact = String(compact[start...])
            let tags = compact.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let p = tags.first(where: { $0.lowercased().hasPrefix("p=") }),
                  isBase64Key(String(p.dropFirst(2)).replacingOccurrences(of: " ", with: ""))
            else { return nil }
            return tags.filter { !$0.isEmpty }.joined(separator: "; ")
        }
        let key = compact.replacingOccurrences(of: " ", with: "")
        return isBase64Key(key) ? "v=DKIM1; k=rsa; p=\(key)" : nil
    }

    /// An RSA public key in base64 is well over 100 characters, even at 1024 bits.
    private static func isBase64Key(_ key: String) -> Bool {
        key.count >= 100 && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+/=".contains($0)) }
    }

    /// A host name with at least two dots; a trailing dot and a `name → host` paste are tolerated.
    static func hostName(_ value: String) -> String? {
        let last = value.split(whereSeparator: { $0 == " " || $0 == "\t" }).last.map(String.init) ?? ""
        var host = last.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 3, labels.allSatisfy({ isLabel($0) }) else { return nil }
        return host
    }

    /// One token with no spaces, like `protonmail-verification=abc123`.
    static func token(_ value: String) -> String? {
        guard value.count >= 8, !value.contains(where: \.isWhitespace) else { return nil }
        return value
    }

    /// A selector like `zoho` or `zmail`; `zoho._domainkey` pasted whole is tolerated.
    static func selectorLabel(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let range = text.range(of: "._domainkey") { text = String(text[..<range.lowerBound]) }
        return isLabel(Substring(text)) ? text : nil
    }

    private static func isLabel(_ label: Substring) -> Bool {
        !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
            && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}
