import Foundation
@testable import AnglesiteCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The two servers in a move from Mastodon (#2671), answering from recorded shapes: the old server
/// `mastodon.example` with the account `amy`, and the owner's live site `site.example`. It never
/// opens a connection, and it records every request.
final class MastodonMoveWorld: @unchecked Sendable {
    static let oldActor = "https://mastodon.example/users/amy"
    static let siteActor = "https://site.example/users/site"
    static let siteHandle = "@site.example@site.example"
    static let publishToken = "publish-token"
    static let accessToken = "old-account-token"
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])

    /// What the two servers know. Tests change it between requests.
    struct State {
        /// `acct` and actor IRI of the accounts that `amy` follows, in pages.
        var following: [[(acct: String, actor: String)]] = [
            [("bo@social.example", "https://social.example/users/bo"), ("cy", "https://mastodon.example/users/cy")],
            [("di@other.example", "https://other.example/u/di")],
        ]
        /// Accounts that `amy` follows and that moved: the old actor, and the new `acct` and actor.
        var moves: [String: (acct: String, actor: String)] = [:]
        /// The accounts that list their old address, as they must. Without this, a move isn't proven.
        var listsOldAddress = true
        /// Actors that nobody can read without a signed request, or whose server is gone.
        var unreadable: Set<String> = []
        /// The old server's records of other accounts: the handle, and the actor. `moves` applies.
        var records: [String: String] = [:]
        /// Whether the old server is from before Mastodon 4.2, which gives no actor addresses.
        var recordsHaveActors = true
        var signedInAs = "amy"
        var allowsApps = true
        var allowsLookup = true
        /// Whether the old account's actor answers a request that isn't signed.
        var allowsActorFetch = true
        /// Where the old account moved to, as its server says.
        var movedTo: String?
        /// The live site's `alsoKnownAs`.
        var alsoKnownAs: [String] = []
        var siteFollowing: [String] = []
        var siteFollowers = 3
        var siteAnswers = true
        var acceptsPublishToken = true
        /// The status for each follow, by target; 202 for any other. 0 means that no answer came.
        var followStatus: [String: Int] = [:]
        /// An absolute `next` address in place of the following list's second page.
        var foreignNextPage: String?
        var revokeStatus = 200
        /// Accounts found by handle, for a list from a file.
        var webfinger: [String: String] = [:]
        /// The number of lookups by handle before the connection drops. The site itself still answers.
        var lookupsBeforeDrop: Int?
    }

    private let lock = NSLock()
    private var current = State()
    private var recorded: [URLRequest] = []

    var state: State {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    /// The targets of every follow that reached the site, in order.
    var follows: [String] {
        requests.filter { $0.url?.path == "/users/site/outbox" && $0.httpMethod == "POST" }.compactMap {
            let body = $0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            return body?["type"] as? String == "Follow" ? body?["object"] as? String : nil
        }
    }

    func requests(to path: String) -> [URLRequest] { requests.filter { $0.url?.path == path } }

    static func form(_ request: URLRequest) -> [String: String] {
        var components = URLComponents()
        components.percentEncodedQuery = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
    }

    var transport: MastodonAccountClient.Transport {
        { request in
            let (status, body, headers) = self.lock.withLock { () -> (Int, Data, [String: String]) in
                self.recorded.append(request)
                if let left = self.current.lookupsBeforeDrop, request.url?.host != "site.example" {
                    guard left > 0 else { return (0, Data(), [:]) }
                    self.current.lookupsBeforeDrop = left - 1
                }
                return Self.answer(request, self.current)
            }
            guard status != 0 else { throw URLError(.networkConnectionLost) }
            return (body, HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
    }

    private static func json(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value) }

    private static func answer(_ request: URLRequest, _ state: State) -> (Int, Data, [String: String]) {
        let url = request.url!
        let query = Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        ) { $1 }
        func ok(_ value: Any, _ headers: [String: String] = [:]) -> (Int, Data, [String: String]) {
            (200, json(value), headers)
        }
        let notFound = (404, Data("{}".utf8), [String: String]())

        if url.path == "/.well-known/webfinger" {
            let known = [
                "acct:amy@mastodon.example": oldActor,
                "acct:site.example@site.example": siteActor,
            ].merging(state.webfinger) { $1 }
            guard state.siteAnswers || url.host != "site.example", let actor = known[query["resource"] ?? ""]
            else { return notFound }
            return ok(["links": [["rel": "self", "type": "application/activity+json", "href": actor]]])
        }
        if state.unreadable.contains(url.absoluteString) { return (401, Data("{}".utf8), [:]) }
        if let move = state.moves[url.absoluteString] {
            return ok(["id": url.absoluteString, "movedTo": move.actor])
        }
        if let move = state.moves.first(where: { $0.value.actor == url.absoluteString }) {
            return ok(["id": url.absoluteString, "alsoKnownAs": state.listsOldAddress ? [move.key] : []])
        }
        return url.host == "site.example"
            ? siteAnswer(request, url, state, ok: { ok($0) }, notFound: notFound)
            : oldServerAnswer(request, url, query, state, ok: ok, notFound: notFound)
    }

    private static func siteAnswer(
        _ request: URLRequest, _ url: URL, _ state: State, ok: (Any) -> (Int, Data, [String: String]),
        notFound: (Int, Data, [String: String])
    ) -> (Int, Data, [String: String]) {
        guard state.siteAnswers else { return (0, Data(), [:]) }
        let isOwner = state.acceptsPublishToken
            && request.value(forHTTPHeaderField: "Authorization") == "Bearer \(publishToken)"
        switch url.path {
        case "/users/site":
            return ok([
                "id": siteActor, "inbox": "\(siteActor)/inbox", "publicKey": ["publicKeyPem": "PEM"],
                "alsoKnownAs": state.alsoKnownAs,
            ])
        case "/users/site/followers":
            return ok(["totalItems": state.siteFollowers])
        case "/users/site/following":
            if url.query != nil { return ok(["orderedItems": state.siteFollowing]) }
            var collection: [String: Any] = ["totalItems": state.siteFollowing.count]
            if !state.siteFollowing.isEmpty { collection["first"] = "\(siteActor)/following?page=1" }
            return ok(collection)
        case "/users/site/follow_requests":
            return isOwner ? ok(["orderedItems": [String](), "totalItems": 0]) : (401, Data("{}".utf8), [:])
        case "/users/site/outbox":
            guard isOwner else { return (401, Data("{}".utf8), [:]) }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            return (state.followStatus[body?["object"] as? String ?? ""] ?? 202, Data("{}".utf8), [:])
        default:
            return notFound
        }
    }

    private static func oldServerAnswer(
        _ request: URLRequest, _ url: URL, _ query: [String: String], _ state: State,
        ok: (Any, [String: String]) -> (Int, Data, [String: String]), notFound: (Int, Data, [String: String])
    ) -> (Int, Data, [String: String]) {
        let isSignedIn = request.value(forHTTPHeaderField: "Authorization") == "Bearer \(accessToken)"
        var moved: [String: Any]? {
            state.movedTo.map { ["acct": "someone@elsewhere.example", "uri": $0, "url": $0] }
        }
        switch url.path {
        case "/api/v1/apps":
            return state.allowsApps
                ? ok(["client_id": "client", "client_secret": "secret"], [:]) : (403, Data("{}".utf8), [:])
        case "/oauth/token":
            return ok(["access_token": accessToken, "token_type": "Bearer", "scope": "read:accounts"], [:])
        case "/oauth/revoke":
            return (state.revokeStatus, Data("{}".utf8), [:])
        case "/api/v1/accounts/verify_credentials":
            guard isSignedIn else { return (401, Data("{}".utf8), [:]) }
            // Mastodon lets no app use an account that has moved.
            guard state.movedTo == nil else { return (403, Data("{}".utf8), [:]) }
            let account: [String: Any] = [
                "id": "1", "username": state.signedInAs, "acct": state.signedInAs,
                "uri": "https://mastodon.example/users/\(state.signedInAs)",
                "avatar_static": "https://files.example/amy.png",
                "header_static": "https://mastodon.example/headers/original/missing.png",
                "note": "<p>Bikes &amp; bread</p>",
                "source": [
                    "note": "Bikes & bread",
                    "fields": [["name": "Website", "value": "https://amy.example"], ["name": "", "value": ""]],
                ],
            ]
            return ok(account, [:])
        case "/api/v1/accounts/1/following":
            guard isSignedIn else { return (401, Data("{}".utf8), [:]) }
            let page = Int(query["max_id"] ?? "0") ?? 0
            let accounts = state.following[page].enumerated().map { index, entry in
                var account: [String: Any] = [
                    "id": "\(page)-\(index)", "username": "x", "acct": entry.acct, "uri": entry.actor,
                ]
                account["moved"] = state.moves[entry.actor].map { ["acct": $0.acct, "uri": $0.actor] }
                return account
            }
            guard page + 1 < state.following.count else { return ok(accounts, [:]) }
            let next = state.foreignNextPage
                ?? "https://mastodon.example/api/v1/accounts/1/following?limit=80&max_id=\(page + 1)"
            return ok(accounts, ["Link": "<\(next)>; rel=\"next\", <https://mastodon.example/x>; rel=\"prev\""])
        case "/api/v1/accounts/lookup":
            guard state.allowsLookup else { return (401, Data("{}".utf8), [:]) }
            if let acct = query["acct"], let actor = state.records[acct] {
                var record: [String: Any] = ["id": "2", "username": "x", "acct": acct]
                var target: [String: Any]? = state.moves[actor].map { ["acct": $0.acct] }
                if state.recordsHaveActors {
                    record["uri"] = actor
                    target?["uri"] = state.moves[actor]?.actor
                }
                record["moved"] = target
                return ok(record, [:])
            }
            guard query["acct"] == "amy" else { return notFound }
            var account: [String: Any] = ["id": "1", "username": "amy", "acct": "amy", "uri": oldActor]
            account["moved"] = moved
            return ok(account, [:])
        case "/users/amy":
            guard state.allowsActorFetch else { return (401, Data("{}".utf8), [:]) }
            var actor: [String: Any] = ["id": oldActor, "inbox": "\(oldActor)/inbox"]
            actor["movedTo"] = state.movedTo
            return ok(actor, [:])
        case "/amy.png":
            return (200, png, ["Content-Type": "image/png"])
        default:
            return notFound
        }
    }
}

/// A clock that a test moves by hand.
final class MastodonMoveClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { date } }
    func advance(by interval: TimeInterval) { lock.withLock { date += interval } }
}
