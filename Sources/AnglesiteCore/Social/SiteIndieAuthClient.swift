import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Loopback (RFC 8252 §7.3) client identity for signing in against a *site's own* IndieAuth
/// server — as opposed to `CloudflareOAuthConfiguration`'s fixed, Anglesite-hosted `client_id`/
/// `redirect_uri`. A per-site server has no pre-registered client, and `@dwk/indieauth`'s default
/// `redirectUriPolicy` requires `redirect_uri` to share an origin with `client_id` — a loopback
/// origin satisfies both `isHttpUrl`'s "loopback host" exception (`handler.ts`) and the
/// same-origin check at once.
///
/// Nothing actually listens on `redirectPort`: after the user approves sign-in in the system
/// browser, the site's IndieAuth server redirects the browser to `redirectURI` with `code`/
/// `state` in the query. The connection fails to load (there's no local server), but the
/// browser's address bar still shows that final URL — `MicrosubReaderModel`'s sign-in flow has
/// the user copy it back into the app rather than standing up a real loopback HTTP server to
/// capture it automatically. Neither URL is a secret (PKCE public clients have none).
public enum SiteIndieAuthLoopback {
    /// Fixed (not ephemeral) port so `clientID` and `redirectURI` are stable constants the
    /// authorization server sees identically across sign-ins — nothing ever binds to it (see the
    /// enum doc).
    public static let redirectPort: UInt16 = 51789
    /// The loopback-origin `client_id`. IndieAuth client IDs are URLs; a loopback origin is the
    /// one kind that needs no pre-registration with the site's server.
    public static let clientID = URL(string: "http://127.0.0.1:51789/")!
    /// Where the browser is redirected with `code`/`state` after approval. Same origin as
    /// ``clientID``, which is what `@dwk/indieauth`'s `redirectUriPolicy` requires.
    public static let redirectURI = URL(string: "http://127.0.0.1:51789/callback")!

    /// The scopes `@dwk/microsub` needs: read the timeline, manage channels, follow/unfollow
    /// feeds (`spec/packages/microsub.md`'s scope names, checked against `handler.ts`'s
    /// `requireAuth` calls).
    public static let microsubScope = "read channels follow"
}

/// The iOS app's identity when signing in against a site's own IndieAuth server via
/// `ASWebAuthenticationSession` (#868) — as opposed to ``SiteIndieAuthLoopback``'s
/// copy-the-URL-back Mac flow. The session can only capture a custom-scheme redirect, while
/// `@dwk/indieauth` only accepts an https `redirect_uri` sharing the client_id's origin — so
/// both URLs derive from the *site's own origin*, and the template worker's
/// `/indieauth/app-callback` route bridges the redirect into ``expectedCallback``'s custom
/// scheme (see `worker.ts`'s `handleIndieAuthAppCallback`). PKCE keeps the bridged hop safe:
/// an intercepted code is useless without this app's verifier (RFC 8252 §8.1).
public enum SiteIndieAuthAppAuth {
    /// The custom scheme the bridge route redirects into — reverse-DNS of the app's bundle ID,
    /// per RFC 8252 §7.1. Captured by `ASWebAuthenticationSession`, so it needs no
    /// `CFBundleURLTypes` registration.
    public static let callbackScheme = "io.dwk.anglesite"

    /// The exact URL shape the bridge route produces (its query carries `code`/`state`) —
    /// what callback validation matches against instead of the https `redirect_uri`.
    public static let expectedCallback = URL(string: "io.dwk.anglesite://indieauth-callback")!

    /// The scopes `@dwk/micropub` gates its endpoints on: create/update/delete for posts,
    /// `media` for the media endpoint (`requireAuth` calls in its `handler.ts`).
    public static let micropubScope = "create update delete media"

    /// The app's IndieAuth `client_id` for `siteURL`'s server: an https URL on the site's own
    /// origin, satisfying the server's same-origin redirect policy. Any path or trailing
    /// slash on the stored site URL is dropped — only the origin matters.
    public static func clientID(siteURL: URL) -> URL {
        origin(of: siteURL).appendingPathComponent("indieauth/app")
    }

