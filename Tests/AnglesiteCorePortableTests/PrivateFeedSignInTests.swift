import Foundation
// URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin platforms.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore

/// ``PrivateFeedSignIn`` against a fixture authorization server (#1571, slice 2) that behaves like
/// the template Worker's `/contacts/*` endpoints: single-use codes, PKCE, `iss` in the callback,
/// and a feed that opens only for the token it issued. No network and no browser.
@Suite struct PrivateFeedSignInTests {
    private let feedURL = URL(string: "https://friend.example/contacts/feed")!
    private let siteURL = URL(string: "https://me.example")!
    private let secretStore = InMemorySecretStore()

    private func signIn(_ friend: FriendSite, siteID: String = "site-1", feedURL: URL? = nil) async throws {
        let signIn = PrivateFeedSignIn(
            secretStore: secretStore,
            transport: { try friend.respond(to: $0) },
            present: { try friend.approve($0) }
        )
        try await signIn.signIn(feedURL: feedURL ?? self.feedURL, siteID: siteID, siteURL: siteURL)
    }

    private func storedToken(siteID: String = "site-1") throws -> String? {
        try secretStore.readMicrosubFeedAutoAuthToken(siteID: siteID, feedURL: feedURL.absoluteString)
    }

    /// Runs a sign-in that must fail with `expected`, and checks that nothing was stored.
    private func expectFailure<E: Error & Equatable>(
        _ expected: E, sourceLocation: SourceLocation = #_sourceLocation, _ configure: (inout FriendSite.Behavior) -> Void
    ) async throws -> FriendSite {
        var behavior = FriendSite.Behavior()
        configure(&behavior)
        let friend = FriendSite(behavior)
        await #expect(throws: expected, sourceLocation: sourceLocation) { try await signIn(friend) }
        #expect(try storedToken() == nil, sourceLocation: sourceLocation)
        return friend
    }

    // MARK: The whole flow

    @Test("signs in from the feed's refusal and stores the token for that site and feed only")
    func storesToken() async throws {
        let friend = FriendSite()
        try await signIn(friend)
        #expect(try storedToken() == "friend-token")
        #expect(try storedToken(siteID: "site-2") == nil)

        let authorize = try #require(friend.authorizeQuery)
        #expect(authorize["scope"] == "read")
        #expect(authorize["me"] == "https://me.example")
        #expect(authorize["code_challenge_method"] == "S256")
        // The callback comes back through the reader's own site, whichever friend it is.
        #expect(authorize["client_id"] == "https://me.example/indieauth/app")
        #expect(authorize["redirect_uri"] == "https://me.example/indieauth/app-callback")
        #expect(friend.tokenRequestHadDPoP == false)
        // Unauthenticated first, then once with the token.
        #expect(friend.feedAuthorizations == [nil, "Bearer friend-token"])
    }

    @Test("every attempt has its own state and PKCE challenge")
    func freshPerAttempt() async throws {
        let first = FriendSite(), second = FriendSite()
        try await signIn(first)
        try await signIn(second)
        #expect(first.authorizeQuery?["state"] != second.authorizeQuery?["state"])
        #expect(first.authorizeQuery?["code_challenge"] != second.authorizeQuery?["code_challenge"])
    }

    @Test("a sign-in named only in the refusal page's HTML works too")
    func discoversFromHTML() async throws {
        var behavior = FriendSite.Behavior()
        behavior.linkHeader = nil
        behavior.feedBody = #"<html><head><link rel="indieauth-metadata" href="/contacts/oauth-authorization-server"></head></html>"#
        try await signIn(FriendSite(behavior))
        #expect(try storedToken() == "friend-token")
    }

    @Test("a feed that shows public posts and challenges for more is signed in to")
    func partlyPublicFeed() async throws {
        var behavior = FriendSite.Behavior()
        behavior.refusalStatus = 200
        behavior.challenge = #"Bearer scope="read""#
        try await signIn(FriendSite(behavior))
        #expect(try storedToken() == "friend-token")
    }

    @Test("a partly public feed that ignores the token is not taken for signed in")
    func partlyPublicFeedIgnoresToken() async throws {
        _ = try await expectFailure(PrivateFeedSignInError.stillRefused(status: 200)) {
            $0.refusalStatus = 200
            $0.acceptsToken = false
        }
    }

