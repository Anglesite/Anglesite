import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The account fields the move assistant reads from a Mastodon server (#2671).
struct MastodonAccount: Decodable, Sendable, Equatable {
    /// One labelled value on the profile.
    struct Field: Decodable, Sendable, Equatable {
        let name: String
        let value: String
    }

    /// The owner's own text, as typed. The server sends it only to the account's owner; the
    /// top-level `note` and `fields` are the same text rendered as HTML.
    struct Source: Decodable, Sendable, Equatable {
        let note: String?
        let fields: [Field]?
    }

    /// The account this one moved to. A separate type, because a struct can't hold itself.
    struct MoveTarget: Decodable, Sendable, Equatable {
        let acct: String
        let uri: String?
        let url: String?
    }

    let id: String
    let username: String
    /// `name` for an account on the server that answered, `name@host` for any other.
    let acct: String
    /// The actor IRI. Servers older than Mastodon 4.2 leave it out.
    let uri: String?
    let url: String?
    let avatarStatic: String?
    let headerStatic: String?
    let source: Source?
    let moved: MoveTarget?

    /// Where to follow this account now: its new address if it moved. Mastodon refuses a follow of
    /// the old one (#2694).
    var followTarget: (acct: String, actor: String?) {
        moved.map { ($0.acct, $0.uri) } ?? (acct, uri)
    }

    enum CodingKeys: String, CodingKey {
        case id, username, acct, uri, url, source, moved
        case avatarStatic = "avatar_static"
        case headerStatic = "header_static"
    }
}

/// Failures from ``MastodonAccountClient``.
enum MastodonAccountError: Error, Equatable, Sendable {
    /// The server answered with a failure, or not at all (`status` 0). `body` is capped.
    case requestFailed(status: Int, body: String)
    /// The server doesn't let an app sign in, or isn't a Mastodon server.
    case signInNotOffered
    /// The answer wasn't the expected shape.
    case decodingFailed(String)
    /// The browser came back with an answer to some other request.
    case stateMismatch
    /// The owner, or the server, refused the sign-in.
    case denied
    /// The server's answer sent the app to another server. The sign-in must not go there.
    case leftServer
}

/// One sign-in attempt on a Mastodon server: the address to open, and what completes it.
struct MastodonSignInRequest: Sendable {
    /// Open this in a browser session that captures ``MastodonAccountClient/callbackScheme``.
    let authorizeURL: URL
    let state: String
    let codeVerifier: String
    let clientID: String
    let clientSecret: String
}

/// The app's sign-in on the old server. It can only read, and the app never writes it to disk or
/// to the Keychain: ``MastodonAccountClient/signOut(_:)`` ends it as soon as the account is read.
struct MastodonSession: Sendable {
    let accessToken: String
    let clientID: String
    let clientSecret: String
}

/// Reads the owner's old account on its Mastodon server: sign-in with OAuth, the profile, the list
/// of accounts it follows, and whether it has moved (#2671).
///
/// Every request goes to the one server that ``init(server:transport:)`` names. The owner's
/// password goes only to that server's own page, in the browser.
struct MastodonAccountClient: Sendable {
    /// Injection seam for tests, which answer with recorded responses.
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// The one permission the app asks for. It can't post, follow or change the account.
    static let scope = "read:accounts"
    /// The scheme the browser session captures, the app's own as in ``SiteIndieAuthAppAuth``.
    static let callbackScheme = SiteIndieAuthAppAuth.callbackScheme
    static let redirectURI = "\(callbackScheme)://mastodon-callback"
    /// The most accounts one page of the following list can hold.
    static let pageSize = 80
    /// Bounds a server that never stops sending `next` links. Mastodon stops a normal account at
    /// 7,500 follows, which is 94 pages.
    static let maximumPages = 500
    static let maximumResponseBytes = 4 * 1024 * 1024
    static let timeout: TimeInterval = 20

    private let server: URL
    private let transport: Transport

    /// - Parameters:
    ///   - server: The origin of the old account's server, such as `https://mastodon.social`.
    ///   - transport: Test seam; defaults to ``defaultTransport``.
    init(server: URL, transport: @escaping Transport = MastodonAccountClient.defaultTransport) {
        self.server = server
        self.transport = transport
    }

    /// The origin of the server that wrote `actor`, or `nil` when `actor` isn't an `https` address.
    ///
    /// The handle's own domain can't be used: `@you@example.com` may live on `social.example.com`.
    static func server(ofActor actor: String) -> URL? {
        guard let url = URL(string: actor), url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil
        else { return nil }
        var origin = URLComponents()
        origin.scheme = "https"
        origin.host = host
        origin.port = url.port
        return origin.url
    }

    /// The page on the old server where the owner starts the move. Mastodon has no API for it.
    var movePageURL: URL { server.appendingPathComponent("settings/migration") }

    // MARK: - Sign-in

    /// Registers the app on the server and prepares the page to open.
    ///
    /// - Throws: ``MastodonAccountError/signInNotOffered`` when the server refuses the
    ///   registration, ``MastodonAccountError/requestFailed(status:body:)`` when it can't be reached.
    func beginSignIn() async throws -> MastodonSignInRequest {
        struct App: Decodable {
            let clientID: String
            let clientSecret: String
            enum CodingKeys: String, CodingKey {
                case clientID = "client_id"
                case clientSecret = "client_secret"
            }
        }
        let app: App
        do {
            app = try await post("api/v1/apps", [
                ("client_name", "Anglesite"),
                ("redirect_uris", Self.redirectURI),
                ("scopes", Self.scope),
            ])
        } catch MastodonAccountError.requestFailed(let status, _) where (300..<500).contains(status) && status != 429 {
            throw MastodonAccountError.signInNotOffered
        } catch MastodonAccountError.decodingFailed {
            throw MastodonAccountError.signInNotOffered
        }
        let verifier = SiteIndieAuthClient.makeCodeVerifier()
        let state = SiteIndieAuthClient.makeState()
        var components = URLComponents(
            url: server.appendingPathComponent("oauth/authorize"), resolvingAgainstBaseURL: false)
        // Servers older than Mastodon 4.3 ignore the two PKCE fields.
        components?.percentEncodedQuery = Self.formEncoded([
            ("response_type", "code"),
            ("client_id", app.clientID),
            ("redirect_uri", Self.redirectURI),
            ("scope", Self.scope),
            ("state", state),
            ("code_challenge", try SiteIndieAuthClient.codeChallenge(for: verifier)),
            ("code_challenge_method", "S256"),
        ])
        guard let authorizeURL = components?.url else { throw MastodonAccountError.signInNotOffered }
        return MastodonSignInRequest(
            authorizeURL: authorizeURL, state: state, codeVerifier: verifier,
            clientID: app.clientID, clientSecret: app.clientSecret)
    }

    /// Turns the address the browser ended at into a sign-in.
    ///
    /// - Throws: ``MastodonAccountError/stateMismatch`` or ``MastodonAccountError/denied`` for an
    ///   answer that isn't this request's approval.
    func finishSignIn(callback: URL, for request: MastodonSignInRequest) async throws -> MastodonSession {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard callback.scheme?.lowercased() == Self.callbackScheme, value("state") == request.state else {
            throw MastodonAccountError.stateMismatch
        }
        guard let code = value("code"), !code.isEmpty else { throw MastodonAccountError.denied }
        struct Token: Decodable {
            let accessToken: String
            enum CodingKeys: String, CodingKey { case accessToken = "access_token" }
        }
        let token: Token = try await post("oauth/token", [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("client_id", request.clientID),
            ("client_secret", request.clientSecret),
            ("redirect_uri", Self.redirectURI),
            ("code_verifier", request.codeVerifier),
        ])
        guard Self.isSafeHeaderToken(token.accessToken) else {
            throw MastodonAccountError.decodingFailed("unusable access token")
        }
        return MastodonSession(
            accessToken: token.accessToken, clientID: request.clientID, clientSecret: request.clientSecret)
    }

    /// Ends the sign-in on the server, so the token stops working everywhere.
    func signOut(_ session: MastodonSession) async throws {
        _ = try await send(Self.form(server.appendingPathComponent("oauth/revoke"), [
            ("client_id", session.clientID),
            ("client_secret", session.clientSecret),
            ("token", session.accessToken),
        ]))
    }

    // MARK: - Reading

    /// The account that signed in, with the profile text as the owner typed it.
    func ownAccount(_ session: MastodonSession) async throws -> MastodonAccount {
        try await get(server.appendingPathComponent("api/v1/accounts/verify_credentials"), session: session)
    }

    /// Every account that `account` follows, in the server's order (newest first).
    ///
    /// - Throws: Any failed page. A partial list is never returned, because the accounts it left
    ///   out would be lost.
    func following(of account: MastodonAccount, _ session: MastodonSession) async throws -> [MastodonAccount] {
        var components = URLComponents(
            url: server.appendingPathComponent("api/v1/accounts/\(account.id)/following"),
            resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: String(Self.pageSize))]
        var next = components?.url
        var visited: Set<URL> = []
        var accounts: [MastodonAccount] = []
        while let url = next {
            guard visited.insert(url).inserted, visited.count <= Self.maximumPages else {
                throw MastodonAccountError.decodingFailed("the following list never ends")
            }
            let (data, http) = try await fetch(url, session: session)
            accounts += try Self.decode([MastodonAccount].self, from: data)
            next = try nextPage(in: http.value(forHTTPHeaderField: "Link"))
        }
        return accounts
    }

    /// The public record of `username` on this server. It needs no sign-in, so the app can watch
    /// for the move after it has signed out.
    func lookUp(username: String) async throws -> MastodonAccount {
        var components = URLComponents(
            url: server.appendingPathComponent("api/v1/accounts/lookup"), resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = Self.formEncoded([("acct", username)])
        guard let url = components?.url else { throw MastodonAccountError.decodingFailed("bad account name") }
        return try await get(url, session: nil)
    }

    /// Where to follow an account now, as this server knows it. The old server still has a record of
    /// each account that it follows, also when that account's own server is gone or answers only
    /// signed requests.
    ///
    /// - Returns: The handle with its host, the actor IRI if the server gives one, and whether the
    ///   account moved.
    func followTarget(ofAccount acct: String) async throws -> (handle: String, actor: String?, hasMoved: Bool) {
        let account = try await lookUp(username: acct)
        let target = account.followTarget
        let handle = target.acct.contains("@") ? target.acct : "\(target.acct)@\(server.host ?? "")"
        return (handle, target.actor, account.moved != nil)
    }

    // MARK: - Requests

    /// The `next` address of a paged answer. Only this server's own addresses count: the request
    /// carries the owner's sign-in.
    private func nextPage(in linkHeader: String?) throws -> URL? {
        guard let linkHeader,
              let href = MicropubEndpointDiscovery.href(rel: "next", inLinkHeader: linkHeader)
        else { return nil }
        guard let url = URL(string: href, relativeTo: server)?.absoluteURL, isOnServer(url) else {
            throw MastodonAccountError.leftServer
        }
        return url
    }

    private func isOnServer(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == server.host?.lowercased()
            && (url.port ?? 443) == (server.port ?? 443)
    }

    private func get<Value: Decodable>(_ url: URL, session: MastodonSession?) async throws -> Value {
        try Self.decode(Value.self, from: try await fetch(url, session: session).0)
    }

    private func post<Value: Decodable>(_ path: String, _ fields: [(String, String)]) async throws -> Value {
        try Self.decode(Value.self, from: try await send(Self.form(server.appendingPathComponent(path), fields)).0)
    }

    private func fetch(_ url: URL, session: MastodonSession?) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        // The move shows up in this answer, so a cached one would hide it.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let session { request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization") }
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = Self.timeout
        let data: Data, http: HTTPURLResponse
        do {
            (data, http) = try await transport(request)
        } catch let error as MastodonAccountError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw MastodonAccountError.requestFailed(status: 0, body: error.localizedDescription)
        }
        if let landed = http.url, !isOnServer(landed) { throw MastodonAccountError.leftServer }
        guard (200..<300).contains(http.statusCode) else {
            throw MastodonAccountError.requestFailed(
                status: http.statusCode, body: String(decoding: data.prefix(400), as: UTF8.self))
        }
        return (data, http)
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw MastodonAccountError.decodingFailed("\(error)")
        }
    }

    private static func form(_ url: URL, _ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(formEncoded(fields).utf8)
        return request
    }

    /// `URLComponents` leaves `+` as it is, and a form decoder reads that as a space.
    private static func formEncoded(_ fields: [(String, String)]) -> String {
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        return (form.percentEncodedQuery ?? "").replacing("+", with: "%2B")
    }

    /// RFC 6750's token characters, so a token from the network can't add a header line.
    private static func isSafeHeaderToken(_ token: String) -> Bool {
        token.wholeMatch(of: #/[A-Za-z0-9\-._~+/]+=*/#) != nil
    }

    private static let session = URLSession(
        configuration: CappedHTTPTransport.configuration(requestTimeout: timeout, resourceTimeout: 60),
        delegate: RefuseRedirects(), delegateQueue: nil)

    /// Hands a redirect back as the answer. Following one could send the sign-in to another server
    /// before ``send(_:)`` sees where it landed. The two forms are the ones that each platform's
    /// Foundation calls, as in ``MTAStsPublishing``.
    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        #if canImport(FoundationNetworking)
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
        #else
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
        #endif
    }

    /// Production transport: a session with no shared cache or cookies that follows no redirect and
    /// stops reading at ``maximumResponseBytes``.
    static let defaultTransport: Transport = { request in
        try await CappedHTTPTransport.fetch(
            request, session: session, cap: maximumResponseBytes,
            tooLarge: { MastodonAccountError.requestFailed(status: 0, body: "response too large (\($0) bytes)") })
    }
}
