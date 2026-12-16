import Foundation
// URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin platforms
// (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What publishing one MTA-STS / TLS-RPT TXT record does to the records already at its name
/// (#2313). Built by ``MTAStsPolicyAsset/plan(desired:existing:previousReportMailbox:)`` — pure, so the settings model
/// can ask the owner before anything changes and tests can cover every case without a network.
public struct MTAStsDNSChange: Sendable, Equatable {
    /// The record Anglesite wants at this name.
    public let record: MTAStsPolicyAsset.DNSRecord
    /// Records at this name to delete first. RFC 8461 §3.1 and RFC 8460 §3 both make more than
    /// one matching TXT record invalid, so anything else at the name has to go.
    public let remove: [DNSRecord]
    /// Whether ``record`` must be added (`false` when an identical record is already there).
    public let add: Bool
    /// Whether ``remove`` holds a record that isn't clearly Anglesite's own earlier value (for
    /// example a hand-made record, or one from a reporting or hosted MTA-STS service). Such a
    /// change needs the owner's approval first. See ``MTAStsPolicyAsset/plan(desired:existing:previousReportMailbox:)``.
    public let needsConfirmation: Bool

    /// Memberwise init.
    public init(record: MTAStsPolicyAsset.DNSRecord, remove: [DNSRecord], add: Bool, needsConfirmation: Bool) {
        self.record = record
        self.remove = remove
        self.add = add
        self.needsConfirmation = needsConfirmation
    }

    /// Nothing to do: exactly the wanted record is already there.
    public var isNoChange: Bool { remove.isEmpty && !add }
}

extension MTAStsPolicyAsset {
    /// Plans each desired record against the zone's live records (#2313).
    ///
    /// For each desired record, only TXT records whose name matches (case-insensitively) are
    /// considered. Cloudflare can return TXT content wrapped in double quotes, so content is
    /// compared with those quotes removed.
    /// - An identical record that is alone at the name: no change.
    /// - Other records at the name are removed. Removing one that is clearly Anglesite's own
    ///   earlier value needs no approval (see `isEarlierAnglesiteValue(_:replacing:previousReportMailbox:)`).
    ///   Removing anything else sets ``MTAStsDNSChange/needsConfirmation`` — a matching `v=` tag
    ///   alone is not enough, because reporting services and hosted MTA-STS providers publish the
    ///   same kind of record (#2320 review).
    /// - The desired record is added unless an identical one is kept.
    ///
    /// - Parameters:
    ///   - desired: The records the site's policy needs, as ``dnsRecords(for:settings:)`` returns them.
    ///   - existing: The zone's live DNS records.
    ///   - previousReportMailbox: The TLS-RPT mailbox this site saved before the current
    ///     edit, as ``normalizedReportMailbox(_:)`` returns it, or `nil`.
    public static func plan(
        desired: [MTAStsPolicyAsset.DNSRecord], existing: [AnglesiteCore.DNSRecord],
        previousReportMailbox: String? = nil
    ) -> [MTAStsDNSChange] {
        desired.map { record in
            let atName = existing.filter {
                $0.type.caseInsensitiveCompare("TXT") == .orderedSame
                    && $0.name.caseInsensitiveCompare(record.name) == .orderedSame
            }
            let keeper = atName.first { unquoted($0.content) == record.content }
            let remove = atName.filter { $0.id != keeper?.id }
            let needsConfirmation = remove.contains {
                !isEarlierAnglesiteValue($0, replacing: record, previousReportMailbox: previousReportMailbox)
            }
            return MTAStsDNSChange(record: record, remove: remove, add: keeper == nil, needsConfirmation: needsConfirmation)
        }
    }

    /// The HTTPS host senders fetch the policy from (RFC 8461 §3.2): `mta-sts.<domain>`.
    public static func policyHost(for domain: String) -> String {
        "mta-sts.\(domain)"
    }

    /// TXT content without one pair of surrounding double quotes.
    static func unquoted(_ content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") else { return trimmed }
        return String(trimmed.dropFirst().dropLast())
    }