    @Test("a feed that redirects to another site only once it has the token is not signed in to")
    func redirectedWithToken() async throws {
        let other = URL(string: "https://other.example/contacts/feed")!
        _ = try await expectFailure(PrivateFeedSignInError.feedMoved(to: other)) { $0.authorizedFinalURL = other }
    }

    @Test("a code with reserved characters reaches the token endpoint unchanged")
    func reservedCharactersInCode() async throws {
        var behavior = FriendSite.Behavior()
        behavior.code = "ab+cd/ef=&g h"
        try await signIn(FriendSite(behavior))
        #expect(try storedToken() == "friend-token")
    }

    @Test("a query already on the authorization endpoint is kept")
    func endpointQueryKept() async throws {
        var behavior = FriendSite.Behavior()
        behavior.metadataOverrides["authorization_endpoint"] = "https://friend.example/?rest_route=/indieauth/1.0/auth"
        let friend = FriendSite(behavior)
        try await signIn(friend)
        #expect(friend.authorizeQuery?["rest_route"] == "/indieauth/1.0/auth")
        #expect(friend.authorizeQuery?["response_type"] == "code")
    }

    @Test("a refused exchange reports the status, not the server's body, which could echo the code")
    func exchangeErrorHasNoBody() async throws {
        _ = try await expectFailure(SiteIndieAuthError.tokenExchangeFailed("HTTP 400")) { $0.refusesCode = true }
    }

    @Test("a failed attempt keeps the token that was already stored")
    func failureKeepsOldToken() async throws {
        try secretStore.writeMicrosubFeedAutoAuthToken("old", siteID: "site-1", feedURL: feedURL.absoluteString)
        var behavior = FriendSite.Behavior()
        behavior.acceptsToken = false
        await #expect(throws: PrivateFeedSignInError.stillRefused(status: 403)) { try await signIn(FriendSite(behavior)) }
        #expect(try storedToken() == "old")
    }

    @Test("a cancelled browser sheet passes through and redeems nothing")
    func cancel() async throws {
        struct Cancelled: Error, Equatable {}
        let friend = try await expectFailure(Cancelled()) { $0.presenterError = Cancelled() }
        #expect(friend.tokenRequests == 0)
    }

    // MARK: Discovery

    @Test("a public feed needs no sign-in, even when its page names one")
    func publicFeed() async throws {
        let friend = try await expectFailure(PrivateFeedSignInError.notPrivate) {
            $0.refusalStatus = 200
            $0.challenge = nil
        }
        #expect(friend.authorizeQuery == nil)
    }

    @Test("a private feed that names no sign-in is not guessed at from the home page")
    func noSignInOffered() async throws {
        let friend = try await expectFailure(PrivateFeedSignInError.signInNotOffered) { $0.linkHeader = nil }
        #expect(friend.requestedPaths == ["/contacts/feed"])
    }

    @Test("a missing feed is reported as unreachable")
    func missingFeed() async throws {
        _ = try await expectFailure(PrivateFeedSignInError.unreachable("HTTP 404")) { $0.refusalStatus = 404 }
    }

