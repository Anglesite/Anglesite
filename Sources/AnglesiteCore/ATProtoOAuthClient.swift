import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

/// atproto OAuth's own registered "native" client identity. Unlike `CloudflareOAuthConfiguration`'s
/// opaque registered string, atproto's `client_id` is itself a URL that must resolve to a public
/// JSON client-metadata document (`redirect_uris`, `grant_types`, `scope`, …) — served by the
/// callback Worker (#1889), same origin as the redirect below.
public enum ATProtoOAuthConfiguration {
    /// Also the client-metadata document URL (owner-decided, 2026-09-04) — #1889's Worker route.
    public static let clientID = URL(string: "https://auth.anglesite.dwk.io/atproto/client-metadata.json")!
    /// The #1889 callback Worker route, reached via Apple Associated Domains — the owner's
    /// 2026-09-04 decision on #1485, which superseded the design doc's original custom-scheme
    /// choice and mirrors `CloudflareOAuthConfiguration.redirectURI` on the same host (#2360).
    ///
    /// atproto allows a native client an HTTPS redirect only on the `client_id`'s origin, and the
    /// authorization server rejects any `redirect_uri` the client metadata doesn't declare, so
    /// this must stay the metadata's `redirect_uris` entry; `ATProtoOAuthClientMetadataTests` checks both.
    /// Present the sign-in with an `ASWebAuthenticationSession` `.https(host: callbackHost,
    /// path: callbackPath)` callback. Like the Cloudflare callback, matching needs the
    /// company-team signature (#1767): a personal-team Debug build can't complete it.
    public static let redirectURI = URL(string: "https://auth.anglesite.dwk.io/atproto-callback")!
    /// ``redirectURI``'s host, for `ASWebAuthenticationSession.Callback.https(host:path:)`.
    public static var callbackHost: String { redirectURI.host ?? "" }
    /// ``redirectURI``'s path, for `ASWebAuthenticationSession.Callback.https(host:path:)`.
    public static var callbackPath: String { redirectURI.path }
}

/// The atproto OAuth permissions Anglesite asks for (#2347): only the repo collections it writes
/// and image blobs, per the [atproto permission spec](https://atproto.com/specs/permission).
///
/// This replaces `transition:generic`, which grants the same access as an app password — write
/// access to every record in the owner's account (posts, follows, likes, blocks, profile). A token
/// with this scope can only do what the site's publishing features do.
///
/// What is deliberately absent:
/// - **No `rpc:` grants.** Backfeed reads (`getPostThread`, `getLikes`, `getRepostedBy`) go to the
///   public AppView without auth (`BlueskyThreadClient`), and `getRecord` is an unauthenticated
///   read, so neither needs a permission.
/// - **No transitional scopes.** There is no fallback to `transition:generic` for a server that
///   rejects granular scopes: sign-in fails and is retried, never silently widened. The client
///   metadata document declares only ``requested``, and a request's scope must be a subset of it,
///   so the app could not widen it at runtime anyway.
///
/// The callback Worker's client-metadata document (`Workers/anglesite-oauth-callback/src/worker.ts`)
/// must declare exactly ``requested`` (and ``ATProtoOAuthConfiguration/redirectURI`` as its only
/// redirect); `ATProtoOAuthClientMetadataTests` fails when the two drift, and when
/// the code writes a collection that ``repoGrants`` doesn't cover (or a grant no code uses).
public enum ATProtoOAuthScope {
    /// A record operation a `repo:` permission can allow.
    public enum Action: String, Sendable, CaseIterable {
        /// `com.atproto.repo.createRecord`, or `putRecord` on a new record key.
        case create
        /// `com.atproto.repo.putRecord` on an existing record key.
        case update
        /// `com.atproto.repo.deleteRecord`.
        case delete
    }

    /// One `repo:` permission: a collection NSID and the actions the app performs on it.
    public struct RepoGrant: Sendable, Equatable {
        /// The record collection NSID, e.g. `app.bsky.feed.post`.
        public let collection: String
        /// The actions allowed. All three is written without an `action` parameter, which the
        /// spec defines as "all operations".
        public let actions: [Action]

