import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Everything that can go wrong in ``PrivateFeedSignIn`` itself. A failure in the shared IndieAuth
/// steps (state, PKCE exchange) stays a ``SiteIndieAuthError``, and a cancelled browser sheet is
/// whatever the presenter threw.
public enum PrivateFeedSignInError: Error, Equatable, Sendable {
    /// The feed couldn't be fetched at all, or answered with something other than a refusal.
    case unreachable(String)
    /// The feed opens without signing in, so there is nothing to do.
    case notPrivate
    /// The feed is private but names no sign-in that an app can use.
    case signInNotOffered
    /// The feed, its sign-in or a redirect uses plain `http`, or an address with no host.
    case insecureAddress
    /// The feed's address redirects to another site. Follow the new address instead: a token for
    /// the new site must not be sent to the old one.
    case feedMoved(to: URL)
    /// The feed names a sign-in on another site, or one that says it belongs to another site.
    case untrustedSignIn
    /// The friend's site signed in someone other than the owner of the reader's site.
    case wrongIdentity
    /// The token can't be used to read the feed: wrong type, or no `read` scope.
    case unusableToken
    /// Sign-in worked, but the feed still refuses the token. Nothing was stored.
    case stillRefused(status: Int)
}

/// Signs a site's reader in to a friend's private feed (#1571): finds the friend's sign-in from the
/// feed's own refusal, runs IndieAuth with PKCE and a read-only scope, checks that the token opens
/// the feed, and stores it in the per-feed secret slot. ``handOver(feedURL:siteID:to:)`` then moves
/// it to the owner's site, where the Reader polls.
///
/// Unlike the app's other sign-ins, the server here belongs to someone else and its address comes
/// from the network, so nothing it says is trusted beyond its own origin: the feed, the metadata
/// and every endpoint must be `https` on one origin, and the callback must name the same server.
/// Without that, a feed could point the owner at another site's sign-in and be sent that site's
/// token.
///
/// The browser is the caller's job, through ``Presenter`` — the same seam as
/// ``CloudflareOAuthSignIn``. Design and threat notes:
/// `docs/superpowers/specs/2026-12-22-private-feed-sign-in-design.md`.
public struct PrivateFeedSignIn: Sendable {
    /// The single seam all network traffic flows through, as in ``SiteIndieAuthClient``.
    public typealias Transport = SiteIndieAuthClient.Transport
    /// Opens the authorize URL in a browser session and returns the URL it ends at, in
    /// ``SiteIndieAuthAppAuth/callbackScheme``. Throws on cancel.
    public typealias Presenter = @Sendable (_ authorizeURL: URL) async throws -> URL

    /// The one scope a reader needs.
    public static let scope = "read"

    private let secretStore: any SecretStore
    private let transport: Transport
    private let present: Presenter

    /// Creates a sign-in that stores its token in `secretStore` and shows the browser through
    /// `present`.
    public init(
        secretStore: any SecretStore,
        transport: @escaping Transport = SiteIndieAuthClient.defaultTransport,
        present: @escaping Presenter
    ) {
        self.secretStore = secretStore
        self.transport = transport
        self.present = present
    }

