import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The authorization server that signs people in to one PDS, and its endpoints: component 2 of
/// `docs/superpowers/specs/2026-08-20-atproto-oauth-dpop-par-design.md`.
public struct ATProtoAuthServerMetadata: Equatable, Sendable {
    /// The server's identity. The sign-in callback must carry the same value.
    public let issuer: String
    public let parEndpoint: URL
    public let authorizationEndpoint: URL
    public let tokenEndpoint: URL
    /// Where a sign-in can be ended, when the server offers it.
    public let revocationEndpoint: URL?

    /// `/.well-known/oauth-protected-resource` on the PDS.
    private struct ProtectedResource: Decodable {
        let authorizationServers: [String]

        enum CodingKeys: String, CodingKey { case authorizationServers = "authorization_servers" }
    }

    /// `/.well-known/oauth-authorization-server` on the authorization server (RFC 8414).
    private struct AuthorizationServer: Decodable {
        let issuer: String
        let pushedAuthorizationRequestEndpoint: String
        let authorizationEndpoint: String
        let tokenEndpoint: String
        let revocationEndpoint: String?
        let requirePushedAuthorizationRequests: Bool?
        let clientIDMetadataDocumentSupported: Bool?
        let authorizationResponseIssParameterSupported: Bool?
        let codeChallengeMethodsSupported: [String]?
        let dpopSigningAlgValuesSupported: [String]?
        let scopesSupported: [String]?

        enum CodingKeys: String, CodingKey {
            case issuer
            case pushedAuthorizationRequestEndpoint = "pushed_authorization_request_endpoint"
            case authorizationEndpoint = "authorization_endpoint"
            case tokenEndpoint = "token_endpoint"
            case revocationEndpoint = "revocation_endpoint"
            case requirePushedAuthorizationRequests = "require_pushed_authorization_requests"
            case clientIDMetadataDocumentSupported = "client_id_metadata_document_supported"
            case authorizationResponseIssParameterSupported = "authorization_response_iss_parameter_supported"
            case codeChallengeMethodsSupported = "code_challenge_methods_supported"
            case dpopSigningAlgValuesSupported = "dpop_signing_alg_values_supported"
            case scopesSupported = "scopes_supported"
        }

        /// The first requirement of the [atproto OAuth spec](https://atproto.com/specs/oauth) that
        /// this server doesn't meet, or `nil`. Each one is something the sign-in relies on: a
        /// server without the `iss` callback parameter, for one, can't be told from an impostor.
        var unmetRequirement: String? {
            if requirePushedAuthorizationRequests != true { return "require_pushed_authorization_requests" }
            if clientIDMetadataDocumentSupported != true { return "client_id_metadata_document_supported" }
            if authorizationResponseIssParameterSupported != true {
                return "authorization_response_iss_parameter_supported"
            }
            if codeChallengeMethodsSupported?.contains("S256") != true { return "code_challenge_methods_supported" }
            if dpopSigningAlgValuesSupported?.contains("ES256") != true { return "dpop_signing_alg_values_supported" }
            if scopesSupported?.contains("atproto") != true { return "scopes_supported" }
            return nil
        }
    }

    /// Finds the authorization server for the PDS at `pdsURL`.
    ///
    /// - Parameters:
    ///   - pdsURL: The account's server, from its DID document.
    ///   - transport: `nil` means production, which never follows a redirect.
    /// - Throws: ``ATProtoOAuthError/oauthUnsupported(_:)`` when the PDS or its authorization
    ///   server doesn't offer atproto OAuth, ``ATProtoOAuthError/network(_:)`` when either
    ///   couldn't be reached.
    public static func discover(
        pdsURL: URL, transport: ATProtoOAuthClient.Transport? = nil
    ) async throws -> ATProtoAuthServerMetadata {
        let transport = transport ?? ATProtoOAuthTransport.standard
        let resource: ProtectedResource = try await fetch(
            "/.well-known/oauth-protected-resource", from: pdsURL, transport: transport)
        // Exactly one, as a bare origin: with a choice of servers, there is no telling which one
        // speaks for the account.
        guard resource.authorizationServers.count == 1, let named = resource.authorizationServers.first,
              let issuerURL = ATProtoIdentityResolver.httpsOrigin(named)
        else { throw ATProtoOAuthError.oauthUnsupported("\(pdsURL.absoluteString) names no single authorization server") }

        let server: AuthorizationServer = try await fetch(
            "/.well-known/oauth-authorization-server", from: issuerURL, transport: transport)
        guard server.issuer == issuerURL.absoluteString else {
            throw ATProtoOAuthError.oauthUnsupported("\(issuerURL.absoluteString) says that it is \(server.issuer)")
        }
        if let unmet = server.unmetRequirement {
            throw ATProtoOAuthError.oauthUnsupported("\(server.issuer) doesn't meet \(unmet)")
        }
        guard let par = ATProtoIdentityResolver.httpsURL(server.pushedAuthorizationRequestEndpoint),
              let authorize = ATProtoIdentityResolver.httpsURL(server.authorizationEndpoint),
              let token = ATProtoIdentityResolver.httpsURL(server.tokenEndpoint)
        else { throw ATProtoOAuthError.oauthUnsupported("\(server.issuer) lists an endpoint that isn't usable") }
        return ATProtoAuthServerMetadata(
            issuer: server.issuer, parEndpoint: par, authorizationEndpoint: authorize, tokenEndpoint: token,
            revocationEndpoint: server.revocationEndpoint.flatMap(ATProtoIdentityResolver.httpsURL))
    }

    private static func fetch<Document: Decodable>(
        _ path: String, from origin: URL, transport: ATProtoOAuthClient.Transport
    ) async throws -> Document {
        guard let url = URL(string: path, relativeTo: origin)?.absoluteURL else {
            throw ATProtoOAuthError.oauthUnsupported("\(origin.absoluteString) isn't usable")
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await transport(request)
        } catch {
            try Task.checkCancellation()
            throw ATProtoOAuthError.network("\(url.host ?? "the server"): \(error.localizedDescription)")
        }
        guard http.statusCode < 500 else {
            throw ATProtoOAuthError.network("\(url.absoluteString) answered HTTP \(http.statusCode)")
        }
        // "HTTP 200 (not 2xx or redirect)", per the spec.
        guard http.statusCode == 200, let document = try? JSONDecoder().decode(Document.self, from: data) else {
            throw ATProtoOAuthError.oauthUnsupported("\(url.absoluteString) answered HTTP \(http.statusCode)")
        }
        return document
    }
}