    /// The https `redirect_uri` the authorize request carries — the template worker's bridge
    /// route (`/indieauth/app-callback`), which 302s into ``expectedCallback``.
    public static func redirectURI(siteURL: URL) -> URL {
        origin(of: siteURL).appendingPathComponent("indieauth/app-callback")
    }

    private static func origin(of url: URL) -> URL {
        var components = URLComponents()
        components.scheme = url.scheme
        components.host = url.host
        components.port = url.port
        return components.url ?? url
    }
}

/// The subset of an IndieAuth server's `.well-known/oauth-authorization-server` metadata
/// (RFC 8414) a client needs: where to send the user and where to redeem the code.
struct IndieAuthMetadata: Decodable, Sendable {
    let issuer: String
    let authorizationEndpoint: URL
    let tokenEndpoint: URL
    /// Whether every callback from this server carries `iss` (RFC 9207), so a callback without it
    /// came from somewhere else.
    let sendsIssuerInCallback: Bool?

    enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case sendsIssuerInCallback = "authorization_response_iss_parameter_supported"
    }
}

/// Everything that can go wrong across the ``SiteIndieAuthClient`` flow — discovery, callback
/// validation, and token exchange. `Equatable` so tests and UI mapping can match on exact cases
/// rather than string-compare descriptions.
public enum SiteIndieAuthError: Error, Equatable, Sendable {
    /// Discovery document couldn't be fetched or decoded.
    case discoveryUnavailable(String)
    /// The callback's `state` didn't match the one this request minted — possible CSRF, never
    /// silently accepted.
    case stateMismatch
    /// The authorization server (or the user) denied the request, e.g. `error=access_denied`.
    case callbackDenied(String)
    /// The callback had a matching `state` but no `code`.
    case missingAuthorizationCode
    /// The token endpoint rejected the exchange or returned something undecodable.
    case tokenExchangeFailed(String)
    /// Signing the DPoP proof needs CryptoKit (Apple platforms only).
    case dpopUnavailable
    /// The pasted-back URL's scheme/host/port/path don't match `request.redirectURI` — not the
    /// callback URL for this sign-in attempt (e.g. pasted from a stale browser tab).
    case redirectURIMismatch
    /// The callback's `iss` isn't the server this request was sent to (RFC 9207): another server
    /// answered it. Checked only by ``PrivateFeedSignIn``, the one flow that talks to servers the
    /// owner doesn't run.
    case issuerMismatch
}

/// One authorize attempt: the URL to present plus what's needed to complete it once a callback
/// URL comes back — pasted back by the user, not captured automatically (see
/// `SiteIndieAuthLoopback`'s doc comment for why).
public struct SiteIndieAuthRequest: Sendable {
    /// The fully-built authorization URL to open in the system browser. The only public member —
    /// `state`, the PKCE verifier, and the endpoints stay internal so callers can't leak or
    /// tamper with them; they only hand the whole request back to the completion APIs.
    public let authorizeURL: URL
    let state: String
    let codeVerifier: String
    let clientID: URL
    let redirectURI: URL
    let tokenEndpoint: URL
}

/// The token response from a site's own `/token` endpoint (`@dwk/indieauth`'s DPoP-bound access
/// token, see `token.ts`'s `signAccessToken`).
public struct SiteIndieAuthToken: Sendable, Equatable {
    /// The bearer credential itself — DPoP-bound, so it is only usable together with proofs
    /// signed by the same key pair that ran the exchange.
    public let accessToken: String
    /// The server's `token_type` (`DPoP` here, not `Bearer`) — echoed into the
    /// `Authorization` scheme on resource requests.
    public let tokenType: String
    /// The space-separated scopes actually granted, which may be narrower than what
    /// ``SiteIndieAuthLoopback/microsubScope`` asked for.
    public let scope: String
    /// The authenticated user's canonical URL — IndieAuth's identity claim, the whole point of
    /// the flow.
    public let me: String
    /// Lifetime in seconds; optional because IndieAuth servers aren't required to report it, and
    /// this client doesn't refresh — an expired token just fails and re-runs sign-in.
    public let expiresIn: Int?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case scope
        case me
        case expiresIn = "expires_in"
    }
}