    @Test("a feed at a plain http address is refused before any request")
    func insecureFeed() async throws {
        let friend = FriendSite()
        let signIn = PrivateFeedSignIn(
            secretStore: secretStore, transport: { try friend.respond(to: $0) }, present: { try friend.approve($0) })
        await #expect(throws: PrivateFeedSignInError.insecureAddress) {
            try await signIn.signIn(
                feedURL: URL(string: "http://friend.example/contacts/feed")!, siteID: "site-1", siteURL: siteURL)
        }
        #expect(friend.requestedPaths.isEmpty)
    }

    // MARK: The owner's own feed (#2733)

    @Test("the private feed's address is the site's address and the Worker's path", arguments: [
        "https://me.example", "https://me.example/",
    ])
    func ownFeedAddress(site: String) throws {
        let address = PrivateFeedSignIn.feedURL(ofSite: try #require(URL(string: site)))
        #expect(address.absoluteString == "https://me.example/contacts/feed")
    }

    @Test("a site offers its feed when a stranger is refused with a sign-in, and no browser opens")
    func offeredFeed() async {
        let site = FriendSite()
        #expect(await PrivateFeedSignIn.isOffered(at: feedURL, transport: { try site.respond(to: $0) }))
        #expect(site.feedAuthorizations == [nil])
        #expect(site.authorizeQuery == nil)
    }

    @Test("a Worker with no feed, no database or no sign-in for apps doesn't offer it", arguments: [404, 503, 403])
    func feedNotOffered(status: Int) async {
        var behavior = FriendSite.Behavior()
        behavior.refusalStatus = status
        // The Worker before #2634: it refused, but named no sign-in that a reader can use.
        if status == 403 { behavior.linkHeader = nil }
        let site = FriendSite(behavior)
        #expect(await PrivateFeedSignIn.isOffered(at: feedURL, transport: { try site.respond(to: $0) }) == false)
    }

    @Test("a site that can't be reached doesn't offer its feed")
    func unreachableSiteOffersNothing() async {
        let offered = await PrivateFeedSignIn.isOffered(at: feedURL, transport: { _ in throw URLError(.notConnectedToInternet) })
        #expect(offered == false)
    }

    // MARK: A friend's site that isn't honest

    @Test("a feed that redirects to another site is not signed in to")
    func redirectedFeed() async throws {
        let other = URL(string: "https://other.example/contacts/feed")!
        let friend = try await expectFailure(PrivateFeedSignInError.feedMoved(to: other)) { $0.feedFinalURL = other }
        #expect(friend.authorizeQuery == nil)
    }

    @Test("a feed can't name another site's sign-in, whose token it would then receive", arguments: [
        #"<https://other.example/contacts/oauth-authorization-server>; rel="indieauth-metadata""#,
        #"<https://friend.example:8443/contacts/oauth-authorization-server>; rel="indieauth-metadata""#,
        #"<https://friend.example.evil.example/metadata>; rel="indieauth-metadata""#,
    ])
    func foreignMetadata(link: String) async throws {
        let friend = try await expectFailure(PrivateFeedSignInError.untrustedSignIn) { $0.linkHeader = link }
        #expect(friend.requestedPaths == ["/contacts/feed"])
    }

    @Test("metadata can't send the browser or the code to another site")
    func foreignEndpoints() async throws {
        for key in ["authorization_endpoint", "token_endpoint", "issuer"] {
            let friend = try await expectFailure(PrivateFeedSignInError.untrustedSignIn) {
                $0.metadataOverrides[key] = "https://other.example/contacts"
            }
            #expect(friend.authorizeQuery == nil)
        }
        let friend = try await expectFailure(PrivateFeedSignInError.insecureAddress) {
            $0.metadataOverrides["authorization_endpoint"] = "file:///etc/hosts"
        }
        #expect(friend.authorizeQuery == nil)
    }

    @Test("a look-alike host can't claim the issuer of the owner's own site")
    func lookAlikeIssuer() async throws {
        // `https://me.example` is a string prefix of this host's addresses, and is exactly the issuer
        // of the owner's own site, so the callback's `iss` would match after a relay to it.
        let evil = "https://me.example.evil.example"
        var behavior = FriendSite.Behavior()
        behavior.linkHeader = "<\(evil)/contacts/oauth-authorization-server>; rel=\"indieauth-metadata\""
        behavior.metadataOverrides = [
            "issuer": "https://me.example",
            "authorization_endpoint": "\(evil)/contacts/authorize",
            "token_endpoint": "\(evil)/contacts/token",
        ]
        behavior.callbackIssuer = "https://me.example"
        let friend = FriendSite(behavior)
        await #expect(throws: PrivateFeedSignInError.untrustedSignIn) {
            try await signIn(friend, feedURL: URL(string: "\(evil)/contacts/feed")!)
        }
        #expect(friend.authorizeQuery == nil)
    }

    @Test("an issuer on the feed's own site must still contain the metadata's path", arguments: [
        "https://friend.example/cont", "https://friend.example/other", "https://friend.example/contacts?x=1", "",
    ])
    func issuerPath(issuer: String) async throws {
        _ = try await expectFailure(PrivateFeedSignInError.untrustedSignIn) { $0.metadataOverrides["issuer"] = issuer }
    }

    @Test("a bare-origin issuer, with or without its slash, is accepted", arguments: [
        "https://friend.example", "https://friend.example/",
    ])
    func originIssuer(issuer: String) async throws {
        var behavior = FriendSite.Behavior()
        behavior.metadataOverrides["issuer"] = issuer
        behavior.callbackIssuer = issuer
        try await signIn(FriendSite(behavior))
        #expect(try storedToken() == "friend-token")
    }

    @Test("a callback from another server is refused before the code is sent anywhere")
    func wrongIssuer() async throws {
        let relayed = try await expectFailure(SiteIndieAuthError.issuerMismatch) { $0.callbackIssuer = "https://other.example/contacts" }
        #expect(relayed.tokenRequests == 0)
        let missing = try await expectFailure(SiteIndieAuthError.issuerMismatch) { $0.callbackIssuer = nil }
        #expect(missing.tokenRequests == 0)
    }

    @Test("a callback may leave out the issuer when the server never said it sends one")
    func issuerOptional() async throws {
        var behavior = FriendSite.Behavior()
        behavior.callbackIssuer = nil
        behavior.metadataOverrides["authorization_response_iss_parameter_supported"] = false
        try await signIn(FriendSite(behavior))
        #expect(try storedToken() == "friend-token")
    }

    @Test("a callback with the wrong state is refused before the code is sent anywhere")
    func wrongState() async throws {
        let friend = try await expectFailure(SiteIndieAuthError.stateMismatch) { $0.callbackState = "forged" }
        #expect(friend.tokenRequests == 0)
    }

    // MARK: The token

    @Test("a token for another person is not stored")
    func wrongIdentity() async throws {
        _ = try await expectFailure(PrivateFeedSignInError.wrongIdentity) { $0.tokenMe = "https://someone-else.example/" }
    }

    @Test("a token the reader couldn't send is not stored")
    func unusableToken() async throws {
        _ = try await expectFailure(PrivateFeedSignInError.unusableToken) { $0.tokenType = "DPoP" }
        _ = try await expectFailure(PrivateFeedSignInError.unusableToken) { $0.tokenScope = "profile" }
        let injected = try await expectFailure(PrivateFeedSignInError.unusableToken) { $0.token = "abc\r\nX-Injected: 1" }
        #expect(injected.feedAuthorizations == [nil])
    }

    @Test("PKCE S256 matches RFC 7636 Appendix B on every platform")
    func pkceVector() throws {
        #expect(try SiteIndieAuthClient.codeChallenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
            == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }
}