    /// Whether `old` is clearly a value Anglesite published earlier for `desired`'s name, so
    /// replacing it is only a policy update:
    /// - it carries the comment Anglesite stamps on records it adds (`anglesite:email:mta-sts`);
    /// - or, for `_mta-sts`, it is exactly Anglesite's `v=STSv1; id=<id>;` shape, so only the `id`
    ///   differs. (A hosted MTA-STS provider's record has the same shape; such a provider also
    ///   holds `mta-sts.<domain>`, which `MTAStsPolicyHostCommand` reports before any record
    ///   changes, so the record is never reached.);
    /// - or, for `_smtp._tls`, it is `v=TLSRPTv1; rua=<the mailbox this site saved before>`.
    static func isEarlierAnglesiteValue(
        _ old: AnglesiteCore.DNSRecord, replacing desired: MTAStsPolicyAsset.DNSRecord, previousReportMailbox: String?
    ) -> Bool {
        if old.comment == "anglesite:\(DomainRecordPurpose.Email.mtaSTS)" { return true }
        let content = unquoted(old.content)
        if desired.content.hasPrefix("v=STSv1;") {
            return content.wholeMatch(of: #/v=STSv1;\s*id=[A-Za-z0-9]{1,32};?/#) != nil
        }
        if desired.content.hasPrefix("v=TLSRPTv1;"), let previousReportMailbox {
            return content == "v=TLSRPTv1; rua=\(previousReportMailbox)"
        }
        return false
    }
}

/// Connects `mta-sts.<domain>` to the published site and checks that it serves the policy
/// (#2313). Without this host, sending mail servers can't fetch the policy, so the TXT records
/// alone do nothing (`MTAStsPolicyAsset`'s type note).
///
/// The site's Worker already serves the template-generated `/.well-known/mta-sts.txt` on every
/// host attached to it, so attaching the host as a Workers Custom Domain (which also issues its
/// certificate) is all the hosting it needs.
public struct MTAStsPolicyHostCommand: Sendable {
    /// Outcome of one connect-and-check run. Each case maps to one plain sentence in the UI.
    public enum Outcome: Sendable, Equatable {
        /// The host is connected and serves the expected policy over HTTPS.
        case ready(host: String)
        /// The host is connected, but the policy isn't served yet: the certificate can take a few
        /// minutes, or the site needs publishing so the policy file is included.
        case connectedNotServingYet(host: String)
        /// The site has never been published, so there is no site to connect the host to.
        case siteNotPublished
        /// The mail domain isn't on the connected Cloudflare account.
        case notConnected(host: String)
        /// Another Cloudflare Worker already uses the host. Never silently moved.
        case inUseElsewhere(host: String, ownedBy: String)
        /// No Cloudflare credential is available.
        case noToken
        /// Cloudflare refused or failed the attach; details go to the Debug pane.
        case failed(host: String)

        /// Whether the host is connected, so publishing the TXT records helps. On any other
        /// outcome a new `_mta-sts` id would send mail servers to a host that can't answer, so
        /// callers leave the records alone (#2320 review).
        public var allowsPublishingRecords: Bool {
            switch self {
            case .ready, .connectedNotServingYet: return true
            case .siteNotPublished, .notConnected, .inUseElsewhere, .noToken, .failed: return false
            }
        }
    }

    private let client: any CloudflareWriting
    private let tokenProvider: @Sendable () async -> String?
    private let transport: CloudflareTransport

    /// - Parameters:
    ///   - client: Cloudflare writer; tests inject a fake.
    ///   - tokenProvider: `nil` means the shared resolver (`DomainOperations.defaultTokenProvider`).
    ///     Optional rather than a closure default per #1990.
    ///   - transport: The HTTPS fetch for the policy check; `nil` means ``noRedirectTransport``.
    public init(
        client: any CloudflareWriting = HTTPCloudflareClient(),
        tokenProvider: (@Sendable () async -> String?)? = nil,
        transport: CloudflareTransport? = nil
    ) {
        self.client = client
        self.tokenProvider = tokenProvider ?? DomainOperations.defaultTokenProvider
        self.transport = transport ?? Self.noRedirectTransport
    }