extension SiteIndieAuthToken: Decodable {}

/// Authorization Code + PKCE + DPoP sign-in against a **site's own** IndieAuth server (V-4.3,
/// #365) — the credential `MicrosubClient` presents to the site's deployed `/microsub` endpoint.
/// Distinct from `CloudflareOAuthClient` (Anglesite's own registered Cloudflare client): here
/// every site is its own authorization server with no pre-registered client, so this type uses
/// the RFC 8252 loopback pattern (`SiteIndieAuthLoopback`) instead of a fixed `client_id`/
/// `redirect_uri`.
///
/// This type only builds requests, parses callbacks, and exchanges codes — presenting the actual
/// browser (`NSWorkspace.open`) and capturing the pasted-back callback URL are the caller's job
/// (`MicrosubReaderModel`), kept out of this type so it stays fully unit-testable without
/// networking beyond the injected `Transport`. Mirrors `CloudflareOAuthClient`'s seam.
public struct SiteIndieAuthClient: Sendable {
    /// The single seam all network traffic (discovery + token exchange) flows through, so tests
    /// exercise the full flow with canned responses and zero real networking.
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private let transport: Transport

    /// Defaults to ``defaultTransport`` (plain `URLSession`); inject a fake to unit-test the
    /// flow.
    public init(transport: @escaping Transport = SiteIndieAuthClient.defaultTransport) {
        self.transport = transport
    }

    /// Fetches `siteURL`'s IndieAuth metadata, mints a PKCE verifier/challenge + CSRF state, and
    /// builds the authorize URL. The caller presents `request.authorizeURL` in the system browser
    /// and passes the pasted-back callback URL to `authorizationCode(from:matching:)`.
    public func makeAuthorizationRequest(
        siteURL: URL,
        scope: String,
        clientID: URL,
        redirectURI: URL
    ) async throws -> SiteIndieAuthRequest {
        try await makeAuthorizationRequest(
            metadataURL: siteURL.appendingPathComponent(".well-known/oauth-authorization-server"),
            scope: scope, clientID: clientID, redirectURI: redirectURI
        )
    }

    /// Like `makeAuthorizationRequest(siteURL:…)`, but fetches the metadata document from an
    /// explicitly discovered URL (#868's `rel="indieauth-metadata"` link via
    /// `MicropubEndpointDiscovery`) instead of assuming the well-known path — the standard
    /// IndieAuth client behavior once discovery has run.
    public func makeAuthorizationRequest(
        metadataURL: URL,
        scope: String,
        clientID: URL,
        redirectURI: URL
    ) async throws -> SiteIndieAuthRequest {
        let metadata = try await discoverMetadata(metadataURL: metadataURL)
        return try Self.makeAuthorizationRequest(
            metadata: metadata, scope: scope, clientID: clientID, redirectURI: redirectURI)
    }

    /// Builds the authorize URL for a server whose metadata is already in hand. `me` is IndieAuth's
    /// optional hint naming who will sign in; a site that signs in visitors from other sites needs
    /// it to know where to send them.
    static func makeAuthorizationRequest(
        metadata: IndieAuthMetadata,
        scope: String,
        clientID: URL,
        redirectURI: URL,
        me: URL? = nil
    ) throws -> SiteIndieAuthRequest {
        let verifier = Self.makeCodeVerifier()
        let state = Self.makeState()
        guard var components = URLComponents(url: metadata.authorizationEndpoint, resolvingAgainstBaseURL: false) else {
            throw SiteIndieAuthError.discoveryUnavailable("malformed authorization_endpoint")
        }
        let query = Self.formEncoded([
            ("response_type", "code"),
            ("client_id", clientID.absoluteString),
            ("redirect_uri", redirectURI.absoluteString),
            ("scope", scope),
            ("state", state),
            ("code_challenge", try Self.codeChallenge(for: verifier)),
            ("code_challenge_method", "S256"),
        ] + (me.map { [("me", $0.absoluteString)] } ?? []))
        // An endpoint may already carry a query, and it must be kept (RFC 6749 §3.1).
        let existing = components.percentEncodedQuery.flatMap { $0.isEmpty ? nil : $0 + "&" } ?? ""
        components.percentEncodedQuery = existing + query
        guard let url = components.url else {
            throw SiteIndieAuthError.discoveryUnavailable("couldn't build the authorize URL")
        }
        return SiteIndieAuthRequest(
            authorizeURL: url,
            state: state,
            codeVerifier: verifier,
            clientID: clientID,
            redirectURI: redirectURI,
            tokenEndpoint: metadata.tokenEndpoint
        )
    }