    /// Signs in to `feedURL` as the owner of `siteURL`, and stores the token for `siteID`.
    ///
    /// `siteURL` is the reader's own published site. It is the identity the friend checks against
    /// their contacts, and its Worker carries the callback back into the app
    /// (``SiteIndieAuthAppAuth/redirectURI(siteURL:)``).
    ///
    /// Any token already stored for the feed stays until a new one is known to work.
    public func signIn(feedURL: URL, siteID: String, siteURL: URL) async throws {
        let metadata = try await Self.discoverSignIn(feedURL: feedURL, transport: transport)
        let request = try SiteIndieAuthClient.makeAuthorizationRequest(
            metadata: metadata,
            scope: Self.scope,
            clientID: SiteIndieAuthAppAuth.clientID(siteURL: siteURL),
            redirectURI: SiteIndieAuthAppAuth.redirectURI(siteURL: siteURL),
            me: siteURL
        )
        let callback = try await present(request.authorizeURL)
        // State first: until it matches, the rest of the callback is someone else's.
        let code = try SiteIndieAuthClient.authorizationCode(
            from: callback, matching: request, expectedCallback: SiteIndieAuthAppAuth.expectedCallback)
        try Self.checkIssuer(of: callback, against: metadata)

        let token = try await SiteIndieAuthClient(transport: transport).exchangeForBearerToken(code: code, for: request)
        guard token.tokenType.caseInsensitiveCompare("Bearer") == .orderedSame,
              token.scope.split(separator: " ").contains(Substring(Self.scope)),
              Self.isSafeHeaderToken(token.accessToken)
        else { throw PrivateFeedSignInError.unusableToken }
        guard let me = URL(string: token.me), normalizedIdentityKey(for: me) == normalizedIdentityKey(for: siteURL) else {
            throw PrivateFeedSignInError.wrongIdentity
        }

        let (_, response) = try await Self.fetchFeed(feedURL, accessToken: token.accessToken, transport: transport)
        // A partly public feed answers 200 to everyone; its challenge is what says "not signed in".
        guard (200..<300).contains(response.statusCode), !Self.challengesForToken(response) else {
            throw PrivateFeedSignInError.stillRefused(status: response.statusCode)
        }
        try secretStore.writeMicrosubFeedAutoAuthToken(token.accessToken, siteID: siteID, feedURL: feedURL.absoluteString)
    }

    /// Gives the token that ``signIn(feedURL:siteID:siteURL:)`` stored to the Reader on the owner's
    /// own site, which reads the feed with it from then on.
    ///
    /// The secret store is only a stop on the way: once the site has the token, the copy on this
    /// device is removed. If the site can't be reached, the copy stays, so that another try needs no
    /// second visit to the friend's site.
    ///
    /// - Parameters:
    ///   - feedURL: The feed that was signed in to.
    ///   - siteID: The site package that follows the feed.
    ///   - reader: The Reader on that site, signed in as its owner.
    /// - Returns: Whether the feed now opens in the Reader. `false` also when no token is stored.
    /// - Throws: ``MicrosubError`` when the site didn't take the token, or the secret store's error.
    public func handOver(feedURL: URL, siteID: String, to reader: MicrosubClient) async throws -> Bool {
        let feed = feedURL.absoluteString
        guard let token = try secretStore.readMicrosubFeedAutoAuthToken(siteID: siteID, feedURL: feed),
              !token.isEmpty
        else { return false }
        let opens = try await reader.sendPrivateFeedToken(token, feedURL: feedURL)
        try secretStore.clearMicrosubFeedAutoAuthToken(siteID: siteID, feedURL: feed)
        return opens
    }

    // MARK: - The owner's own feed

    /// The address that a contact follows to read the restricted posts of the Anglesite site at
    /// `siteURL` (`/contacts/feed` in the site's Worker). The site's public pages don't name it.
    public static func feedURL(ofSite siteURL: URL) -> URL {
        siteURL.appendingPathComponent("contacts").appendingPathComponent("feed")
    }

    /// Whether a reader can sign in to `feedURL` now, going by the feed's own answer (#2733).
    ///
    /// Asks as a stranger, with no credentials, and stops before the browser. `false` for a site
    /// that is offline or not published, and for one whose Worker is too old to serve the feed or
    /// to offer the sign-in. Until such a site publishes again, its address would not work for a
    /// contact.
    public static func isOffered(
        at feedURL: URL, transport: Transport = SiteIndieAuthClient.defaultTransport
    ) async -> Bool {
        (try? await discoverSignIn(feedURL: feedURL, transport: transport)) != nil
    }

    // MARK: - Discovery

    /// Fetches the feed with no credentials and returns the authorization server its refusal names.
    ///
    /// Only the feed's own response counts. The site's home page names a sign-in too, but on a
    /// personal site that one is for its *owner*, so following it would ask the reader for their
    /// friend's password.
    static func discoverSignIn(feedURL: URL, transport: Transport) async throws -> IndieAuthMetadata {
        guard isSecure(feedURL) else { throw PrivateFeedSignInError.insecureAddress }
        let (data, response) = try await fetchFeed(feedURL, accessToken: nil, transport: transport)
        switch response.statusCode {
        case 401, 403: break
        // A feed can show public posts to everyone and more to a signed-in reader. It says so with
        // a challenge on a successful response.
        case 200..<300 where challengesForToken(response): break
        case 200..<300: throw PrivateFeedSignInError.notPrivate
        default: throw PrivateFeedSignInError.unreachable("HTTP \(response.statusCode)")
        }

        let linkHeader = response.value(forHTTPHeaderField: "Link") ?? ""
        let html = String(data: data, encoding: .utf8) ?? ""
        guard let href = MicropubEndpointDiscovery.href(rel: "indieauth-metadata", inLinkHeader: linkHeader)
                ?? MicropubEndpointDiscovery.href(rel: "indieauth-metadata", inHTML: html),
              let metadataURL = URL(string: href, relativeTo: response.url ?? feedURL)?.absoluteURL
        else { throw PrivateFeedSignInError.signInNotOffered }
        return try await fetchMetadata(at: metadataURL, feedURL: feedURL, transport: transport)
    }