    /// The production policy fetch: a `URLSession` that never follows a redirect, so a 3xx comes
    /// back as itself and fails the `200` check. RFC 8461 §3.3 senders don't follow redirects, so
    /// a policy reached only through one — even on the same host — doesn't work for them
    /// (#2320 review). Ephemeral: the check must not reuse cookies or cached answers.
    public static let noRedirectTransport: CloudflareTransport = { request in
        let (data, response) = try await noRedirectSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    private static let noRedirectSession = URLSession(
        configuration: .ephemeral, delegate: RefuseRedirects(), delegateQueue: nil)

    /// Answers every redirect with `nil`, which hands the 3xx response itself to the caller.
    /// Darwin gets the async form (its completion-handler form is `@Sendable` there, and a
    /// signature that only nearly matches would be silently ignored); swift-corelibs-foundation
    /// gets the completion-handler form it calls. `servesPolicy` also checks the final URL, so a
    /// redirect still fails even if this delegate were bypassed.
    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        #if canImport(FoundationNetworking)
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
        #else
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
        #endif
    }

    /// Attaches `mta-sts.<settings.domain>` to the site's Worker (`CF_PROJECT_NAME` in the site's
    /// `.site-config`), then checks the policy. `source` tags the Debug-pane line on failure.
    public func run(
        settings: MTAStsPolicyAsset.Settings, siteDirectory: URL, source: String = "mta-sts"
    ) async -> Outcome {
        let domain = MTAStsPolicyAsset.normalizedDomain(settings.domain)
        let host = MTAStsPolicyAsset.policyHost(for: domain)
        let configURL = siteDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        let config = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        guard let workerScriptName = SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !workerScriptName.isEmpty
        else { return .siteNotPublished }
        guard let token = await tokenProvider() else { return .noToken }

        let attach: CustomDomainAttachResult
        do {
            attach = try await client.attachWorkersCustomDomain(
                hostname: host, workerScriptName: workerScriptName, apiToken: token)
        } catch {
            await LogCenter.shared.append(
                source: source, stream: .stderr,
                text: "couldn't connect \(host) to the site's Worker \(workerScriptName): \(error)")
            return .failed(host: host)
        }
        switch attach {
        case .zoneNotFound:
            return .notConnected(host: host)
        case .conflict(let ownedBy):
            return .inUseElsewhere(host: host, ownedBy: ownedBy)
        case .attached, .alreadyAttached:
            break
        }
        return await servesPolicy(host: host, mode: settings.mode, source: source)
            ? .ready(host: host) : .connectedNotServingYet(host: host)
    }

    /// `GET https://<host>/.well-known/mta-sts.txt` and check it is the policy this site set. Only
    /// a direct `200` counts: the transport doesn't follow redirects (``noRedirectTransport``),
    /// because RFC 8461 §3.3 senders don't either.
    func servesPolicy(host: String, mode: MTAStsPolicyAsset.Mode, source: String) async -> Bool {
        guard let url = URL(string: "https://\(host)/.well-known/mta-sts.txt") else { return false }
        do {
            let (data, http) = try await transport(URLRequest(url: url, timeoutInterval: 10))
            // `http.url` differs from `url` only if a redirect was followed after all.
            guard http.statusCode == 200, http.url == nil || http.url == url else {
                await LogCenter.shared.append(
                    source: source, stream: .stderr,
                    text: "\(url.absoluteString) answered HTTP \(http.statusCode) at \(http.url?.absoluteString ?? "?"); mail servers need a direct 200, so the MTA-STS policy isn't served yet.")
                return false
            }
            return Self.isPolicy(String(decoding: data, as: UTF8.self), mode: mode)
        } catch {
            await LogCenter.shared.append(
                source: source, stream: .stderr,
                text: "couldn't fetch \(url.absoluteString): \(error)")
            return false
        }
    }

    /// Whether `body` is an STSv1 policy in `mode` (RFC 8461 §3.2 key/value lines).
    static func isPolicy(_ body: String, mode: MTAStsPolicyAsset.Mode) -> Bool {
        let lines = Set(body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) })
        return lines.contains("version: STSv1") && lines.contains("mode: \(mode.rawValue)")
    }
}
