import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An atproto account, found from what the owner typed: its permanent ID, its handle, and the
/// server (PDS) that holds its records.
public struct ATProtoIdentity: Equatable, Sendable {
    /// The account's permanent ID, e.g. `did:plc:…`.
    public let did: String
    /// The handle, only when the DID document and the handle's own domain agree on it.
    public let handle: String?
    /// The origin of the account's PDS.
    public let pdsURL: URL
}

/// Finds an atproto account from a handle or DID: component 1 of
/// `docs/superpowers/specs/2026-08-20-atproto-oauth-dpop-par-design.md`, which the PAR/token half
/// (``ATProtoOAuthClient``) takes as already done.
///
/// A handle is a claim in two directions, and both are checked
/// ([handle spec](https://atproto.com/specs/handle)): the handle's domain names the DID, and the
/// DID document names the handle. Without the second check, anyone could point a domain at another
/// person's account.
public struct ATProtoIdentityResolver: Sendable {
    public typealias Transport = ATProtoOAuthClient.Transport

    private let transport: Transport
    private let handleTransport: Transport
    private let dnsResolver: URL
    private let plcDirectory: URL

    /// - Parameters:
    ///   - transport: Fetches DNS answers and DID documents; `nil` means production.
    ///   - handleTransport: Fetches the handle's own `/.well-known/atproto-did`; `nil` means
    ///     `transport` when that is given, else production.
    ///   - dnsResolver: A DNS-over-HTTPS resolver with Cloudflare's JSON API, as in ``DKIMLookup``.
    ///   - plcDirectory: The directory of `did:plc` accounts.
    public init(
        transport: Transport? = nil,
        handleTransport: Transport? = nil,
        dnsResolver: URL = URL(string: "https://cloudflare-dns.com/dns-query")!,
        plcDirectory: URL = URL(string: "https://plc.directory")!
    ) {
        self.transport = transport ?? ATProtoOAuthTransport.standard
        self.handleTransport = handleTransport ?? transport ?? ATProtoOAuthTransport.followingRedirects
        self.dnsResolver = dnsResolver
        self.plcDirectory = plcDirectory
    }

    /// Finds the account for `identifier`, a handle or a DID. Pass it through
    /// ``normalizedIdentifier(_:)`` first.
    ///
    /// - Throws: ``ATProtoOAuthError/identityResolutionFailed(_:)`` when there is no such account
    ///   or its documents disagree, ``ATProtoOAuthError/network(_:)`` when a server couldn't be
    ///   reached.
    public func resolve(_ identifier: String) async throws -> ATProtoIdentity {
        if identifier.hasPrefix("did:") {
            let document = try await didDocument(for: identifier)
            // The account was named by its ID, so a handle that doesn't check out is only unnamed.
            var verified: String?
            if let claimed = document.handle, (try? await did(forHandle: claimed)) == identifier {
                verified = claimed
            }
            return ATProtoIdentity(did: identifier, handle: verified, pdsURL: document.pdsURL)
        }
        guard Self.isHandle(identifier) else {
            throw ATProtoOAuthError.identityResolutionFailed("\(identifier) isn't a valid handle")
        }
        let did = try await did(forHandle: identifier)
        let document = try await didDocument(for: did)
        guard document.handle == identifier else {
            throw ATProtoOAuthError.identityResolutionFailed(
                "\(identifier) points to \(did), but that account's handle is \(document.handle ?? "not set")")
        }
        return ATProtoIdentity(did: did, handle: identifier, pdsURL: document.pdsURL)
    }

    // MARK: - What the owner typed