/// A friend's site: gated feed, metadata document, browser approval and token endpoint, with a
/// ``Behavior`` that each test bends in one place.
private final class FriendSite: @unchecked Sendable {
    struct Behavior {
        var refusalStatus = 403
        var challenge: String? = #"Bearer scope="read""#
        var linkHeader: String? = #"<https://friend.example/contacts/oauth-authorization-server>; rel="indieauth-metadata""#
        var feedBody = "<html><body>Sign in required</body></html>"
        var feedFinalURL: URL?
        var metadataOverrides: [String: Any] = [:]
        var presenterError: (any Error)?
        var callbackIssuer: String? = "https://friend.example/contacts"
        var callbackState: String?
        var token = "friend-token"
        var tokenType = "Bearer"
        var tokenScope = "read"
        var tokenMe = "https://me.example/"
        var acceptsToken = true
        var authorizedFinalURL: URL?
        var code = "friend-code"
        var refusesCode = false
    }

    private let behavior: Behavior
    private let lock = NSLock()
    private var _authorizeQuery: [String: String]?
    private var _requestedPaths: [String] = []
    private var _feedAuthorizations: [String?] = []
    private var _tokenRequests = 0
    private var _tokenRequestHadDPoP = false
    private var codeIsUnused = true

    init(_ behavior: Behavior = Behavior()) { self.behavior = behavior }

    var authorizeQuery: [String: String]? { lock.withLock { _authorizeQuery } }
    var requestedPaths: [String] { lock.withLock { _requestedPaths } }
    var feedAuthorizations: [String?] { lock.withLock { _feedAuthorizations } }
    var tokenRequests: Int { lock.withLock { _tokenRequests } }
    var tokenRequestHadDPoP: Bool { lock.withLock { _tokenRequestHadDPoP } }

