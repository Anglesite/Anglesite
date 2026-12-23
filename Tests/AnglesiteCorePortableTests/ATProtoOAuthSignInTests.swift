// The Bluesky sign-in (#1485): account lookup, server discovery, the whole sign-in, and publishing
// with it. Everything that signs a request needs CryptoKit, so those suites run on a Mac only.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore

private let aliceDID = "did:plc:aaaaaaaaaaaaaaaaaaaaaaaa"
private let otherDID = "did:plc:bbbbbbbbbbbbbbbbbbbbbbbb"

/// Alice's part of the network in one stub: DNS, the DID directory, the PDS, and its
/// authorization server.
private actor Atmosphere {
    struct Answer {
        var status = 200
        var body = "{}"
        var headers: [String: String] = [:]
    }

    private(set) var requests: [URLRequest] = []
    /// Fixed answers, by URL without its query.
    private var fixed: [String: Answer] = [:]
    /// Answers used once each, in order, before the fixed one.
    private var queued: [String: [Answer]] = [:]
    private var offline: Set<String> = []

    init() {
        fixed["https://cloudflare-dns.com/dns-query"] = Answer(
            body: #"{"Status":0,"Answer":[{"type":16,"data":"\"did=\#(aliceDID)\""}]}"#)
        fixed["https://plc.directory/\(aliceDID)"] = Answer(body: Self.document())
        fixed["https://pds.example.com/.well-known/oauth-protected-resource"] = Answer(
            body: #"{"authorization_servers":["https://auth.example.com"]}"#)
        fixed["https://auth.example.com/.well-known/oauth-authorization-server"] = Answer(body: Self.serverMetadata())
        fixed["https://auth.example.com/par"] = Answer(
            status: 201, body: #"{"request_uri":"urn:request:1","expires_in":299}"#)
        fixed["https://auth.example.com/token"] = Answer(body: Self.tokens("1"))
    }

    static func document(
        did: String = aliceDID, handle: String = "alice.example.com", pds: String = "https://pds.example.com"
    ) -> String {
        ##"{"id":"\##(did)","alsoKnownAs":["at://\##(handle)"],"service":[{"id":"#atproto_pds","##
            + #""type":"AtprotoPersonalDataServer","serviceEndpoint":"\#(pds)"}]}"#
    }

    static func serverMetadata(issuer: String = "https://auth.example.com", changing: [String: Any] = [:]) -> String {
        var fields: [String: Any] = [
            "issuer": issuer,
            "pushed_authorization_request_endpoint": "https://auth.example.com/par",
            "authorization_endpoint": "https://auth.example.com/authorize",
            "token_endpoint": "https://auth.example.com/token",
            "revocation_endpoint": "https://auth.example.com/revoke",
            "require_pushed_authorization_requests": true,
            "client_id_metadata_document_supported": true,
            "authorization_response_iss_parameter_supported": true,
            "code_challenge_methods_supported": ["S256"],
            "dpop_signing_alg_values_supported": ["ES256", "ES256K"],
            "scopes_supported": ["atproto"],
        ]
        for (key, value) in changing { fields[key] = value }
        let data = (try? JSONSerialization.data(withJSONObject: fields)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func tokens(_ number: String, sub: String = aliceDID, scope: String = "atproto blob:image/*") -> String {
        #"{"access_token":"access-\#(number)","refresh_token":"refresh-\#(number)","token_type":"DPoP","#
            + #""expires_in":3600,"sub":"\#(sub)","scope":"\#(scope)"}"#
    }

    func set(_ url: String, status: Int = 200, body: String, headers: [String: String] = [:]) {
        fixed[url] = Answer(status: status, body: body, headers: headers)
    }

    func queue(_ url: String, _ answers: Answer...) { queued[url, default: []] += answers }
    func disconnect(_ host: String) { offline.insert(host) }

    func respond(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        // Lets a second caller in, so a test can overlap two refreshes.
        await Task.yield()
        let url = try #require(request.url)
        if offline.contains(url.host ?? "") { throw URLError(.notConnectedToInternet) }
        var bare = try #require(URLComponents(url: url, resolvingAgainstBaseURL: true))
        bare.query = nil
        let key = try #require(bare.string)
        var answer = fixed[key] ?? Answer(status: 404, body: "")
        if let next = queued[key]?.first {
            answer = next
            queued[key]?.removeFirst()
        }
        let response = try #require(HTTPURLResponse(
            url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers))
        return (Data(answer.body.utf8), response)
    }

    func count(_ lastPathComponent: String) -> Int {
        requests.count { $0.url?.lastPathComponent == lastPathComponent }
    }

    func requests(to lastPathComponent: String) -> [URLRequest] {
        requests.filter { $0.url?.lastPathComponent == lastPathComponent }
    }
}

private func error<T>(_ work: () async throws -> T) async -> ATProtoOAuthError? {
    do {
        _ = try await work()
        return nil
    } catch {
        return error as? ATProtoOAuthError
    }
}

@Suite("Finding a Bluesky account")
struct ATProtoIdentityResolverTests {
    private let network = Atmosphere()
    private var resolver: ATProtoIdentityResolver {
        ATProtoIdentityResolver(transport: { [network] in try await network.respond($0) })
    }
    private let wellKnown = "https://alice.example.com/.well-known/atproto-did"
    private let dns = "https://cloudflare-dns.com/dns-query"

    @Test("a typed or pasted account name is cleaned up", arguments: [
        ("alice.example.com", "alice.example.com"),
        ("  @Alice.Example.com \n", "alice.example.com"),
        ("\u{202A}@alice.example.com\u{202C}", "alice.example.com"),
        ("https://bsky.app/profile/alice.example.com/post/3k", "alice.example.com"),
        ("at://alice.example.com", "alice.example.com"),
        (aliceDID, aliceDID),
        ("did:web:example.com", "did:web:example.com"),
    ])
    func normalizes(typed: String, expected: String) {
        #expect(ATProtoIdentityResolver.normalizedIdentifier(typed) == expected)
    }

    @Test("anything else isn't an account name", arguments: [
        "", "alice", "alice@example.com", "alice example.com", "127.0.0.1", "alice.local", "alice.localhost",
        "-alice.example.com", "alice..com", "alice.example.com.", "did:plc:short", "did:key:z6Mk",
        "did:web:example.com:user", "did:web:localhost%3A2583", "https://example.com/",
    ])
    func rejects(typed: String) {
        #expect(ATProtoIdentityResolver.normalizedIdentifier(typed) == nil)
    }

    @Test("a handle resolves through DNS to the account and its server")
    func resolvesThroughDNS() async throws {
        let identity = try await resolver.resolve("alice.example.com")
        #expect(identity.did == aliceDID)
        #expect(identity.handle == "alice.example.com")
        #expect(identity.pdsURL.absoluteString == "https://pds.example.com")
        #expect(await network.count("atproto-did") == 0)
        let query = await network.requests.first?.url?.query
        #expect(query?.contains("name=_atproto.alice.example.com") == true)
    }

    @Test("without a DNS record, the handle's own web server answers")
    func resolvesThroughWellKnown() async throws {
        await network.set(dns, body: #"{"Status":3}"#)
        await network.set(wellKnown, body: aliceDID + "\n")
        #expect(try await resolver.resolve("alice.example.com").did == aliceDID)
    }

    @Test("a did:web account's document is on its own domain")
    func resolvesDIDWeb() async throws {
        await network.set(
            "https://example.com/.well-known/did.json", body: Atmosphere.document(did: "did:web:example.com"))
        let identity = try await resolver.resolve("did:web:example.com")
        #expect(identity.did == "did:web:example.com")
        // The handle's DNS record names Alice's account, not this one.
        #expect(identity.handle == nil)
    }

    @Test("a handle that points to an account with another handle is refused")
    func refusesUnclaimedHandle() async {
        await network.set("https://plc.directory/\(aliceDID)", body: Atmosphere.document(handle: "real.example.com"))
        let error = await error { try await resolver.resolve("alice.example.com") }
        guard case .identityResolutionFailed = error else {
            Issue.record("got \(String(describing: error))")
            return
        }
    }

    @Test("two accounts in one handle's DNS records is no answer")
    func refusesConflictingRecords() async {
        await network.set(dns, body: #"{"Status":0,"Answer":[{"type":16,"data":"\"did=\#(aliceDID)\""},"#
            + #"{"type":16,"data":"\"did=\#(otherDID)\""}]}"#)
        await network.set(wellKnown, body: aliceDID)
        let error = await error { try await resolver.resolve("alice.example.com") }
        guard case .identityResolutionFailed = error else {
            Issue.record("got \(String(describing: error))")
            return
        }
    }

    @Test("a site that answers every address with a page has no account")
    func ignoresPages() async {
        await network.set(dns, body: #"{"Status":3}"#)
        await network.set(wellKnown, body: "<!doctype html>")
        let error = await error { try await resolver.resolve("alice.example.com") }
        #expect(error == .identityResolutionFailed("no account found for alice.example.com"))
    }

    @Test("no connection is told apart from no account")
    func offline() async {
        for host in ["cloudflare-dns.com", "alice.example.com"] { await network.disconnect(host) }
        let error = await error { try await resolver.resolve("alice.example.com") }
        guard case .network = error else {
            Issue.record("got \(String(describing: error))")
            return
        }
    }

    @Test("a server address that isn't a public HTTPS origin is refused", arguments: [
        "http://pds.example.com", "https://localhost:2583", "https://127.0.0.1", "https://[::1]",
        "https://user:pw@pds.example.com", "https://pds.example.com/path", "https://pds.example.com?x=1", "file:///etc",
    ])
    func refusesUnsafeServers(pds: String) async {
        await network.set("https://plc.directory/\(aliceDID)", body: Atmosphere.document(pds: pds))
        let error = await error { try await resolver.resolve(aliceDID) }
        guard case .identityResolutionFailed = error else {
            Issue.record("got \(String(describing: error))")
            return
        }
    }

    @Test("a document about another account is refused")
    func refusesWrongDocument() async {
        await network.set("https://plc.directory/\(aliceDID)", body: Atmosphere.document(did: otherDID))
        let error = await error { try await resolver.resolve(aliceDID) }
        guard case .identityResolutionFailed = error else {
            Issue.record("got \(String(describing: error))")
            return
        }
    }
}

@Suite("Finding the authorization server")
struct ATProtoAuthServerMetadataTests {
    private let network = Atmosphere()
    private let resource = "https://pds.example.com/.well-known/oauth-protected-resource"
    private let server = "https://auth.example.com/.well-known/oauth-authorization-server"

    private func discover() async throws -> ATProtoAuthServerMetadata {
        let pdsURL = try #require(URL(string: "https://pds.example.com"))
        return try await ATProtoAuthServerMetadata.discover(
            pdsURL: pdsURL, transport: { [network] in try await network.respond($0) })
    }

    private func expectUnsupported(_ comment: Comment) async {
        let error = await error { try await discover() }
        guard case .oauthUnsupported = error else {
            Issue.record("got \(String(describing: error)): \(comment)")
            return
        }
    }

    @Test("the PDS names its server, and the server lists its endpoints")
    func discovers() async throws {
        let metadata = try await discover()
        #expect(metadata.issuer == "https://auth.example.com")
        #expect(metadata.parEndpoint.absoluteString == "https://auth.example.com/par")
        #expect(metadata.authorizationEndpoint.absoluteString == "https://auth.example.com/authorize")
        #expect(metadata.tokenEndpoint.absoluteString == "https://auth.example.com/token")
        #expect(metadata.revocationEndpoint?.absoluteString == "https://auth.example.com/revoke")
    }

    @Test("a PDS without OAuth is unsupported, and one that is down isn't")
    func unsupportedPDS() async {
        await network.set(resource, status: 404, body: "")
        await expectUnsupported("no document")
        await network.set(resource, status: 302, body: "", headers: ["Location": "https://elsewhere.example.com"])
        await expectUnsupported("a redirect")
        await network.set(resource, body: #"{"authorization_servers":[]}"#)
        await expectUnsupported("no server")
        await network.set(resource, body: #"{"authorization_servers":["https://a.example.com","https://b.example.com"]}"#)
        await expectUnsupported("two servers")
        await network.set(resource, body: #"{"authorization_servers":["https://127.0.0.1"]}"#)
        await expectUnsupported("a private address")
        await network.set(resource, status: 503, body: "")
        let error = await error { try await discover() }
        guard case .network = error else {
            Issue.record("got \(String(describing: error))")
            return
        }
    }

    @Test("a server that calls itself something else is refused")
    func issuerMustMatch() async {
        await network.set(server, body: Atmosphere.serverMetadata(issuer: "https://evil.example.com"))
        await expectUnsupported("another issuer")
    }

    @Test("a server that lacks something the sign-in relies on is refused", arguments: [
        "require_pushed_authorization_requests", "client_id_metadata_document_supported",
        "authorization_response_iss_parameter_supported",
    ])
    func requiresFeature(name: String) async {
        await network.set(server, body: Atmosphere.serverMetadata(changing: [name: false]))
        await expectUnsupported("\(name)")
    }

    @Test("an endpoint that isn't HTTPS on a public host is refused")
    func requiresSafeEndpoints() async {
        await network.set(server, body: Atmosphere.serverMetadata(changing: ["token_endpoint": "http://auth.example.com/token"]))
        await expectUnsupported("plain HTTP")
        await network.set(server, body: Atmosphere.serverMetadata(changing: ["token_endpoint": "https://10.0.0.1/token"]))
        await expectUnsupported("a private address")
    }
}

@Suite("Choosing the Bluesky credential")
struct BlueskyCredentialResolutionTests {
    private func session(ended: Bool = false) throws -> ATProtoOAuthSession {
        ATProtoOAuthSession(
            did: aliceDID, handle: "alice.example.com", pdsURL: try #require(URL(string: "https://pds.example.com")),
            issuer: "https://auth.example.com", tokenEndpoint: try #require(URL(string: "https://auth.example.com/token")),
            revocationEndpoint: nil,
            tokens: ended ? nil : .init(
                accessToken: "secret-access", refreshToken: "secret-refresh", expiresAt: nil, dpopKey: Data([1])))
    }

    @Test("a sign-in wins over an app password, also after the server ended it; without one the app password counts")
    func signInWins() throws {
        let store = InMemorySecretStore()
        try store.write("app-password", account: SecretAccounts.blueskyAppPassword(siteID: "a"))
        let provider = POSSECredentialResolver.provider(
            secretStore: store, environment: ["ANGLESITE_BLUESKY_IDENTIFIER": "alice.example.com"])
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)")

        #expect(provider("a", config).bluesky?.authentication == .appPassword("app-password"))
        for ended in [false, true] {
            try store.writeATProtoOAuthSession(session(ended: ended), siteID: "a")
            let bluesky = try #require(provider("a", config).bluesky)
            #expect(bluesky.identifier == aliceDID)
            #expect(bluesky.pdsURL.absoluteString == "https://pds.example.com")
            guard case .oauth = bluesky.authentication else {
                Issue.record("used the app password, ended: \(ended)")
                return
            }
        }
        // Another site's sign-in is never used.
        #expect(provider("b", config).bluesky == nil)
    }

    /// A Keychain that refuses to read the sign-in and nothing else.
    private struct LockedSignIn: SecretStore {
        struct Refused: Error {}
        let base = InMemorySecretStore()
        func read(account: String) throws -> String? {
            if account == SecretAccounts.atprotoOAuthSession(siteID: "a") { throw Refused() }
            return try base.read(account: account)
        }
        func write(_ value: String, account: String) throws { try base.write(value, account: account) }
        func delete(account: String) throws { try base.delete(account: account) }
    }

    @Test("a sign-in that can't be read leaves Bluesky out; it doesn't fall back to the app password")
    func unreadableSignInDoesNotFallBack() async throws {
        let damaged = InMemorySecretStore()
        try damaged.write(#"{"tokens":"secret-access"}"#, account: SecretAccounts.atprotoOAuthSession(siteID: "a"))
        let stores: [(any SecretStore, needsSignIn: Bool)] = [(damaged, true), (LockedSignIn(), false)]
        for (store, needsSignIn) in stores {
            try store.write("app-password", account: SecretAccounts.blueskyAppPassword(siteID: "a"))
            let provider = POSSECredentialResolver.provider(
                secretStore: store, environment: ["ANGLESITE_BLUESKY_IDENTIFIER": "alice.example.com"])
            let bluesky = try #require(provider("a", FileManager.default.temporaryDirectory).bluesky)
            do {
                _ = try await AtprotoPutRecordClient.createSession(credentials: bluesky, transport: { _ in
                    Issue.record("sent a request")
                    throw CancellationError()
                })
                Issue.record("opened a session")
            } catch ATProtoOAuthError.storedSignInUnreadable(let reason) {
                #expect(!reason.contains("secret"))
            }
            #expect(store.needsBlueskySignIn(siteID: "a") == needsSignIn)
        }
    }

    @Test("signing in again is needed only once the server ended the sign-in")
    func needsSignIn() throws {
        let store = InMemorySecretStore()
        #expect(!store.needsBlueskySignIn(siteID: "a"))
        try store.writeATProtoOAuthSession(session(), siteID: "a")
        #expect(!store.needsBlueskySignIn(siteID: "a"))
        try store.writeATProtoOAuthSession(session(ended: true), siteID: "a")
        #expect(store.needsBlueskySignIn(siteID: "a"))
    }

    @Test("a session's description never holds its tokens")
    func descriptionIsSafe() throws {
        let session = try session()
        #expect(!"\(session) \(String(reflecting: session))".contains("secret"))
    }

    @Test("a nonce challenge counts from the body or from WWW-Authenticate, and only with a nonce")
    func nonceChallenge() throws {
        let url = try #require(URL(string: "https://pds.example.com"))
        func nonce(_ status: Int, body: String = "", _ headers: [String: String]) throws -> String? {
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: headers))
            return DPoPNonceChallenge.nonce(in: Data(body.utf8), response: response)
        }
        let challenge = #"DPoP algs="ES256", error="use_dpop_nonce", error_description="...""#
        #expect(try nonce(401, ["DPoP-Nonce": "n", "WWW-Authenticate": challenge]) == "n")
        #expect(try nonce(400, body: #"{"error":"use_dpop_nonce"}"#, ["DPoP-Nonce": "n"]) == "n")
        #expect(try nonce(401, ["WWW-Authenticate": challenge]) == nil)
        #expect(try nonce(401, ["DPoP-Nonce": "n", "WWW-Authenticate": #"DPoP error="invalid_token""#]) == nil)
        #expect(try nonce(200, ["DPoP-Nonce": "n", "WWW-Authenticate": challenge]) == nil)
    }
}

#if canImport(CryptoKit)
/// The claims of `request`'s DPoP proof.
private func proofClaims(_ request: URLRequest) throws -> [String: Any] {
    let proof = try #require(request.value(forHTTPHeaderField: "DPoP"))
    let parts = proof.split(separator: ".")
    #expect(parts.count == 3)
    var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while payload.count % 4 != 0 { payload += "=" }
    let data = try #require(Data(base64Encoded: payload))
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func form(_ request: URLRequest) -> [String: String] {
    var components = URLComponents()
    components.percentEncodedQuery = request.httpBody.map { String(decoding: $0, as: UTF8.self) }
    return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
}

private let startTime = Date(timeIntervalSince1970: 1_798_000_000)

@Suite("Signing in to Bluesky")
struct ATProtoOAuthSignInTests {
    private let network = Atmosphere()

    private func signIn(_ identifier: String = "alice.example.com", callback: String? = nil) async throws -> ATProtoOAuthSession {
        let transport: ATProtoOAuthClient.Transport = { [network] in try await network.respond($0) }
        let flow = ATProtoOAuthSignIn(
            resolver: ATProtoIdentityResolver(transport: transport), client: ATProtoOAuthClient(transport: transport),
            metadataTransport: transport, now: { startTime },
            present: { [network] authorizeURL in
                #expect(authorizeURL.host == "auth.example.com")
                #expect(authorizeURL.query?.contains("request_uri=urn:request:1") == true)
                let par = try #require(await network.requests(to: "par").last)
                let state = try #require(form(par)["state"])
                let query = callback ?? "code=code-1&iss=https%3A%2F%2Fauth.example.com"
                return try #require(URL(string: "https://auth.anglesite.dwk.io/atproto-callback?\(query)&state=\(state)"))
            })
        return try await flow.run(identifier: identifier)
    }

    @Test("a handle becomes a session with the account, its server, and its tokens")
    func signsIn() async throws {
        let session = try await signIn()
        #expect(session.did == aliceDID)
        #expect(session.displayName == "alice.example.com")
        #expect(session.pdsURL.absoluteString == "https://pds.example.com")
        let tokens = try #require(session.tokens)
        #expect(tokens.accessToken == "access-1")
        #expect(tokens.refreshToken == "refresh-1")
        #expect(tokens.expiresAt == startTime.addingTimeInterval(3600))
        #expect(DPoPKeyPair(persistedRepresentation: tokens.dpopKey) != nil)

        let par = form(try #require(await network.requests(to: "par").first))
        #expect(par["login_hint"] == "alice.example.com")
        #expect(par["scope"] == ATProtoOAuthScope.requested)
        #expect(form(try #require(await network.requests(to: "token").first))["code"] == "code-1")
    }

    @Test("signing in to another account than the one asked for is refused, and that sign-in is ended")
    func refusesOtherAccount() async {
        await network.set("https://auth.example.com/token", body: Atmosphere.tokens("1", sub: otherDID))
        #expect(await error { try await signIn() } == .accountMismatch)
        let revocations = await network.requests(to: "revoke")
        #expect(revocations.map { form($0)["token"] } == ["refresh-1"])
    }

    @Test("a token without the atproto scope is refused")
    func refusesMissingScope() async {
        await network.set("https://auth.example.com/token", body: Atmosphere.tokens("1", scope: "email"))
        guard case .tokenExchangeFailed = await error({ try await signIn() }) else {
            Issue.record("accepted a token without the atproto scope")
            return
        }
    }

    @Test("an answer from another server never reaches the token endpoint")
    func refusesOtherIssuer() async {
        #expect(await error { try await signIn(callback: "code=c&iss=https%3A%2F%2Fevil.example.com") } == .issuerMismatch)
        #expect(await network.count("token") == 0)
    }
}

@Suite("Publishing with a Bluesky sign-in")
struct ATProtoOAuthPublishTests {
    private let network = Atmosphere()
    private let store = InMemorySecretStore()
    private let siteID = "site-1"
    private let putRecord = "https://pds.example.com/xrpc/com.atproto.repo.putRecord"
    private let token = "https://auth.example.com/token"

    private func makeSessions(now: Date = startTime) -> ATProtoOAuthSessions {
        ATProtoOAuthSessions(
            client: ATProtoOAuthClient(transport: { [network] in try await network.respond($0) }), now: { now })
    }

    private func storeSession(expiresAt: Date = startTime.addingTimeInterval(3600)) throws {
        try store.writeATProtoOAuthSession(ATProtoOAuthSession(
            did: aliceDID, handle: "alice.example.com", pdsURL: try #require(URL(string: "https://pds.example.com")),
            issuer: "https://auth.example.com", tokenEndpoint: try #require(URL(string: token)),
            revocationEndpoint: URL(string: "https://auth.example.com/revoke"),
            tokens: .init(
                accessToken: "access-0", refreshToken: "refresh-0", expiresAt: expiresAt,
                dpopKey: DPoPKeyPair().persistedRepresentation)), siteID: siteID)
    }

    private func credentials(_ sessions: ATProtoOAuthSessions) throws -> POSSECredentials.Bluesky {
        let provider = POSSECredentialResolver.provider(
            secretStore: store, environment: [:], blueskySessions: sessions)
        return try #require(provider(siteID, FileManager.default.temporaryDirectory).bluesky)
    }

    private struct Record: Encodable { let name = "x" }

    private func put(_ sessions: ATProtoOAuthSessions, times: Int = 1) async throws {
        let transport: POSSEHTTPTransport = { [network] in try await network.respond($0) }
        let bluesky = try credentials(sessions)
        let session = try await AtprotoPutRecordClient.createSession(credentials: bluesky, transport: transport)
        for number in 0..<times {
            _ = try await AtprotoPutRecordClient.putRecord(
                collection: "site.standard.document", rkey: "r\(number)", record: Record(), pdsURL: bluesky.pdsURL,
                session: session, transport: transport)
        }
    }

    private func acceptRecords() async {
        await network.set(putRecord, body: #"{"uri":"at://\#(aliceDID)/c/r","cid":"bafy"}"#)
    }

    @Test("each request carries the token and a proof bound to it, with no app password login")
    func signsRequests() async throws {
        try storeSession()
        await acceptRecords()
        try await put(makeSessions(), times: 2)
        let sent = await network.requests(to: "com.atproto.repo.putRecord")
        #expect(sent.count == 2)
        #expect(await network.count("com.atproto.server.createSession") == 0)
        var ids: Set<String> = []
        for request in sent {
            #expect(request.value(forHTTPHeaderField: "Authorization") == "DPoP access-0")
            let claims = try proofClaims(request)
            #expect(claims["htm"] as? String == "POST")
            #expect(claims["htu"] as? String == putRecord)
            // SHA-256 of "access-0", base64url.
            #expect((claims["ath"] as? String)?.count == 43)
            ids.insert(try #require(claims["jti"] as? String))
        }
        #expect(ids.count == 2)
    }

    @Test("a lookup's proof leaves the query out of its address")
    func proofDropsQuery() async throws {
        try storeSession()
        let bluesky = try credentials(makeSessions())
        let transport: POSSEHTTPTransport = { [network] in try await network.respond($0) }
        let session = try await AtprotoPutRecordClient.createSession(credentials: bluesky, transport: transport)
        let found = try await AtprotoPutRecordClient.getRecord(
            collection: "app.bsky.feed.post", repo: aliceDID, rkey: "r", pdsURL: bluesky.pdsURL, session: session,
            transport: transport)
        #expect(found == nil)
        let request = try #require(await network.requests(to: "com.atproto.repo.getRecord").first)
        #expect(try proofClaims(request)["htu"] as? String == "https://pds.example.com/xrpc/com.atproto.repo.getRecord")
    }

    @Test("the server's nonce challenge is answered once, and later requests start with the nonce")
    func answersNonceChallenge() async throws {
        try storeSession()
        await acceptRecords()
        await network.queue(putRecord, .init(status: 401, body: "{}", headers: [
            "DPoP-Nonce": "nonce-1", "WWW-Authenticate": #"DPoP error="use_dpop_nonce""#,
        ]))
        try await put(makeSessions(), times: 2)
        let nonces = try await network.requests(to: "com.atproto.repo.putRecord").map {
            try proofClaims($0)["nonce"] as? String
        }
        #expect(nonces == [nil, "nonce-1", "nonce-1"])
        #expect(await network.count("token") == 0)
    }

    @Test("a token about to expire is refreshed first, and the new refresh token replaces the old one")
    func refreshesBeforeExpiry() async throws {
        try storeSession(expiresAt: startTime.addingTimeInterval(30))
        await acceptRecords()
        try await put(makeSessions())
        #expect(await network.count("token") == 1)
        let request = try #require(await network.requests(to: "com.atproto.repo.putRecord").first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "DPoP access-1")
        #expect(try store.readATProtoOAuthSession(siteID: siteID)?.tokens?.refreshToken == "refresh-1")
    }

    @Test("a refused token is refreshed once and the request sent again")
    func refreshesRefusedToken() async throws {
        try storeSession()
        await acceptRecords()
        await network.queue(putRecord, .init(status: 401, body: #"{"error":"InvalidToken"}"#))
        try await put(makeSessions())
        let sent = await network.requests(to: "com.atproto.repo.putRecord")
        #expect(sent.map { $0.value(forHTTPHeaderField: "Authorization") } == ["DPoP access-0", "DPoP access-1"])
    }

    @Test("a server that keeps refusing gets a bounded number of requests")
    func givesUp() async throws {
        try storeSession()
        await network.set(putRecord, status: 401, body: "{}")
        await #expect(throws: POSSEClientError.rejected(platform: "Bluesky", status: 401)) {
            try await put(makeSessions())
        }
        #expect(await network.count("com.atproto.repo.putRecord") == 2)
        #expect(await network.count("token") == 1)
    }

    @Test("overlapping passes share one refresh, so the refresh token is used once")
    func sharesOneRefresh() async throws {
        try storeSession(expiresAt: startTime)
        let sessions = makeSessions()
        let tokens = try await withThrowingTaskGroup(of: String?.self) { group in
            for _ in 0..<8 {
                group.addTask { [siteID, store] in
                    try await sessions.validSession(siteID: siteID, in: store).tokens?.accessToken
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(tokens == Array(repeating: "access-1", count: 8))
        #expect(await network.count("token") == 1)
    }

    @Test("a refused refresh token ends the sign-in but keeps the account's name")
    func endsSession() async throws {
        try storeSession(expiresAt: startTime)
        await network.set(token, status: 400, body: #"{"error":"invalid_grant"}"#)
        await #expect(throws: ATProtoOAuthError.sessionExpired) { try await put(makeSessions()) }
        let stored = try #require(try store.readATProtoOAuthSession(siteID: siteID))
        #expect(stored.needsSignIn)
        #expect(stored.displayName == "alice.example.com")
        // The next pass doesn't ask the server again.
        await #expect(throws: ATProtoOAuthError.sessionExpired) { try await put(makeSessions()) }
        #expect(await network.count("token") == 1)
    }

    @Test("a refresh without a connection leaves the sign-in as it was")
    func survivesOffline() async throws {
        try storeSession(expiresAt: startTime)
        await network.disconnect("auth.example.com")
        let error = await error { try await put(makeSessions()) }
        guard case .network = error else {
            Issue.record("got \(String(describing: error))")
            return
        }
        #expect(try store.readATProtoOAuthSession(siteID: siteID)?.tokens?.refreshToken == "refresh-0")
    }

    @Test("a sign-in that is removed while it refreshes stays removed")
    func refreshDoesNotUndoRemoval() async throws {
        try storeSession(expiresAt: startTime)
        let store = store
        let siteID = siteID
        let network = network
        let sessions = ATProtoOAuthSessions(
            client: ATProtoOAuthClient(transport: { request in
                try store.clearATProtoOAuthSession(siteID: siteID)
                return try await network.respond(request)
            }), now: { startTime })
        await #expect(throws: ATProtoOAuthError.sessionExpired) {
            try await sessions.validSession(siteID: siteID, in: store)
        }
        #expect(try store.readATProtoOAuthSession(siteID: siteID) == nil)
    }

    @Test("disconnecting forgets the sign-in, also when the server can't be told")
    func disconnects() async throws {
        try storeSession()
        try await makeSessions().remove(siteID: siteID, from: store)?.value
        #expect(try store.readATProtoOAuthSession(siteID: siteID) == nil)
        #expect(await network.requests(to: "revoke").map { form($0)["token"] } == ["refresh-0"])

        try storeSession()
        await network.disconnect("auth.example.com")
        try await makeSessions().remove(siteID: siteID, from: store)?.value
        #expect(try store.readATProtoOAuthSession(siteID: siteID) == nil)
    }

    @Test("the token never goes to another server than the account's")
    func tokenStaysHome() async throws {
        try storeSession()
        let bluesky = try credentials(makeSessions())
        let transport: POSSEHTTPTransport = { [network] in try await network.respond($0) }
        let session = try await AtprotoPutRecordClient.createSession(credentials: bluesky, transport: transport)
        for elsewhere in ["https://evil.example.com", "http://pds.example.com", "https://pds.example.com:8443"] {
            let url = try #require(URL(string: elsewhere))
            await #expect(throws: POSSEClientError.invalidEndpoint) {
                try await AtprotoPutRecordClient.deleteRecord(
                    collection: "c", rkey: "r", pdsURL: url, session: session, transport: transport)
            }
        }
        #expect(await network.count("com.atproto.repo.deleteRecord") == 0)
    }

    @Test("a cross-post links to the account by its permanent ID")
    func crossPostURL() async throws {
        try storeSession()
        await network.set(
            "https://pds.example.com/xrpc/com.atproto.repo.createRecord",
            body: #"{"uri":"at://\#(aliceDID)/app.bsky.feed.post/r1","cid":"bafy"}"#)
        let canonical = try #require(URL(string: "https://site.example.com/notes/hello/"))
        let url = try await BlueskyPOSSEClient.post(
            POSSEPost(title: "Hello", summary: "Summary", canonicalURL: canonical),
            credentials: try credentials(makeSessions()), recordKey: "r1", now: startTime,
            transport: { [network] in try await network.respond($0) })
        #expect(url.absoluteString == "https://bsky.app/profile/\(aliceDID)/post/r1")
        // The reply and like import reads the account back out of this address.
        #expect(BlueskyBackfeedSync.atURI(from: url)?.uri == "at://\(aliceDID)/app.bsky.feed.post/r1")
    }
}
#endif