        /// The grant in scope-string form, e.g. `repo:app.bsky.feed.post?action=create`.
        public var scopeToken: String {
            if Set(actions) == Set(Action.allCases) { return "repo:\(collection)" }
            return "repo:\(collection)?" + actions.map { "action=\($0.rawValue)" }.joined(separator: "&")
        }
    }

    /// Every collection the app writes, with the narrowest actions its call sites need.
    ///
    /// `putRecord` creates a record the first time and updates it after, so a put-only collection
    /// needs both `create` and `update`.
    public static let repoGrants: [RepoGrant] = [
        // POSSE syndication (`BlueskyPOSSEClient`): createRecord only. Re-publishing reads the
        // existing post back with getRecord, which needs no permission.
        RepoGrant(collection: "app.bsky.feed.post", actions: [.create]),
        // Standard.site (#1231/#1234): the publication record is put, never deleted.
        RepoGrant(collection: "site.standard.publication", actions: [.create, .update]),
        // Standard.site documents and graph subscriptions are put, and deleted on unpublish.
        RepoGrant(collection: "site.standard.document", actions: [.create, .update, .delete]),
        RepoGrant(collection: "site.standard.graph.subscription", actions: [.create, .update, .delete]),
    ]

    /// The `blob:` permission: cover images and POSSE embed thumbnails, all `image/*`.
    public static let blobGrant = "blob:image/*"

    /// The full space-separated scope string, for the client-metadata document and the PAR
    /// request. `atproto` is mandatory in every atproto OAuth session.
    public static let requested: String =
        (["atproto"] + repoGrants.map(\.scopeToken) + [blobGrant]).joined(separator: " ")
}

/// The PAR endpoint's response (RFC 9126 §2.2): a `request_uri` reference the authorize URL
/// carries instead of the full parameter set, plus its lifetime.
private struct PushedAuthorizationResponse: Decodable {
    let requestURI: String
    let expiresIn: Int

    enum CodingKeys: String, CodingKey {
        case requestURI = "request_uri"
        case expiresIn = "expires_in"
    }
}

/// One PAR + authorize attempt's outcome: the URL to present plus what's needed to complete it
/// once a callback comes back. Mirrors `CloudflareOAuthRequest`'s shape — `state`/`codeVerifier`
/// stay internal so callers can't leak or tamper with them, only hand the whole value back to the
/// completion APIs.
public struct ATProtoOAuthRequest: Sendable {
    /// The URL to present in the browser (`ASWebAuthenticationSession`). Carries only `client_id`
    /// and `request_uri` — per the PAR spec, the rest of the authorize params already reached the
    /// server via the pushed request, so they're never repeated here.
    public let authorizeURL: URL
    let state: String
    let codeVerifier: String
    /// The authorization server the request was pushed to. The callback's `iss` must match it.
    public let issuer: String
    /// Resolved once by whoever discovered the auth server's metadata and handed it to
    /// `pushAuthorizationRequest`; carried here so `exchange` reuses it without rediscovery.
    public let tokenEndpoint: URL

    public init(authorizeURL: URL, state: String, codeVerifier: String, issuer: String, tokenEndpoint: URL) {
        self.authorizeURL = authorizeURL
        self.state = state
        self.codeVerifier = codeVerifier
        self.issuer = issuer
        self.tokenEndpoint = tokenEndpoint
    }
}

/// The token response from an atproto authorization server's `/token` endpoint. DPoP-bound
/// (`token_type` is `DPoP`, not `Bearer`) — every subsequent XRPC call must accompany the access
/// token with a proof signed by the same `DPoPKeyPair` that ran this exchange, not just present it
/// as a bearer header.
public struct ATProtoOAuthTokenResponse: Decodable, Sendable, Equatable {
    public let accessToken: String
    public let tokenType: String
    public let expiresIn: Int?
    /// atproto rotates refresh tokens on every use (unlike Cloudflare) — callers must persist
    /// this value immediately, overwriting whatever refresh token was just consumed.
    public let refreshToken: String?
    public let scope: String?
    /// The DID of the account that signed in. The caller must compare it with the account that the
    /// sign-in was for before it uses the token.
    public let sub: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case scope
        case sub
    }
}

/// The token endpoint's error response (RFC 6749 §5.2).
private struct TokenRefusal: Decodable {
    let error: String
}