    /// The browser part: records the authorize request and returns the bridged callback.
    func approve(_ url: URL) throws -> URL {
        if let error = behavior.presenterError { throw error }
        let query = Self.fields(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery)
        lock.withLock { _authorizeQuery = query }
        var callback = URLComponents(string: "io.dwk.anglesite://indieauth-callback")!
        // As a server's own encoder writes it: `+` escaped, so that it isn't read as a space.
        callback.queryItems = [
            URLQueryItem(name: "code", value: behavior.code),
            URLQueryItem(name: "state", value: behavior.callbackState ?? query["state"]),
        ] + (behavior.callbackIssuer.map { [URLQueryItem(name: "iss", value: $0)] } ?? [])
        callback.percentEncodedQuery = callback.percentEncodedQuery?.replacing("+", with: "%2B")
        return callback.url!
    }

    func respond(to request: URLRequest) throws -> (Data, HTTPURLResponse) {
        try lock.withLock {
            let url = try #require(request.url)
            _requestedPaths.append(url.path)
            switch url.path {
            case "/contacts/feed": return feed(request, url)
            case "/contacts/oauth-authorization-server": return try metadata(url)
            case "/contacts/token": return try token(request, url)
            default: return reply(url, 404)
            }
        }
    }

    private func feed(_ request: URLRequest, _ url: URL) -> (Data, HTTPURLResponse) {
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        _feedAuthorizations.append(authorization)
        if behavior.acceptsToken, authorization == "Bearer \(behavior.token)" {
            return reply(behavior.authorizedFinalURL ?? url, 200, "posts")
        }
        var headers: [String: String] = [:]
        headers["WWW-Authenticate"] = behavior.challenge
        headers["Link"] = behavior.linkHeader
        return reply(behavior.feedFinalURL ?? url, behavior.refusalStatus, behavior.feedBody, headers)
    }

    private func metadata(_ url: URL) throws -> (Data, HTTPURLResponse) {
        var document: [String: Any] = [
            "issuer": "https://friend.example/contacts",
            "authorization_endpoint": "https://friend.example/contacts/authorize",
            "token_endpoint": "https://friend.example/contacts/token",
            "authorization_response_iss_parameter_supported": true,
        ]
        document.merge(behavior.metadataOverrides) { $1 }
        return (try JSONSerialization.data(withJSONObject: document), reply(url, 200).1)
    }

    /// Redeems the code once, and only with the verifier behind the challenge in the authorize URL.
    private func token(_ request: URLRequest, _ url: URL) throws -> (Data, HTTPURLResponse) {
        _tokenRequests += 1
        _tokenRequestHadDPoP = request.value(forHTTPHeaderField: "DPoP") != nil
        let form = Self.fields(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        let challenge = try SiteIndieAuthClient.codeChallenge(for: form["code_verifier"] ?? "")
        guard codeIsUnused, request.httpMethod == "POST", form["grant_type"] == "authorization_code",
              form["code"] == behavior.code, !behavior.refusesCode, challenge == _authorizeQuery?["code_challenge"],
              form["client_id"] == _authorizeQuery?["client_id"],
              form["redirect_uri"] == _authorizeQuery?["redirect_uri"]
        else { return reply(url, 400, #"{"error":"invalid_grant","code":"\#(form["code"] ?? "")"}"#) }
        codeIsUnused = false
        let body = try JSONSerialization.data(withJSONObject: [
            "access_token": behavior.token, "token_type": behavior.tokenType, "scope": behavior.tokenScope,
            "me": behavior.tokenMe, "expires_in": 2_592_000,
        ] as [String: Any])
        return (body, reply(url, 200).1)
    }

    private func reply(_ url: URL, _ status: Int, _ body: String = "", _ headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }

    private static func fields(_ encoded: String?) -> [String: String] {
        var components = URLComponents()
        // A form decoder reads `+` as a space, which `URLComponents` doesn't.
        components.percentEncodedQuery = encoded?.replacing("+", with: "%20")
        return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }
}
