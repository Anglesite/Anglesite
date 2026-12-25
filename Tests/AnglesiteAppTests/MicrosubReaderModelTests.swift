// Tests/AnglesiteAppTests/MicrosubReaderModelTests.swift
import Testing
import Foundation
import AnglesiteCore
import AnglesiteIOS
import AnglesiteTestSupport
@testable import AnglesiteAppCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The Reader's owner-facing failure copy (#2292): a specific alert title, a summary that says
/// what to do, the thrown error under Show Details, and a Try Again that really reloads.
@Suite("MicrosubReaderModel")
@MainActor
struct MicrosubReaderModelTests {
    /// Flips a fake Microsub endpoint between failing and answering. The transport runs one
    /// request at a time in these tests, so a plain flag is enough.
    final class FailureSwitch: @unchecked Sendable {
        var failing = true
    }

    private static func makeSite() throws -> (site: CurrentSite, root: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("microsub-reader-model-test-\(UUID().uuidString)")
        let config = root.appendingPathComponent("Config")
        let source = root.appendingPathComponent("Source")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "DOMAIN=reader.example\n".write(
            to: source.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let site = CurrentSite(
            id: "site-1", name: "Test Reader", packageURL: root,
            sourceDirectory: source, configDirectory: config)
        return (site, root)
    }

    /// A signed-in session in the store, so `configure(site:)` restores a Microsub client.
    private static func signedInStore() throws -> InMemorySecretStore {
        let store = InMemorySecretStore()
        try store.writeIndieAuthAccessToken("token", siteID: "site-1")
        try store.writeIndieAuthDPoPKeyPair(DPoPKeyPair(), siteID: "site-1")
        return store
    }

    private static func microsubTransport(_ failureSwitch: FailureSwitch) -> MicrosubClient.Transport {
        { request in
            if failureSwitch.failing {
                let http = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (Data("microsub boom".utf8), http)
            }
            let action = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "action" }?.value
            let body = action == "channels"
                ? #"{"channels":[{"uid":"c1","name":"Following"}]}"#
                : #"{"items":[],"paging":{}}"#
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), http)
        }
    }

    @Test("signing in before the site has a public URL names the next step and has no details")
    func startSignInWithoutSiteURL() async {
        let model = MicrosubReaderModel(secretStore: InMemorySecretStore())

        await model.startSignIn()

        #expect(model.errorTitle == "Couldn't Start Sign-In")
        #expect(model.errorMessage == "This site has no known public URL yet. Publish it at least once, then try again.")
        #expect(model.errorMessageDetail == nil)
        #expect(model.errorRetry == nil)
        #expect(model.signInState == .signedOut)

        model.dismissError()
        #expect(model.errorMessage == nil)
    }

    @Test("a failed sign-in start keeps the thrown error under Show Details only")
    func startSignInFailureHasDetails() async throws {
        let (site, root) = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = MicrosubReaderModel(
            secretStore: InMemorySecretStore(),
            indieAuthClient: SiteIndieAuthClient(transport: { _ in throw URLError(.notConnectedToInternet) }))
        model.configure(site: site)

        await model.startSignIn()

        #expect(model.errorTitle == "Couldn't Start Sign-In")
        #expect(model.errorMessage == "Anglesite couldn't start signing in to your site. Nothing was changed. Try again.")
        #expect(model.errorMessageDetail != nil)
        #expect(model.errorRetry == nil)
        #expect(model.signInState == .signedOut)
    }

    /// Choosing Website ▸ Reader… again doesn't reload a pane that's already showing, so the
    /// alert's Try Again is the retry, and it must really load again (#2326 review).
    @Test("a failed channel load offers Try Again, and Try Again loads the channels")
    func channelLoadFailureRetries() async throws {
        let (site, root) = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let failureSwitch = FailureSwitch()
        let model = MicrosubReaderModel(
            secretStore: try Self.signedInStore(), microsubTransport: Self.microsubTransport(failureSwitch))
        model.configure(site: site)

        await model.loadChannels()

        #expect(model.errorTitle == "Couldn't Load Your Channels")
        #expect(model.errorMessage == "Anglesite couldn't load your Reader channels. The feeds you follow are unchanged. Click Try Again.")
        #expect(model.errorMessageDetail?.contains("microsub boom") == true)
        #expect(model.errorRetry != nil)

        failureSwitch.failing = false
        await model.retryAfterError()

        #expect(model.errorMessage == nil)
        #expect(model.errorRetry == nil)
        #expect(model.channels.map(\.id) == ["c1"])
    }

    /// `follow()` loads channels first when there are none. If that load fails, its alert —
    /// with details and Try Again — must stay, not be replaced by the "no channel" guard
    /// (#2326 review).
    @Test("following when the channel load fails keeps the channel-load failure")
    func followKeepsChannelLoadFailure() async throws {
        let (site, root) = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = MicrosubReaderModel(
            secretStore: try Self.signedInStore(), microsubTransport: Self.microsubTransport(FailureSwitch()))
        model.configure(site: site)
        model.followURLText = "https://feeds.example/blog"

        await model.follow()

        #expect(model.errorTitle == "Couldn't Load Your Channels")
        #expect(model.errorMessageDetail?.contains("microsub boom") == true)
        #expect(model.followURLText == "https://feeds.example/blog")
    }

    // MARK: Private feeds (#1571)

    /// The owner's own site and a friend's, as far as a feed sign-in sees them.
    final class TwoSites: @unchecked Sendable {
        static let feedURL = URL(string: "https://friend.example/contacts/feed")!

        private let lock = NSLock()
        private var signedIn = false
        private var _state: String? = "sign-in-needed"
        private var _sentTokens: [String] = []
        private var _unfollowed: [String] = []
        private var _browserVisits = 0
        /// The status that the owner's site answers a token with. Anything but 200 is a failure.
        var handOverStatus = 200
        /// What the browser does instead of an approval.
        var browserError: (any Error)?

        var sentTokens: [String] { lock.withLock { _sentTokens } }
        var unfollowed: [String] { lock.withLock { _unfollowed } }
        var browserVisits: Int { lock.withLock { _browserVisits } }
        /// What the owner's site says about the feed; `nil` when it opens.
        var state: String? {
            get { lock.withLock { _state } }
            set { lock.withLock { _state = newValue } }
        }

        func ownSite(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            try lock.withLock {
                let url = try #require(request.url)
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                let action = query.first { $0.name == "action" }?.value ?? body["action"] as? String
                switch (url.path, request.httpMethod, action) {
                case ("/microsub/private-feeds", "GET", _):
                    guard let state = _state else { return Self.reply(url, 200, #"{"feeds":[]}"#) }
                    return Self.reply(url, 200, """
                        {"feeds":[{"url":"\(Self.feedURL.absoluteString)","state":"\(state)","followed":["http://friend.example/contacts/feed"]}]}
                        """)
                case ("/microsub/private-feeds", "POST", _):
                    guard handOverStatus == 200 else { return Self.reply(url, handOverStatus, "own site boom") }
                    _sentTokens.append(body["token"] as? String ?? "")
                    signedIn = true
                    _state = nil
                    return Self.reply(url, 200, #"{"state":"signed-in"}"#)
                case (_, _, "channels"):
                    return Self.reply(url, 200, #"{"channels":[{"uid":"c1","name":"Following"}]}"#)
                case (_, _, "timeline"):
                    return Self.reply(url, 200, signedIn ? #"{"items":[{"_id":"1","name":"For contacts"}],"paging":{}}"# : #"{"items":[],"paging":{}}"#)
                case (_, _, "unfollow"):
                    _unfollowed.append("\(body["channel"] ?? "") \(body["url"] ?? "")")
                    _state = nil
                    return Self.reply(url, 200, "{}")
                default:
                    return Self.reply(url, 200, "{}")
                }
            }
        }

        func friend(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            let url = try #require(request.url)
            switch url.path {
            case "/contacts/feed":
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer friend-token" { return Self.reply(url, 200, "posts") }
                return Self.reply(url, 403, "", ["Link": #"<https://friend.example/contacts/meta>; rel="indieauth-metadata""#])
            case "/contacts/meta":
                return Self.reply(url, 200, """
                    {"issuer":"https://friend.example/contacts","authorization_endpoint":"https://friend.example/contacts/authorize",
                     "token_endpoint":"https://friend.example/contacts/token"}
                    """)
            case "/contacts/token":
                return Self.reply(url, 200, #"{"access_token":"friend-token","token_type":"Bearer","scope":"read","me":"https://reader.example/"}"#)
            default:
                return Self.reply(url, 404, "")
            }
        }

        /// The browser window, where the owner chooses Allow.
        func browser(_ url: URL) throws -> URL {
            lock.withLock { _browserVisits += 1 }
            if let browserError { throw browserError }
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value
            return URL(string: "io.dwk.anglesite://indieauth-callback?code=c&state=\(state ?? "")")!
        }

        private static func reply(_ url: URL, _ status: Int, _ body: String, _ headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
            (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
    }

    /// A Reader that is signed in to its own site and follows the friend's feed, with its channels loaded.
    private static func readerModel(_ sites: TwoSites, store: InMemorySecretStore, site: CurrentSite) async -> MicrosubReaderModel {
        let model = MicrosubReaderModel(
            secretStore: store,
            microsubTransport: { try sites.ownSite($0) },
            feedTransport: { try sites.friend($0) },
            presentFeedSignIn: { try sites.browser($0) })
        model.configure(site: site)
        await model.loadChannels()
        return model
    }

    @Test("signing in to a private feed shows its posts and takes the notice away")
    func privateFeedSignIn() async throws {
        let (site, root) = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let sites = TwoSites()
        let store = try Self.signedInStore()
        let model = await Self.readerModel(sites, store: store, site: site)
        let feed = try #require(model.privateFeeds.first)
        #expect(feed.url == TwoSites.feedURL)
        #expect(feed.siteName == "friend.example")
        #expect(!feed.signInEnded)
        #expect(model.timeline.isEmpty)

        await model.signIn(to: feed)

        #expect(model.errorMessage == nil)
        #expect(model.signingInFeed == nil)
        #expect(model.privateFeeds.isEmpty)
        #expect(model.timeline.map(\.name) == ["For contacts"])
        #expect(sites.sentTokens == ["friend-token"])
        // The site has it now, so no copy stays on this Mac.
        #expect(try store.readMicrosubFeedAutoAuthToken(siteID: site.id, feedURL: TwoSites.feedURL.absoluteString) == nil)
    }

    @Test("a sign-in that ended is shown as ended")
    func privateFeedSignInEnded() async throws {
        let (site, root) = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let sites = TwoSites()
        sites.state = "sign-in-ended"
        let model = await Self.readerModel(sites, store: try Self.signedInStore(), site: site)
        #expect(model.privateFeeds.map(\.signInEnded) == [true])
    }

    @Test("closing the browser window changes nothing and shows no alert")
    func privateFeedSignInCancelled() async throws {
        let (site, root) = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let sites = TwoSites()
        sites.browserError = SiteWebAuthenticationCancelled()
        let model = await Self.readerModel(sites, store: try Self.signedInStore(), site: site)

        await model.signIn(to: try #require(model.privateFeeds.first))

        #expect(model.errorMessage == nil)
        #expect(model.signingInFeed == nil)
        #expect(model.privateFeeds.count == 1)
        #expect(sites.sentTokens.isEmpty)
    }

    @Test("when the owner's site can't take the sign-in, Try Again sends it without the browser")
    func privateFeedHandOverRetry() async throws {
        let (site, root) = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let sites = TwoSites()
        sites.handOverStatus = 500
        let model = await Self.readerModel(sites, store: try Self.signedInStore(), site: site)

        await model.signIn(to: try #require(model.privateFeeds.first))

        #expect(model.errorTitle == "Couldn't Sign In to the Feed")
        #expect(model.errorMessage == """
            You signed in to friend.example, but Anglesite couldn't pass that on to your own site. \
            The feeds you follow are unchanged. Click Try Again. You don't have to sign in there a second time.
            """)
        #expect(model.errorMessageDetail?.contains("own site boom") == true)
        #expect(model.errorMessageDetail?.contains("friend-token") == false)
        #expect(sites.browserVisits == 1)

        sites.handOverStatus = 200
        await model.retryAfterError()

        #expect(model.errorMessage == nil)
        #expect(sites.browserVisits == 1)
        #expect(sites.sentTokens == ["friend-token"])
        #expect(model.privateFeeds.isEmpty)
    }

    @Test("unfollowing names the feed as the follow list has it")
    func unfollowPrivateFeed() async throws {
        let (site, root) = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let sites = TwoSites()
        let model = await Self.readerModel(sites, store: try Self.signedInStore(), site: site)

        await model.unfollow(try #require(model.privateFeeds.first))

        #expect(sites.unfollowed == ["c1 http://friend.example/contacts/feed"])
        #expect(model.privateFeeds.isEmpty)
        #expect(model.errorMessage == nil)
    }
}