/// Failure modes of the whole sign-in: account lookup (``ATProtoIdentityResolver``), server
/// discovery (``ATProtoAuthServerMetadata``), and the PAR push → authorize → callback →
/// exchange/refresh flow. `Equatable` so tests can assert exact cases, mirroring
/// `CloudflareOAuthError`/`SiteIndieAuthError`.
public enum ATProtoOAuthError: Error, Equatable, Sendable {
    /// There is no account with this handle or DID, or its documents disagree.
    case identityResolutionFailed(String)
    /// The account's server doesn't offer atproto OAuth.
    case oauthUnsupported(String)
    /// A server couldn't be reached, or had trouble of its own. Trying again later can work.
    case network(String)
    /// The callback came from another authorization server than the one asked, or named none.
    case issuerMismatch
    /// The owner signed in to another account than the one the sign-in was for.
    case accountMismatch
    /// The PAR endpoint rejected the pushed request or returned something undecodable.
    case pushedAuthorizationRequestFailed(String)
    /// The callback's `state` didn't match the one this request minted — possible CSRF, never
    /// silently accepted.
    case stateMismatch
    /// The owner declined on the server's page (`error=access_denied`). Nothing to report.
    case callbackDenied(String)
    /// The server answered the sign-in with any other OAuth error (`invalid_scope`,
    /// `server_error`, …). The owner didn't choose this, so unlike `callbackDenied` it is
    /// reported (the same split as `CloudflareOAuthError.callbackError`, #1856).
    case callbackError(errorCode: String, description: String)
    /// The callback had a matching `state` but no `code`.
    case missingAuthorizationCode
    /// The token endpoint rejected the exchange or returned something undecodable.
    case tokenExchangeFailed(String)
    /// Signing the DPoP proof needs CryptoKit (Apple platforms only).
    case dpopUnavailable
    /// The server refused the refresh token — atproto rotates refresh tokens per use, so a revoked/
    /// expired/already-consumed token always means "run the full sign-in flow again," never "retry
    /// the same token." Distinct from `.network` and `.tokenExchangeFailed`, which say nothing
    /// about the stored sign-in.
    case sessionExpired
    /// The site has a stored sign-in, but it can't be read. Not the same as having none: a
    /// publish must not fall back to another credential.
    case storedSignInUnreadable(String)
}

extension ATProtoOAuthError: LocalizedError {
    /// For the Debug pane, where the publish passes log it, and for Show Details. The owner's own
    /// wording is the app's job (`BlueskyAccountModel`).
    public var errorDescription: String? {
        switch self {
        case .identityResolutionFailed(let detail): "Account lookup failed: \(detail)."
        case .oauthUnsupported(let detail): "The account's server doesn't offer sign-in to apps: \(detail)."
        case .network(let detail): "A server couldn't be reached: \(detail)."
        case .issuerMismatch: "The sign-in answer came from an unexpected server."
        case .accountMismatch: "The sign-in was for another account."
        case .pushedAuthorizationRequestFailed(let detail): "The server refused the sign-in request: \(detail)."
        case .stateMismatch: "The sign-in answer doesn't belong to this sign-in."
        case .callbackDenied(let reason): "The sign-in was declined: \(reason)."
        case .callbackError(let code, let description):
            "The server refused the sign-in: \(description == code ? code : "\(description) (\(code))")."
        case .missingAuthorizationCode: "The sign-in answer has no code."
        case .tokenExchangeFailed(let detail): "The server didn't complete the sign-in: \(detail)."
        case .dpopUnavailable: "This platform can't sign requests."
        case .sessionExpired:
            "The Bluesky sign-in has ended. Sign in again in Site Settings ▸ Social; the next publish sends what is missing."
        case .storedSignInUnreadable(let detail):
            "The stored Bluesky sign-in can't be read (\(detail)). Sign in again in Site Settings ▸ Social."
        }
    }
}

