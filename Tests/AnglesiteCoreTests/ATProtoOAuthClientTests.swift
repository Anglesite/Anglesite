import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteCore

/// Tests `ATProtoOAuthClient`'s DPoP/PAR mechanics — pushed authorization request construction,
/// DPoP proof/nonce-retry handling, callback validation, and token exchange/refresh — all against
/// an injected `Transport`, no real network. Mirrors `CloudflareOAuthClientTests`/
/// `SiteIndieAuthClientTests`' style. Every endpoint here is passed in already-resolved;
/// `ATProtoOAuthSignInTests` covers the lookup and discovery that find them.
@Suite(.serialized)
struct ATProtoOAuthClientTests {
    private let issuer = "https://pds.example"
    private let parEndpoint = URL(string: "https://pds.example/oauth/par")!
    private let authorizationEndpoint = URL(string: "https://pds.example/oauth/authorize")!
    private let tokenEndpoint = URL(string: "https://pds.example/oauth/token")!
    private let clientID = URL(string: "https://auth.anglesite.dwk.io/atproto/client-metadata.json")!
    private let redirectURI = ATProtoOAuthConfiguration.redirectURI

    private func response(_ code: Int, url: URL, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)!
    }

    private func base64urlDecode(_ segment: String) -> Data {
        var base64 = segment.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return Data(base64Encoded: base64) ?? Data()
    }

    private func jsonSegment(_ segment: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: base64urlDecode(segment))) as? [String: Any] ?? [:]
    }

    private func dpopClaims(from request: URLRequest) -> [String: Any] {
        guard let proof = request.value(forHTTPHeaderField: "DPoP") else { return [:] }
        let segments = proof.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3 else { return [:] }
        return jsonSegment(String(segments[1]))
    }

    private func makeClient(transport: @escaping ATProtoOAuthClient.Transport) -> ATProtoOAuthClient {
        ATProtoOAuthClient(clientID: clientID, redirectURI: redirectURI, transport: transport)
    }

    // MARK: Pushed Authorization Request

    /// Parses a `application/x-www-form-urlencoded` body the same way the production code builds
    /// it (`URLComponents.percentEncodedQuery`), so assertions compare decoded values rather than
    /// hand-rolling percent-encoding themselves.
    private func formValues(_ body: String?) -> [String: String] {
        var components = URLComponents()
        components.percentEncodedQuery = body
        var result: [String: String] = [:]
        for item in components.queryItems ?? [] { result[item.name] = item.value }
        return result
    }

    @Test("pushAuthorizationRequest posts a DPoP-proofed PAR body and builds the authorize URL from request_uri")
    func pushBuildsAuthorizeURL() async throws {
        let capturedBody = LockedValue<String?>(nil)
        let capturedRequest = LockedValue<URLRequest?>(nil)
        let client = makeClient { req in
            capturedRequest.value = req
            capturedBody.value = req.httpBody.flatMap { String(data: $0, encoding: .utf8) }
            let body = #"{"request_uri":"urn:ietf:params:oauth:request_uri:abc123","expires_in":300}"#
            return (Data(body.utf8), self.response(200, url: self.parEndpoint))
        }
        let request = try await client.pushAuthorizationRequest(
            issuer: issuer, parEndpoint: parEndpoint, authorizationEndpoint: authorizationEndpoint,
            tokenEndpoint: tokenEndpoint, scope: ATProtoOAuthScope.requested, loginHint: "alice.example.com",
            dpopKeyPair: DPoPKeyPair())

        #expect(capturedRequest.value?.url == parEndpoint)
        #expect(capturedRequest.value?.httpMethod == "POST")
        let form = formValues(capturedBody.value)
        #expect(form["response_type"] == "code")
        #expect(form["client_id"] == clientID.absoluteString)
        #expect(form["redirect_uri"] == redirectURI.absoluteString)
        // The granular scope carries `?`, `&`, `=`, `*` and `/` inside one form value; an unescaped
        // `&` or `=` would split it into bogus form fields on the server (#2347).
        #expect(form["scope"] == ATProtoOAuthScope.requested)
        #expect(capturedBody.value?.contains("action=update") == false)
        #expect(form["login_hint"] == "alice.example.com")
        #expect(form["code_challenge_method"] == "S256")
        #expect(form["code_challenge"]?.isEmpty == false)
        #expect(form["state"]?.isEmpty == false)

        let items = URLComponents(url: request.authorizeURL, resolvingAgainstBaseURL: false)!.queryItems!
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        #expect(request.authorizeURL.host == "pds.example")
        #expect(request.authorizeURL.path == "/oauth/authorize")
        #expect(items.count == 2) // only client_id + request_uri, per the PAR spec
        #expect(value("client_id") == clientID.absoluteString)
        #expect(value("request_uri") == "urn:ietf:params:oauth:request_uri:abc123")
    }

    @Test("the PAR request's DPoP proof binds htm/htu to the PAR endpoint, with no ath claim")
    func pushDPoPProofBindsToPAREndpoint() async throws {
        let capturedRequest = LockedValue<URLRequest?>(nil)
        let client = makeClient { req in
            capturedRequest.value = req
            let body = #"{"request_uri":"urn:x","expires_in":300}"#
            return (Data(body.utf8), self.response(200, url: self.parEndpoint))
        }
        _ = try await client.pushAuthorizationRequest(
            issuer: issuer, parEndpoint: parEndpoint, authorizationEndpoint: authorizationEndpoint,
            tokenEndpoint: tokenEndpoint, scope: "atproto", loginHint: nil, dpopKeyPair: DPoPKeyPair())

        let claims = dpopClaims(from: try #require(capturedRequest.value))
        #expect(claims["htm"] as? String == "POST")
        #expect(claims["htu"] as? String == parEndpoint.absoluteString)
        #expect(claims["ath"] == nil)
        #expect(claims["nonce"] == nil)
    }

    @Test("a use_dpop_nonce challenge on PAR retries once with the echoed nonce")
    func pushRetriesOnceOnNonceChallenge() async throws {
        let attempts = LockedValue(0)
        let client = makeClient { req in
            attempts.withLock { $0 += 1 }
            if attempts.value == 1 {
                let body = #"{"error":"use_dpop_nonce"}"#
                return (Data(body.utf8), self.response(400, url: self.parEndpoint, headers: ["DPoP-Nonce": "server-nonce-1"]))
            }
            let claims = self.dpopClaims(from: req)
            #expect(claims["nonce"] as? String == "server-nonce-1")
            let body = #"{"request_uri":"urn:x","expires_in":300}"#
            return (Data(body.utf8), self.response(200, url: self.parEndpoint))
        }
        let request = try await client.pushAuthorizationRequest(
            issuer: issuer, parEndpoint: parEndpoint, authorizationEndpoint: authorizationEndpoint,
            tokenEndpoint: tokenEndpoint, scope: "atproto", loginHint: nil, dpopKeyPair: DPoPKeyPair())

        #expect(attempts.value == 2)
        #expect(URLComponents(url: request.authorizeURL, resolvingAgainstBaseURL: false)!
            .queryItems!.first { $0.name == "request_uri" }?.value == "urn:x")
    }

    @Test("a second nonce challenge is not retried again and surfaces as .pushedAuthorizationRequestFailed")
    func pushDoesNotRetryTwice() async {
        let attempts = LockedValue(0)
        let client = makeClient { _ in
            attempts.withLock { $0 += 1 }
            let body = #"{"error":"use_dpop_nonce"}"#
            return (Data(body.utf8), self.response(400, url: self.parEndpoint, headers: ["DPoP-Nonce": "nonce-\(attempts.value)"]))
        }
        await #expect(throws: ATProtoOAuthError.self) {
            _ = try await client.pushAuthorizationRequest(
                issuer: issuer, parEndpoint: parEndpoint, authorizationEndpoint: authorizationEndpoint,
                tokenEndpoint: tokenEndpoint, scope: "atproto", loginHint: nil, dpopKeyPair: DPoPKeyPair())
        }
        #expect(attempts.value == 2)
    }

    @Test("a non-2xx PAR response throws .pushedAuthorizationRequestFailed")
    func pushHTTPFailure() async {
        let client = makeClient { _ in (Data("bad".utf8), self.response(500, url: self.parEndpoint)) }
        await #expect(throws: ATProtoOAuthError.self) {
            _ = try await client.pushAuthorizationRequest(
                issuer: issuer, parEndpoint: parEndpoint, authorizationEndpoint: authorizationEndpoint,
                tokenEndpoint: tokenEndpoint, scope: "atproto", loginHint: nil, dpopKeyPair: DPoPKeyPair())
        }
    }

    @Test("an undecodable PAR response throws .pushedAuthorizationRequestFailed")
    func pushBadJSON() async {
        let client = makeClient { _ in (Data("not json".utf8), self.response(200, url: self.parEndpoint)) }
        await #expect(throws: ATProtoOAuthError.self) {
            _ = try await client.pushAuthorizationRequest(
                issuer: issuer, parEndpoint: parEndpoint, authorizationEndpoint: authorizationEndpoint,
                tokenEndpoint: tokenEndpoint, scope: "atproto", loginHint: nil, dpopKeyPair: DPoPKeyPair())
        }
    }

    // MARK: Callback validation (pure, no network)

    private func makeRequest(state: String = "abc123") -> ATProtoOAuthRequest {
        ATProtoOAuthRequest(
            authorizeURL: authorizationEndpoint, state: state, codeVerifier: "verifier", issuer: issuer,
            tokenEndpoint: tokenEndpoint)
    }

    @Test("a matching state yields the code")
    func callbackMatchingState() throws {
        let request = makeRequest()
        let callback = URL(string: "https://auth.anglesite.dwk.io/atproto-callback?code=xyz&state=abc123&iss=https%3A%2F%2Fpds.example")!
        #expect(try ATProtoOAuthClient.authorizationCode(from: callback, matching: request) == "xyz")
    }

    @Test("a mismatched state throws .stateMismatch, never returns the code")
    func callbackMismatchedState() {
        let request = makeRequest()
        let callback = URL(string: "https://auth.anglesite.dwk.io/atproto-callback?code=xyz&state=WRONG")!
        #expect(throws: ATProtoOAuthError.stateMismatch) {
            _ = try ATProtoOAuthClient.authorizationCode(from: callback, matching: request)
        }
    }

    @Test("an error query param throws .callbackDenied when the state matches")
    func callbackDenied() {
        let request = makeRequest()
        let callback = URL(string: "https://auth.anglesite.dwk.io/atproto-callback?error=access_denied&state=abc123")!
        #expect(throws: ATProtoOAuthError.callbackDenied("access_denied")) {
            _ = try ATProtoOAuthClient.authorizationCode(from: callback, matching: request)
        }
    }

    @Test("any other error throws .callbackError with the code, so the app can report it")
    func callbackError() {
        let request = makeRequest()
        let callback = URL(string: "https://auth.anglesite.dwk.io/atproto-callback?error=invalid_scope&error_description=Bad%20scope&state=abc123")!
        #expect(throws: ATProtoOAuthError.callbackError(errorCode: "invalid_scope", description: "Bad scope")) {
            _ = try ATProtoOAuthClient.authorizationCode(from: callback, matching: request)
        }
    }

    @Test("an error query param with a non-matching state throws .stateMismatch, not .callbackDenied")
    func callbackErrorWithMismatchedStateIsStateMismatch() {
        let request = makeRequest()
        let callback = URL(string: "https://auth.anglesite.dwk.io/atproto-callback?error=access_denied&state=WRONG")!
        #expect(throws: ATProtoOAuthError.stateMismatch) {
            _ = try ATProtoOAuthClient.authorizationCode(from: callback, matching: request)
        }
    }

    @Test("a matching state but missing code throws .missingAuthorizationCode")
    func callbackMissingCode() {
        let request = makeRequest()
        let callback = URL(string: "https://auth.anglesite.dwk.io/atproto-callback?state=abc123&iss=https%3A%2F%2Fpds.example")!
        #expect(throws: ATProtoOAuthError.missingAuthorizationCode) {
            _ = try ATProtoOAuthClient.authorizationCode(from: callback, matching: request)
        }
    }

    /// Mix-up defence (RFC 9207): each account can have its own server, so the answer has to say
    /// which one it is from.
    @Test("a callback from another server, or from an unnamed one, never yields the code",
          arguments: ["&iss=https%3A%2F%2Fevil.example", ""])
    func callbackIssuerMismatch(issuerQuery: String) throws {
        let request = makeRequest()
        let callback = try #require(
            URL(string: "https://auth.anglesite.dwk.io/atproto-callback?code=xyz&state=abc123\(issuerQuery)"))
        #expect(throws: ATProtoOAuthError.issuerMismatch) {
            _ = try ATProtoOAuthClient.authorizationCode(from: callback, matching: request)
        }
    }

    // MARK: Token exchange

    @Test("exchange posts the PKCE verifier and a DPoP proof, decoding the token")
    func exchangeParsesToken() async throws {
        let request = ATProtoOAuthRequest(
            authorizeURL: authorizationEndpoint, state: "abc123", codeVerifier: "verifier", issuer: issuer,
            tokenEndpoint: tokenEndpoint)
        let capturedBody = LockedValue<String?>(nil)
        let capturedRequest = LockedValue<URLRequest?>(nil)
        let transportCallCount = LockedValue(0)
        let client = makeClient { req in
            transportCallCount.withLock { $0 += 1 }
            capturedRequest.value = req
            #expect(req.url == tokenEndpoint)
            #expect(req.httpMethod == "POST")
            capturedBody.value = req.httpBody.flatMap { String(data: $0, encoding: .utf8) }
            let body = #"{"access_token":"tok-123","token_type":"DPoP","expires_in":3600,"refresh_token":"refresh-abc"}"#
            return (Data(body.utf8), self.response(200, url: tokenEndpoint))
        }
        let token = try await client.exchange(code: "auth-code", for: request, dpopKeyPair: DPoPKeyPair())

        #expect(token.accessToken == "tok-123")
        #expect(token.tokenType == "DPoP")
        #expect(token.expiresIn == 3600)
        #expect(token.refreshToken == "refresh-abc")
        #expect(capturedBody.value?.contains("code_verifier=verifier") == true)
        #expect(capturedBody.value?.contains("code=auth-code") == true)
        #expect(capturedBody.value?.contains("grant_type=authorization_code") == true)
        #expect(capturedBody.value?.contains("redirect_uri=") == true)
        #expect(transportCallCount.value == 1)

        let claims = dpopClaims(from: try #require(capturedRequest.value))
        #expect(claims["htm"] as? String == "POST")
        #expect(claims["htu"] as? String == tokenEndpoint.absoluteString)
        #expect(claims["ath"] == nil) // no access token exists yet at exchange time
    }

    @Test("a use_dpop_nonce challenge on exchange retries once with the echoed nonce")
    func exchangeRetriesOnceOnNonceChallenge() async throws {
        let request = makeRequest()
        let attempts = LockedValue(0)
        let client = makeClient { req in
            attempts.withLock { $0 += 1 }
            if attempts.value == 1 {
                let body = #"{"error":"use_dpop_nonce"}"#
                return (Data(body.utf8), self.response(400, url: tokenEndpoint, headers: ["DPoP-Nonce": "nonce-1"]))
            }
            let claims = self.dpopClaims(from: req)
            #expect(claims["nonce"] as? String == "nonce-1")
            let body = #"{"access_token":"tok","token_type":"DPoP"}"#
            return (Data(body.utf8), self.response(200, url: tokenEndpoint))
        }
        let token = try await client.exchange(code: "auth-code", for: request, dpopKeyPair: DPoPKeyPair())
        #expect(attempts.value == 2)
        #expect(token.accessToken == "tok")
    }

    @Test("a non-2xx exchange response throws .tokenExchangeFailed")
    func exchangeHTTPFailure() async {
        let request = makeRequest()
        let client = makeClient { _ in (Data("bad code".utf8), self.response(400, url: tokenEndpoint)) }
        await #expect(throws: ATProtoOAuthError.self) {
            _ = try await client.exchange(code: "auth-code", for: request, dpopKeyPair: DPoPKeyPair())
        }
    }

    @Test("an undecodable exchange response throws .tokenExchangeFailed")
    func exchangeBadJSON() async {
        let request = makeRequest()
        let client = makeClient { _ in (Data("not json".utf8), self.response(200, url: tokenEndpoint)) }
        await #expect(throws: ATProtoOAuthError.self) {
            _ = try await client.exchange(code: "auth-code", for: request, dpopKeyPair: DPoPKeyPair())
        }
    }

    // MARK: Refresh

    @Test("refresh posts grant_type=refresh_token with a DPoP proof and decodes the rotated token")
    func refreshPostsGrantType() async throws {
        let capturedBody = LockedValue<String?>(nil)
        let client = makeClient { req in
            capturedBody.value = req.httpBody.flatMap { String(data: $0, encoding: .utf8) }
            let body = #"{"access_token":"new-tok","token_type":"DPoP","expires_in":3600,"refresh_token":"new-refresh"}"#
            return (Data(body.utf8), self.response(200, url: tokenEndpoint))
        }
        let token = try await client.refresh(refreshToken: "old-refresh", tokenEndpoint: tokenEndpoint, dpopKeyPair: DPoPKeyPair())

        #expect(token.accessToken == "new-tok")
        // atproto rotates refresh tokens per use — the caller must persist the *new* one, never
        // the one that was just consumed.
        #expect(token.refreshToken == "new-refresh")
        #expect(capturedBody.value?.contains("grant_type=refresh_token") == true)
        #expect(capturedBody.value?.contains("refresh_token=old-refresh") == true)
    }

    @Test("a refused refresh token throws .sessionExpired, not .tokenExchangeFailed")
    func refusedRefreshIsSessionExpired() async {
        let client = makeClient { _ in
            (Data(#"{"error":"invalid_grant"}"#.utf8), self.response(400, url: tokenEndpoint))
        }
        await #expect(throws: ATProtoOAuthError.sessionExpired) {
            _ = try await client.refresh(refreshToken: "old", tokenEndpoint: tokenEndpoint, dpopKeyPair: DPoPKeyPair())
        }
    }

    /// Signing the owner out for any of these would throw away a sign-in that still works.
    @Test("a refresh that fails for another reason isn't .sessionExpired")
    func otherRefreshFailures() async {
        func refresh(_ transport: @escaping ATProtoOAuthClient.Transport) async -> ATProtoOAuthError? {
            do {
                _ = try await makeClient(transport: transport)
                    .refresh(refreshToken: "old", tokenEndpoint: tokenEndpoint, dpopKeyPair: DPoPKeyPair())
                return nil
            } catch {
                return error as? ATProtoOAuthError
            }
        }
        guard case .network = await refresh({ _ in throw URLError(.notConnectedToInternet) }) else {
            Issue.record("offline should be .network")
            return
        }
        let bodies: [(Int, String)] = [(500, "oops"), (400, #"{"error":"invalid_client_metadata"}"#), (400, "")]
        for (status, body) in bodies {
            let error = await refresh { _ in (Data(body.utf8), self.response(status, url: self.tokenEndpoint)) }
            guard case .tokenExchangeFailed = error else {
                Issue.record("HTTP \(status) \(body) gave \(String(describing: error))")
                continue
            }
        }
    }

    @Test("a + in a token reaches the server as a +, not as a space")
    func formEscapesPlus() async throws {
        let capturedBody = LockedValue<String?>(nil)
        let client = makeClient { req in
            capturedBody.value = req.httpBody.flatMap { String(data: $0, encoding: .utf8) }
            return (Data(#"{"access_token":"t","token_type":"DPoP"}"#.utf8), self.response(200, url: tokenEndpoint))
        }
        _ = try await client.refresh(refreshToken: "a+b/c=", tokenEndpoint: tokenEndpoint, dpopKeyPair: DPoPKeyPair())
        #expect(capturedBody.value?.contains("+") == false)
        #expect(formValues(capturedBody.value)["refresh_token"] == "a+b/c=")
    }
}