    /// Cleans up a typed or pasted account name: `@Alice.example`, or a Bluesky profile address,
    /// becomes `alice.example`. Bluesky's app wraps a copied handle in invisible text-direction
    /// marks, so those go too. `nil` when the rest is neither a handle nor a DID.
    public static func normalizedIdentifier(_ raw: String) -> String? {
        let visible = String(String.UnicodeScalarView(raw.unicodeScalars.filter {
            $0.properties.generalCategory != .format && $0.properties.generalCategory != .control
        }))
        var text = visible.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://bsky.app/profile/", "bsky.app/profile/", "at://"]
        where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count).prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        }
        if text.hasPrefix("@") { text.removeFirst() }
        text = text.lowercased()
        return isHandle(text) || isDID(text) ? text : nil
    }

    /// Top-level domains the handle spec bars from ever resolving, plus `test`, which it keeps for
    /// development.
    private static let reservedTopLevelDomains: Set<String> = [
        "alt", "arpa", "example", "internal", "invalid", "local", "localhost", "onion", "test",
    ]

    /// The handle spec's syntax rules: a lowercase ASCII domain name with at least two labels. The
    /// last label can't start with a digit, so an IP address never passes.
    static func isHandle(_ text: String) -> Bool {
        isPublicHostname(text) && text != "handle.invalid"
    }

    /// Whether `text` is an ID of one of the two kinds that atproto supports. A `did:web` is a bare
    /// hostname there, never a path or port.
    static func isDID(_ text: String) -> Bool {
        if text.hasPrefix("did:web:") { return isPublicHostname(String(text.dropFirst("did:web:".count))) }
        guard text.hasPrefix("did:plc:") else { return false }
        let id = text.dropFirst("did:plc:".count)
        return id.utf8.count == 24 && id.utf8.allSatisfy { byte in
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
                || (UInt8(ascii: "2")...UInt8(ascii: "7")).contains(byte)
        }
    }

    /// Whether `host` is a domain name that can be a public server. Used for every host this flow
    /// reads from another server's document, so none of them can aim a request at this Mac or its
    /// local network by address or by a reserved name.
    static func isPublicHostname(_ host: String) -> Bool {
        guard host.utf8.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let last = labels.last, let first = last.utf8.first,
              !(UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first),
              !reservedTopLevelDomains.contains(String(last))
        else { return false }
        return labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                && label.utf8.allSatisfy { byte in
                    (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
                        || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                        || byte == UInt8(ascii: "-")
                }
        }
    }

    /// `text` as a bare HTTPS origin on a public host (no user, path, query, or fragment), or `nil`.
    static func httpsOrigin(_ text: String) -> URL? {
        guard let url = httpsURL(text), url.path.isEmpty || url.path == "/", url.query == nil else { return nil }
        var origin = URLComponents()
        origin.scheme = "https"
        origin.host = url.host?.lowercased()
        origin.port = url.port
        return origin.url
    }

    /// `text` as an HTTPS URL on a public host, with no user or fragment, or `nil`.
    static func httpsURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.fragment == nil,
              let host = url.host, isPublicHostname(host.lowercased())
        else { return nil }
        return url
    }

    // MARK: - Handle to DID

    /// DNS first, then the handle's web server: the spec prefers the DNS answer when both exist.
    private func did(forHandle handle: String) async throws -> String {
        var failure: (any Error)?
        do {
            if let did = try await didFromDNS(handle: handle) { return did }
        } catch let error as ATProtoOAuthError {
            // Records that contradict each other are an answer. An unreachable resolver isn't.
            guard case .network = error else { throw error }
            failure = error
        }
        do {
            if let did = try await didFromWellKnown(handle: handle) { return did }
        } catch {
            // The handle's domain often has no web server at all, so this says nothing about the
            // owner's connection unless DNS failed too.
            if failure != nil { throw error }
        }
        if let failure { throw failure }
        throw ATProtoOAuthError.identityResolutionFailed("no account found for \(handle)")
    }

    private struct DNSAnswer: Decodable {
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

    private func didFromDNS(handle: String) async throws -> String? {
        var components = URLComponents(url: dnsResolver, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "name", value: "_atproto.\(handle)"),
            URLQueryItem(name: "type", value: "TXT"),
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        let (data, http) = try await send(request, over: transport)
        // 0 is an answer and 3 is "no such name"; anything else is the resolver's own trouble.
        guard http.statusCode == 200, let body = try? JSONDecoder().decode(DNSAnswer.self, from: data),
              body.status == 0 || body.status == 3
        else { throw ATProtoOAuthError.network("the DNS lookup for \(handle) failed (HTTP \(http.statusCode))") }
        let dids = Set((body.answer ?? []).compactMap { record -> String? in
            guard record.type == 16 else { return nil }
            // One TXT value arrives quoted, in several quoted parts when it is long.
            let value = record.data.replacingOccurrences(of: "\" \"", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            return value.hasPrefix("did=") ? String(value.dropFirst(4)) : nil
        })
        guard dids.count <= 1 else {
            throw ATProtoOAuthError.identityResolutionFailed("\(handle) has more than one account in its DNS records")
        }
        return dids.first
    }

    private func didFromWellKnown(handle: String) async throws -> String? {
        guard let url = URL(string: "https://\(handle)/.well-known/atproto-did") else { return nil }
        let (data, http) = try await send(URLRequest(url: url), over: handleTransport)
        guard (200..<300).contains(http.statusCode), data.count <= 2048 else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // A site that answers every path with its home page isn't an answer.
        return Self.isDID(text) ? text : nil
    }

    // MARK: - DID to PDS

    private struct DIDDocument: Decodable {
        struct Service: Decodable {
            let id: String
            let type: String
            /// The DID spec also allows an object or a list here, which atproto doesn't use.
            let serviceEndpoint: String?

            enum CodingKeys: String, CodingKey { case id, type, serviceEndpoint }

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                id = try container.decode(String.self, forKey: .id)
                type = (try? container.decode(String.self, forKey: .type)) ?? ""
                serviceEndpoint = try? container.decode(String.self, forKey: .serviceEndpoint)
            }
        }
        let id: String
        let alsoKnownAs: [String]?
        let service: [Service]?
    }

    private func didDocument(for did: String) async throws -> (handle: String?, pdsURL: URL) {
        guard let url = didDocumentURL(for: did) else {
            throw ATProtoOAuthError.identityResolutionFailed("\(did) isn't a supported account ID")
        }
        let (data, http) = try await send(URLRequest(url: url), over: transport)
        guard http.statusCode == 200 else {
            let detail = "the record of \(did) answered HTTP \(http.statusCode)"
            throw http.statusCode >= 500
                ? ATProtoOAuthError.network(detail) : ATProtoOAuthError.identityResolutionFailed(detail)
        }
        guard let document = try? JSONDecoder().decode(DIDDocument.self, from: data), document.id == did else {
            throw ATProtoOAuthError.identityResolutionFailed("the record of \(did) isn't readable")
        }
        let service = document.service?.first {
            ($0.id == "#atproto_pds" || $0.id == "\(did)#atproto_pds") && $0.type == "AtprotoPersonalDataServer"
        }
        guard let endpoint = service?.serviceEndpoint, let pdsURL = Self.httpsOrigin(endpoint) else {
            throw ATProtoOAuthError.identityResolutionFailed("the record of \(did) names no usable server")
        }
        let handle = document.alsoKnownAs?.first { $0.hasPrefix("at://") }
            .map { String($0.dropFirst("at://".count)).lowercased() }
        return (handle.flatMap { Self.isHandle($0) ? $0 : nil }, pdsURL)
    }

    private func didDocumentURL(for did: String) -> URL? {
        guard Self.isDID(did) else { return nil }
        return did.hasPrefix("did:web:")
            ? URL(string: "https://\(did.dropFirst("did:web:".count))/.well-known/did.json")
            : plcDirectory.appendingPathComponent(did)
    }

    private func send(_ request: URLRequest, over transport: Transport) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport(request)
        } catch {
            try Task.checkCancellation()
            throw ATProtoOAuthError.network("\(request.url?.host ?? "the server"): \(error.localizedDescription)")
        }
    }
}