/// Pushed Authorization Request (RFC 9126) + DPoP-bound token exchange/refresh against an
/// atproto authorization server — the "DPoP/PAR client mechanics" slice of atproto OAuth (#1890).
/// Every endpoint (PAR, authorize, token) is passed in already-resolved, by
/// ``ATProtoIdentityResolver`` and ``ATProtoAuthServerMetadata``; ``ATProtoOAuthSignIn`` runs all
/// three in order. This type has no network step of its own beyond PAR/exchange/refresh/revoke.
///
/// This type only builds requests, parses callbacks, and exchanges/refreshes tokens — presenting
/// the actual browser sheet (`ASWebAuthenticationSession`) is the caller's job, kept out of this
/// type entirely so it stays fully unit-testable without `AuthenticationServices` or any UI, the
/// same separation `CloudflareOAuthClient`/`SiteIndieAuthClient` keep.
public struct ATProtoOAuthClient: Sendable {
    /// One HTTP round trip. Injected so tests drive PAR, callback, and exchange/refresh handling
    /// without network — the same seam `CloudflareOAuthClient`/`SiteIndieAuthClient` use.
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private let clientID: URL
    private let redirectURI: URL
    private let transport: Transport

    /// Creates a client. Defaults to the registered Anglesite client (`ATProtoOAuthConfiguration`)
    /// and, for a `nil` transport, the production one, which never follows a redirect; override
    /// both for tests.
    public init(
        clientID: URL = ATProtoOAuthConfiguration.clientID,
        redirectURI: URL = ATProtoOAuthConfiguration.redirectURI,
        transport: Transport? = nil
    ) {
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.transport = transport ?? ATProtoOAuthTransport.standard
    }

    /// Pushes an authorization request (RFC 9126) to `parEndpoint`, DPoP-proofed with
    /// `dpopKeyPair`, then builds the resulting authorize URL against `authorizationEndpoint` —
    /// carrying only `client_id` and `request_uri`, per the PAR spec. `tokenEndpoint` rides along
    /// in the returned request purely so `exchange` can reuse it later without rediscovery.
    ///
    /// Handles the DPoP nonce challenge the same way `SiteIndieAuthClient.exchange` does: a first
    /// attempt with no nonce, and — if the server answers with an RFC 9449 §8 `use_dpop_nonce`
    /// challenge — exactly one retry echoing the nonce. Anything else, including a second
    /// challenge, surfaces as `.pushedAuthorizationRequestFailed`.
    ///
    /// `issuer` is the authorization server's identity, which the callback must repeat.
    /// `loginHint` is the handle or DID the owner gave, so the server's page opens on that account.
    public func pushAuthorizationRequest(
        issuer: String,
        parEndpoint: URL,
        authorizationEndpoint: URL,
        tokenEndpoint: URL,
        scope: String,
        loginHint: String?,
        dpopKeyPair: DPoPKeyPair
    ) async throws -> ATProtoOAuthRequest {
        let verifier = Self.makeCodeVerifier()
        let state = Self.makeState()
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID.absoluteString),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: try Self.codeChallenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        if let loginHint { form.queryItems?.append(URLQueryItem(name: "login_hint", value: loginHint)) }
        let bodyData = Self.formBody(form)

        func makeRequest(nonce: String?) throws -> URLRequest {
            var urlRequest = URLRequest(url: parEndpoint)
            urlRequest.httpMethod = "POST"
            urlRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = bodyData
            do {
                urlRequest.setValue(
                    try dpopKeyPair.proof(htm: "POST", htu: parEndpoint.absoluteString, nonce: nonce),
                    forHTTPHeaderField: "DPoP")
            } catch is DPoPError {
                throw ATProtoOAuthError.dpopUnavailable
            }
            return urlRequest
        }

        var (data, http) = try await sendPAR(makeRequest(nonce: nil))
        if let nonce = DPoPNonceChallenge.nonce(in: data, response: http) {
            (data, http) = try await sendPAR(makeRequest(nonce: nonce))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ATProtoOAuthError.pushedAuthorizationRequestFailed(
                "HTTP \(http.statusCode): \(String(data: data, encoding: .utf8) ?? "")")
        }
        let pushed: PushedAuthorizationResponse
        do {
            pushed = try JSONDecoder().decode(PushedAuthorizationResponse.self, from: data)
        } catch {
            throw ATProtoOAuthError.pushedAuthorizationRequestFailed("bad response: \(error)")
        }