    private static func fetchMetadata(
        at metadataURL: URL, feedURL: URL, transport: Transport
    ) async throws -> IndieAuthMetadata {
        try requireTrusted(metadataURL, feedURL: feedURL)
        var request = URLRequest(url: metadataURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await send(request, transport: transport)
        guard (200..<300).contains(response.statusCode),
              let metadata = try? JSONDecoder().decode(IndieAuthMetadata.self, from: data)
        else { throw PrivateFeedSignInError.signInNotOffered }

        let finalURL = response.url ?? metadataURL
        for url in [finalURL, metadata.authorizationEndpoint, metadata.tokenEndpoint] {
            try requireTrusted(url, feedURL: feedURL)
        }
        guard let issuer = URL(string: metadata.issuer),
              isSecure(issuer), sameOrigin(issuer, feedURL),
              issuer.query == nil, issuer.fragment == nil,
              isPathPrefix(issuer.path, of: finalURL.path)
        else { throw PrivateFeedSignInError.untrustedSignIn }
        return metadata
    }

    private static func fetchFeed(
        _ feedURL: URL, accessToken: String?, transport: Transport
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: feedURL)
        // A cached refusal would hide that the token works, and a cached success that it doesn't.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("text/html, application/feed+json, application/atom+xml, application/rss+xml, */*;q=0.1",
                         forHTTPHeaderField: "Accept")
        if let accessToken { request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await send(request, transport: transport)
        if let finalURL = response.url, !sameOrigin(finalURL, feedURL) {
            throw PrivateFeedSignInError.feedMoved(to: finalURL)
        }
        return (data, response)
    }

    private static func send(_ request: URLRequest, transport: Transport) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport(request)
        } catch {
            try Task.checkCancellation()
            throw PrivateFeedSignInError.unreachable(error.localizedDescription)
        }
    }

    // MARK: - Checks

    /// RFC 9207: `iss` must be the server the request went to. It is required only from a server
    /// that says it always sends it.
    private static func checkIssuer(of callback: URL, against metadata: IndieAuthMetadata) throws {
        let issuer = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "iss" }?.value
        if issuer == nil, metadata.sendsIssuerInCallback != true { return }
        guard issuer == metadata.issuer else { throw SiteIndieAuthError.issuerMismatch }
    }

    private static func requireTrusted(_ url: URL, feedURL: URL) throws {
        guard isSecure(url) else { throw PrivateFeedSignInError.insecureAddress }
        guard sameOrigin(url, feedURL) else { throw PrivateFeedSignInError.untrustedSignIn }
    }

    /// `https`, a host, and no user name or password in the address.
    private static func isSecure(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    private static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        a.scheme?.lowercased() == b.scheme?.lowercased()
            && a.host?.lowercased() == b.host?.lowercased()
            && (a.port ?? 443) == (b.port ?? 443)
    }

    /// Whether `path` is `prefix` or below it: `/contacts` covers `/contacts/x`, not `/contacts-x`.
    private static func isPathPrefix(_ prefix: String, of path: String) -> Bool {
        let base = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
        return path == base || path.hasPrefix(base + "/")
    }

    private static func challengesForToken(_ response: HTTPURLResponse) -> Bool {
        response.value(forHTTPHeaderField: "WWW-Authenticate")?.range(of: "Bearer", options: .caseInsensitive) != nil
    }

    /// RFC 6750's token characters, so a token from the network can't add a header line.
    private static func isSafeHeaderToken(_ token: String) -> Bool {
        token.wholeMatch(of: #/[A-Za-z0-9\-._~+/]+=*/#) != nil
    }
}