    /// Extracts and validates the authorization code from the pasted-back callback URL against
    /// `request`. Pure URL parsing, mirrors `CloudflareOAuthClient.authorizationCode(from:matching:)`
    /// plus one check that type has no equivalent for: since the user manually copies this URL
    /// from the browser address bar (there's no automatic capture — see `SiteIndieAuthLoopback`),
    /// a stale tab or the wrong copy/paste could hand this a URL that isn't the callback at all.
    /// Checking `redirectURI` first, before even reading `state`, turns that into a clear
    /// `.redirectURIMismatch` instead of a confusing `.stateMismatch`.
    public static func authorizationCode(from callbackURL: URL, matching request: SiteIndieAuthRequest) throws -> String {
        try authorizationCode(from: callbackURL, matching: request, expectedCallback: request.redirectURI)
    }

    /// The three-argument form exists for the app-bridged flow (#868): there the URL the
    /// session captures is ``SiteIndieAuthAppAuth/expectedCallback`` (the custom scheme the
    /// template worker's bridge redirects into), not the https `redirect_uri` the server saw —
    /// so the caller states which shape it expects instead of this function assuming
    /// `request.redirectURI`.
    public static func authorizationCode(
        from callbackURL: URL,
        matching request: SiteIndieAuthRequest,
        expectedCallback: URL
    ) throws -> String {
        guard callbackURL.scheme == expectedCallback.scheme,
              callbackURL.host == expectedCallback.host,
              callbackURL.port == expectedCallback.port,
              callbackURL.path == expectedCallback.path
        else {
            throw SiteIndieAuthError.redirectURIMismatch
        }

        let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        guard let state = value("state"), state == request.state else {
            throw SiteIndieAuthError.stateMismatch
        }
        if let error = value("error") {
            throw SiteIndieAuthError.callbackDenied(value("error_description") ?? error)
        }
        guard let code = value("code"), !code.isEmpty else {
            throw SiteIndieAuthError.missingAuthorizationCode
        }
        return code
    }

    /// Exchanges `code` for a DPoP-bound access token, proving possession of `dpopKeyPair` at the
    /// token endpoint (RFC 9449 §5) — the same key pair must sign every later resource-request
    /// proof, since the minted token's `cnf.jkt` binds to it. Retries exactly once, with a fresh
    /// proof echoing the nonce, if the server answers with an RFC 9449 §8 `use_dpop_nonce`
    /// challenge — anything else (including a second challenge) surfaces as
    /// `.tokenExchangeFailed`.
    public func exchange(
        code: String,
        for request: SiteIndieAuthRequest,
        dpopKeyPair: DPoPKeyPair
    ) async throws -> SiteIndieAuthToken {
        func makeRequest(nonce: String?) throws -> URLRequest {
            var urlRequest = Self.tokenRequest(code: code, for: request)
            do {
                urlRequest.setValue(
                    try dpopKeyPair.proof(htm: "POST", htu: request.tokenEndpoint.absoluteString, nonce: nonce),
                    forHTTPHeaderField: "DPoP"
                )
            } catch is DPoPError {
                throw SiteIndieAuthError.dpopUnavailable
            }
            return urlRequest
        }

        var (data, http) = try await send(makeRequest(nonce: nil))
        if let nonce = DPoPNonceChallenge.nonce(in: data, response: http) {
            (data, http) = try await send(makeRequest(nonce: nonce))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SiteIndieAuthError.tokenExchangeFailed("HTTP \(http.statusCode): \(String(data: data, encoding: .utf8) ?? "")")
        }
        do {
            return try JSONDecoder().decode(SiteIndieAuthToken.self, from: data)
        } catch {
            throw SiteIndieAuthError.tokenExchangeFailed("bad response: \(error)")
        }
    }