        guard var components = URLComponents(url: authorizationEndpoint, resolvingAgainstBaseURL: false) else {
            throw ATProtoOAuthError.pushedAuthorizationRequestFailed("malformed authorization endpoint")
        }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID.absoluteString),
            URLQueryItem(name: "request_uri", value: pushed.requestURI),
        ]
        guard let authorizeURL = components.url else {
            throw ATProtoOAuthError.pushedAuthorizationRequestFailed("couldn't build the authorize URL")
        }
        return ATProtoOAuthRequest(
            authorizeURL: authorizeURL, state: state, codeVerifier: verifier, issuer: issuer,
            tokenEndpoint: tokenEndpoint)
    }

    /// Extracts and validates the authorization code from a completed browser session's callback
    /// URL against the `state` minted for `request`. Static and side-effect-free: pure URL
    /// parsing, mirroring `CloudflareOAuthClient.authorizationCode(from:matching:)`.
    ///
    /// The callback must also name the authorization server that was asked (`iss`, RFC 9207). Each
    /// atproto account can have its own server, so without this check one server could pass its
    /// code off as another's.
    ///
    /// Only `error=access_denied` throws `.callbackDenied`; any other `error` throws
    /// `.callbackError`, which the caller reports.
    public static func authorizationCode(from callbackURL: URL, matching request: ATProtoOAuthRequest) throws -> String {
        let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        guard let state = value("state"), state == request.state else {
            throw ATProtoOAuthError.stateMismatch
        }
        let issuer = value("iss")
        guard issuer == nil || issuer == request.issuer else { throw ATProtoOAuthError.issuerMismatch }
        if let error = value("error") {
            let description = value("error_description") ?? error
            guard error == "access_denied" else {
                throw ATProtoOAuthError.callbackError(errorCode: error, description: description)
            }
            throw ATProtoOAuthError.callbackDenied(description)
        }
        guard issuer != nil else { throw ATProtoOAuthError.issuerMismatch }
        guard let code = value("code"), !code.isEmpty else {
            throw ATProtoOAuthError.missingAuthorizationCode
        }
        return code
    }

    /// Exchanges `code` (from `authorizationCode(from:matching:)`) + the matching request's PKCE
    /// verifier for a DPoP-bound access token, proving possession of `dpopKeyPair` at the token
    /// endpoint (RFC 9449 §5) — the same key pair must sign every later resource-request proof and
    /// any future refresh, since the minted token's `cnf.jkt` binds to it.
    public func exchange(
        code: String,
        for request: ATProtoOAuthRequest,
        dpopKeyPair: DPoPKeyPair
    ) async throws -> ATProtoOAuthTokenResponse {
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "client_id", value: clientID.absoluteString),
            URLQueryItem(name: "code_verifier", value: request.codeVerifier),
        ]
        return try await postToken(form: form, tokenEndpoint: request.tokenEndpoint, dpopKeyPair: dpopKeyPair)
    }

    /// Exchanges a stored refresh token for a new DPoP-bound access token — no discovery, no PKCE,
    /// since those belong to the original interactive `pushAuthorizationRequest`/`exchange` already
    /// resolved once. atproto rotates refresh tokens per use: the returned response's
    /// `refreshToken` is what the caller must persist, never the one passed in here.
    ///
    /// A refused refresh token surfaces as `.sessionExpired`: run the full sign-in flow again. A
    /// server that can't be reached or has trouble of its own surfaces as `.network` or
    /// `.tokenExchangeFailed` instead, because the stored sign-in can still be good — a publish
    /// without a connection must not sign the owner out.
    public func refresh(
        refreshToken: String,
        tokenEndpoint: URL,
        dpopKeyPair: DPoPKeyPair
    ) async throws -> ATProtoOAuthTokenResponse {
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "client_id", value: clientID.absoluteString),
        ]
        let (data, http) = try await postForm(form, to: tokenEndpoint, dpopKeyPair: dpopKeyPair)
        // Only `invalid_grant` is about the refresh token (RFC 6749 §5.2). A 400 can also mean that
        // the server couldn't read this app's client metadata just now.
        if (400..<500).contains(http.statusCode),
           let refusal = try? JSONDecoder().decode(TokenRefusal.self, from: data), refusal.error == "invalid_grant" {
            throw ATProtoOAuthError.sessionExpired
        }
        return try Self.token(in: data, response: http)
    }

    /// Ends a sign-in on the server (RFC 7009), so its tokens stop working there too. Best-effort:
    /// the caller has forgotten the tokens either way, and they expire by themselves.
    public func revoke(token: String, revocationEndpoint: URL, dpopKeyPair: DPoPKeyPair) async {
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "client_id", value: clientID.absoluteString),
        ]
        _ = try? await postForm(form, to: revocationEndpoint, dpopKeyPair: dpopKeyPair)
    }

    private func postToken(
        form: URLComponents,
        tokenEndpoint: URL,
        dpopKeyPair: DPoPKeyPair
    ) async throws -> ATProtoOAuthTokenResponse {
        let (data, http) = try await postForm(form, to: tokenEndpoint, dpopKeyPair: dpopKeyPair)
        return try Self.token(in: data, response: http)
    }

    /// `form` as an `application/x-www-form-urlencoded` body. `URLComponents` leaves `+` alone,
    /// which a form decoder reads as a space, and a server's tokens and codes may contain one.
    private static func formBody(_ form: URLComponents) -> Data {
        Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
    }

    /// Shared POST for `exchange`/`refresh`/`revoke`: DPoP-proofs `form` against `tokenEndpoint`
    /// with the same nonce-retry-once behavior as `pushAuthorizationRequest`.
    private func postForm(
        _ form: URLComponents,
        to tokenEndpoint: URL,
        dpopKeyPair: DPoPKeyPair
    ) async throws -> (Data, HTTPURLResponse) {
        let bodyData = Self.formBody(form)

        func makeRequest(nonce: String?) throws -> URLRequest {
            var urlRequest = URLRequest(url: tokenEndpoint)
            urlRequest.httpMethod = "POST"
            urlRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = bodyData
            do {
                urlRequest.setValue(
                    try dpopKeyPair.proof(htm: "POST", htu: tokenEndpoint.absoluteString, nonce: nonce),
                    forHTTPHeaderField: "DPoP")
            } catch is DPoPError {
                throw ATProtoOAuthError.dpopUnavailable
            }
            return urlRequest
        }

        var (data, http) = try await sendToken(makeRequest(nonce: nil))
        if let nonce = DPoPNonceChallenge.nonce(in: data, response: http) {
            (data, http) = try await sendToken(makeRequest(nonce: nonce))
        }
        return (data, http)
    }

    private static func token(in data: Data, response http: HTTPURLResponse) throws -> ATProtoOAuthTokenResponse {
        guard (200..<300).contains(http.statusCode) else {
            throw ATProtoOAuthError.tokenExchangeFailed("HTTP \(http.statusCode): \(String(data: data, encoding: .utf8) ?? "")")
        }
        do {
            return try JSONDecoder().decode(ATProtoOAuthTokenResponse.self, from: data)
        } catch {
            throw ATProtoOAuthError.tokenExchangeFailed("bad response: \(error)")
        }
    }

    private func sendPAR(_ urlRequest: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport(urlRequest)
        } catch {
            try Task.checkCancellation()
            throw ATProtoOAuthError.network(error.localizedDescription)
        }
    }

    private func sendToken(_ urlRequest: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport(urlRequest)
        } catch {
            throw ATProtoOAuthError.network(error.localizedDescription)
        }
    }

    /// 32 random bytes, base64url-encoded (no padding) — well within RFC 7636's 43-128 char range.
    /// Mirrors `CloudflareOAuthClient.makeCodeVerifier()`/`SiteIndieAuthClient.makeCodeVerifier()`.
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

    #if canImport(CryptoKit)
    static func codeChallenge(for verifier: String) throws -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }
    #else
    static func codeChallenge(for verifier: String) throws -> String {
        // OAuth login only ever happens from the UI layer (`ASWebAuthenticationSession`), which
        // doesn't exist on Linux either — matches CloudflareOAuthClient.codeChallenge(for:)'s posture.
        throw ATProtoOAuthError.pushedAuthorizationRequestFailed("PKCE S256 challenge needs CryptoKit (Apple platforms only)")
    }
    #endif

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
