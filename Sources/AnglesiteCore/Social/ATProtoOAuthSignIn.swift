import Foundation

/// Drives one Bluesky sign-in from the handle the owner typed to a stored-ready
/// ``ATProtoOAuthSession``: find the account, find its authorization server, push the request,
/// present the server's page, and exchange the answer. The steps and their order are the data flow
/// in `docs/superpowers/specs/2026-08-20-atproto-oauth-dpop-par-design.md`.
///
/// Presentation is injected, the same seam as ``CloudflareOAuthSignIn``, so the sequence runs in
/// tests without `AuthenticationServices`. Nothing is stored here: a sign-in that is cancelled or
/// fails at any step leaves the site's current one alone.
public struct ATProtoOAuthSignIn: Sendable {
    /// Presents the authorization page (e.g. via `ASWebAuthenticationSession`) and returns the
    /// callback URL. Throws on cancel/failure.
    public typealias Presenter = @Sendable (_ authorizeURL: URL) async throws -> URL

    private let resolver: ATProtoIdentityResolver
    private let client: ATProtoOAuthClient
    private let metadataTransport: ATProtoOAuthClient.Transport?
    private let present: Presenter
    private let now: @Sendable () -> Date

    public init(
        resolver: ATProtoIdentityResolver = ATProtoIdentityResolver(),
        client: ATProtoOAuthClient = ATProtoOAuthClient(),
        metadataTransport: ATProtoOAuthClient.Transport? = nil,
        now: (@Sendable () -> Date)? = nil,
        present: @escaping Presenter
    ) {
        self.resolver = resolver
        self.client = client
        self.metadataTransport = metadataTransport
        self.now = now ?? { Date() }
        self.present = present
    }

    /// Signs in to the account named by `identifier`, a handle or DID as
    /// ``ATProtoIdentityResolver/normalizedIdentifier(_:)`` returns it.
    ///
    /// - Throws: ``ATProtoOAuthError``, or whatever the presenter threw (e.g. a user cancel).
    public func run(identifier: String) async throws -> ATProtoOAuthSession {
        let identity = try await resolver.resolve(identifier)
        let server = try await ATProtoAuthServerMetadata.discover(
            pdsURL: identity.pdsURL, transport: metadataTransport)
        // A new key for each sign-in: no token of an earlier one works with it, or the reverse.
        let key = DPoPKeyPair()
        let request = try await client.pushAuthorizationRequest(
            issuer: server.issuer, parEndpoint: server.parEndpoint,
            authorizationEndpoint: server.authorizationEndpoint, tokenEndpoint: server.tokenEndpoint,
            scope: ATProtoOAuthScope.requested, loginHint: identifier, dpopKeyPair: key)
        let callbackURL = try await present(request.authorizeURL)
        let code = try ATProtoOAuthClient.authorizationCode(from: callbackURL, matching: request)
        let response = try await client.exchange(code: code, for: request, dpopKeyPair: key)
        do {
            try Self.verify(response, for: identity)
        } catch {
            if let endpoint = server.revocationEndpoint {
                await client.revoke(
                    token: response.refreshToken ?? response.accessToken, revocationEndpoint: endpoint,
                    dpopKeyPair: key)
            }
            throw error
        }
        return ATProtoOAuthSession(
            did: identity.did, handle: identity.handle, pdsURL: identity.pdsURL, issuer: server.issuer,
            tokenEndpoint: server.tokenEndpoint, revocationEndpoint: server.revocationEndpoint,
            tokens: .init(response, dpopKey: key.persistedRepresentation, issuedAt: now()))
    }

    /// The checks the [atproto OAuth spec](https://atproto.com/specs/oauth) calls critical before a
    /// token is used. `sub` has to be the account that was looked up: its DID document named the
    /// server that is answering, so a match also proves the server speaks for that account. The
    /// owner can pick another account on the server's page, and then the site would post as someone
    /// the app hasn't checked.
    static func verify(_ response: ATProtoOAuthTokenResponse, for identity: ATProtoIdentity) throws {
        guard response.tokenType.lowercased() == "dpop" else {
            throw ATProtoOAuthError.tokenExchangeFailed("the token is of type \(response.tokenType)")
        }
        guard response.scope?.split(separator: " ").contains("atproto") == true else {
            throw ATProtoOAuthError.tokenExchangeFailed("the token lacks the atproto scope")
        }
        guard response.sub == identity.did else { throw ATProtoOAuthError.accountMismatch }
    }
}
