import Foundation
import Testing
@testable import AnglesiteCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("Mastodon account client (#2671)")
struct MastodonAccountClientTests {
    private let world = MastodonMoveWorld()
    private var client: MastodonAccountClient {
        MastodonAccountClient(server: URL(string: "https://mastodon.example")!, transport: world.transport)
    }

    private func callback(_ request: MastodonSignInRequest, code: String? = "abc", state: String? = nil) -> URL {
        var components = URLComponents(string: MastodonAccountClient.redirectURI)!
        components.queryItems = [URLQueryItem(name: "state", value: state ?? request.state)]
            + (code.map { [URLQueryItem(name: "code", value: $0)] } ?? [URLQueryItem(name: "error", value: "access_denied")])
        return components.url!
    }

    private func signIn() async throws -> MastodonSession {
        let request = try await client.beginSignIn()
        return try await client.finishSignIn(callback: callback(request), for: request)
    }

    @Test("asks for the read-only permission, and proves that the same app finishes the sign-in")
    func signInAsksForReadOnly() async throws {
        let request = try await client.beginSignIn()
        let register = try #require(world.requests(to: "/api/v1/apps").first)
        #expect(MastodonMoveWorld.form(register)["scopes"] == "read:accounts")
        #expect(MastodonMoveWorld.form(register)["redirect_uris"] == "io.dwk.anglesite://mastodon-callback")

        let items = try #require(URLComponents(url: request.authorizeURL, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }) { $1 }
        #expect(request.authorizeURL.host == "mastodon.example")
        #expect(request.authorizeURL.path == "/oauth/authorize")
        #expect(query["scope"] == "read:accounts")
        #expect(query["state"] == request.state)
        #expect(query["code_challenge_method"] == "S256")
        #expect(query["code_challenge"] == (try SiteIndieAuthClient.codeChallenge(for: request.codeVerifier)))

        let session = try await client.finishSignIn(callback: callback(request), for: request)
        #expect(session.accessToken == MastodonMoveWorld.accessToken)
        let exchange = MastodonMoveWorld.form(try #require(world.requests(to: "/oauth/token").first))
        #expect(exchange["code"] == "abc")
        #expect(exchange["code_verifier"] == request.codeVerifier)
    }

    @Test("refuses an answer to some other request, and a refusal")
    func refusesWrongCallback() async throws {
        let request = try await client.beginSignIn()
        await #expect(throws: MastodonAccountError.stateMismatch) {
            try await client.finishSignIn(callback: callback(request, state: "other"), for: request)
        }
        await #expect(throws: MastodonAccountError.stateMismatch) {
            try await client.finishSignIn(
                callback: URL(string: "https://evil.example/?code=a&state=\(request.state)")!, for: request)
        }
        await #expect(throws: MastodonAccountError.denied) {
            try await client.finishSignIn(callback: callback(request, code: nil), for: request)
        }
        #expect(world.requests(to: "/oauth/token").isEmpty)
    }

    @Test("a server that lets no app in is told apart from one that doesn't answer")
    func signInNotOffered() async throws {
        world.state.allowsApps = false
        await #expect(throws: MastodonAccountError.signInNotOffered) { try await client.beginSignIn() }

        let offline = MastodonAccountClient(server: URL(string: "https://mastodon.example")!) { _ in
            throw URLError(.notConnectedToInternet)
        }
        await #expect {
            try await offline.beginSignIn()
        } throws: { error in
            guard case MastodonAccountError.requestFailed(status: 0, _) = error else { return false }
            return true
        }
    }

    @Test("reads every page of the following list, with the addresses exactly as the server writes them")
    func followingReadsEveryPage() async throws {
        let session = try await signIn()
        let accounts = try await client.following(of: client.ownAccount(session), session)
        #expect(accounts.map(\.acct) == ["bo@social.example", "cy", "di@other.example"])
        #expect(accounts.last?.uri == "https://other.example/u/di")
    }

    @Test("never sends the sign-in to another server, whatever the list's next link says")
    func followingStaysOnTheServer() async throws {
        world.state.foreignNextPage = "https://evil.example/api/v1/accounts/1/following"
        let session = try await signIn()
        let account = try await client.ownAccount(session)
        await #expect(throws: MastodonAccountError.leftServer) {
            try await client.following(of: account, session)
        }
        #expect(!world.requests.contains { $0.url?.host == "evil.example" })
    }

    @Test("a list whose pages repeat ends with an error, not with half a list")
    func followingEndsOnRepeatedPage() async throws {
        world.state.foreignNextPage = "https://mastodon.example/api/v1/accounts/1/following?limit=80"
        let session = try await signIn()
        let account = try await client.ownAccount(session)
        await #expect(throws: MastodonAccountError.self) { try await client.following(of: account, session) }
    }

    @Test("signing out revokes the token")
    func signOutRevokes() async throws {
        try await client.signOut(signIn())
        let form = MastodonMoveWorld.form(try #require(world.requests(to: "/oauth/revoke").first))
        #expect(form == ["client_id": "client", "client_secret": "secret", "token": MastodonMoveWorld.accessToken])
    }

    @Test("a token that could add a header line is refused")
    func refusesUnsafeToken() async throws {
        let request = try await client.beginSignIn()
        let bad = MastodonAccountClient(server: URL(string: "https://mastodon.example")!) { request in
            (Data(#"{"access_token":"a\r\nX-Other: 1"}"#.utf8),
             HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        await #expect(throws: MastodonAccountError.self) {
            try await bad.finishSignIn(callback: callback(request), for: request)
        }
    }

    @Test("the server comes from the account's own address, never from an address that isn't https")
    func serverOfActor() {
        #expect(MastodonAccountClient.server(ofActor: "https://social.example.com/users/amy")
            == URL(string: "https://social.example.com"))
        #expect(MastodonAccountClient.server(ofActor: "https://social.example.com:8443/users/amy")
            == URL(string: "https://social.example.com:8443"))
        for address in ["http://social.example.com/users/amy", "https://me@social.example.com/users/amy", "acct:amy", ""] {
            #expect(MastodonAccountClient.server(ofActor: address) == nil)
        }
        #expect(client.movePageURL == URL(string: "https://mastodon.example/settings/migration"))
    }
}