    /// Exchanges `code` for a plain Bearer token, with no DPoP proof. Only for a token that another
    /// machine will present — a proof key would have to be copied there with it.
    ///
    /// The server may be someone else's, so a failure carries its status and never its body, which
    /// could echo the code.
    func exchangeForBearerToken(code: String, for request: SiteIndieAuthRequest) async throws -> SiteIndieAuthToken {
        let (data, http) = try await send(Self.tokenRequest(code: code, for: request))
        guard (200..<300).contains(http.statusCode) else {
            throw SiteIndieAuthError.tokenExchangeFailed("HTTP \(http.statusCode)")
        }
        guard let token = try? JSONDecoder().decode(SiteIndieAuthToken.self, from: data) else {
            throw SiteIndieAuthError.tokenExchangeFailed("bad response")
        }
        return token
    }

    /// The token-endpoint POST that redeems `code`, before any proof header.
    private static func tokenRequest(code: String, for request: SiteIndieAuthRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.tokenEndpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = Data(formEncoded([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("client_id", request.clientID.absoluteString),
            ("redirect_uri", request.redirectURI.absoluteString),
            ("code_verifier", request.codeVerifier),
        ]).utf8)
        return urlRequest
    }

    /// `application/x-www-form-urlencoded` pairs. `URLComponents` leaves `+` as it is, and a form
    /// decoder reads that as a space.
    private static func formEncoded(_ fields: [(name: String, value: String)]) -> String {
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0.name, value: $0.value) }
        return (form.percentEncodedQuery ?? "").replacing("+", with: "%2B")
    }

    private func send(_ urlRequest: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport(urlRequest)
        } catch {
            throw SiteIndieAuthError.tokenExchangeFailed(error.localizedDescription)
        }
    }

    private func discoverMetadata(metadataURL: URL) async throws -> IndieAuthMetadata {
        var request = URLRequest(url: metadataURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data, http: HTTPURLResponse
        do {
            (data, http) = try await transport(request)
        } catch {
            throw SiteIndieAuthError.discoveryUnavailable(error.localizedDescription)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SiteIndieAuthError.discoveryUnavailable("HTTP \(http.statusCode)")
        }
        do {
            return try JSONDecoder().decode(IndieAuthMetadata.self, from: data)
        } catch {
            throw SiteIndieAuthError.discoveryUnavailable("bad response: \(error)")
        }
    }

    /// Production transport: a plain `URLSession` POST/GET, no auth of its own.
    public static let defaultTransport: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    /// 32 random bytes, base64url-encoded (no padding) — well within RFC 7636's 43-128 char
    /// range. Mirrors `CloudflareOAuthClient.makeCodeVerifier()`.
    static func makeCodeVerifier() -> String {
        var rng = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &rng) }
        return base64URLEncode(Data(bytes))
    }

    static func makeState() -> String {
        var rng = SystemRandomNumberGenerator()
        let bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &rng) }
        return base64URLEncode(Data(bytes))
    }

    /// RFC 7636 `S256`. Only DPoP needs CryptoKit; a plain hash is available everywhere.
    static func codeChallenge(for verifier: String) throws -> String {
        #if canImport(CryptoKit)
        return base64URLEncode(Data(SHA256.hash(data: Data(verifier.utf8))))
        #else
        let hex = Array(PortableSHA256.hexDigest(of: Array(verifier.utf8)))
        let bytes = stride(from: 0, to: hex.count, by: 2).compactMap { UInt8(String(hex[$0...($0 + 1)]), radix: 16) }
        return base64URLEncode(Data(bytes))
        #endif
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
