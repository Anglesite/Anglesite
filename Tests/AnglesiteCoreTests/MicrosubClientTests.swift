import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteCore

/// Tests `MicrosubClient` against an injected `Transport` — request shaping (method, DPoP/
/// Authorization headers, JSON body vs. query params) and response decoding, no real networking.
@Suite(.serialized)
struct MicrosubClientTests {
    private let endpoint = URL(string: "https://owner.example/microsub")!

    private func response(_ code: Int, url: URL? = nil) -> HTTPURLResponse {
        HTTPURLResponse(url: url ?? endpoint, statusCode: code, httpVersion: nil, headerFields: nil)!
    }

    #if canImport(CryptoKit)
    @Test("listChannels sends a GET with action=channels and decodes the channel list")
    func listChannelsDecodesResponse() async throws {
        let captured = LockedValue<URLRequest?>(nil)
        let client = MicrosubClient(
            endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
            transport: { request in
                captured.value = request
                let body = #"{"channels":[{"uid":"c1","name":"Blogs","unread":3}]}"#
                return (Data(body.utf8), self.response(200))
            }
        )
        let channels = try await client.listChannels()

        #expect(channels == [MicrosubChannel(uid: "c1", name: "Blogs", unread: 3)])
        #expect(captured.value?.httpMethod == "GET")
        let items = URLComponents(url: captured.value!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(items.contains(URLQueryItem(name: "action", value: "channels")))
        #expect(captured.value?.value(forHTTPHeaderField: "Authorization") == "DPoP tok-123")
        #expect(captured.value?.value(forHTTPHeaderField: "DPoP")?.split(separator: ".").count == 3)
    }

    @Test("listChannels retries once with the echoed nonce after a use_dpop_nonce challenge")
    func listChannelsRetriesOnNonceChallenge() async throws {
        let capturedDPoPHeaders = LockedValue<[String]>([])
        let transportCallCount = LockedValue(0)
        let client = MicrosubClient(
            endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
            transport: { request in
                transportCallCount.withLock { $0 += 1 }
                capturedDPoPHeaders.withLock { $0.append(request.value(forHTTPHeaderField: "DPoP") ?? "") }
                if transportCallCount.value == 1 {
                    let challenge = Data(#"{"error":"use_dpop_nonce"}"#.utf8)
                    let http = HTTPURLResponse(
                        url: self.endpoint, statusCode: 401, httpVersion: nil,
                        headerFields: ["DPoP-Nonce": "server-nonce-1"]
                    )!
                    return (challenge, http)
                }
                let body = #"{"channels":[{"uid":"c1","name":"Blogs","unread":3}]}"#
                return (Data(body.utf8), self.response(200))
            }
        )

        let channels = try await client.listChannels()

        #expect(channels == [MicrosubChannel(uid: "c1", name: "Blogs", unread: 3)])
        #expect(transportCallCount.value == 2)

        func base64urlDecode(_ segment: Substring) -> Data {
            var base64 = segment.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while base64.count % 4 != 0 { base64 += "=" }
            return Data(base64Encoded: base64) ?? Data()
        }
        let retryPayload = try JSONSerialization.jsonObject(
            with: base64urlDecode(capturedDPoPHeaders.value[1].split(separator: ".")[1])
        ) as! [String: Any]
        #expect(retryPayload["nonce"] as? String == "server-nonce-1")
    }

    @Test("follow (POST) retries once with the echoed nonce, resending the same body")
    func followRetriesOnNonceChallenge() async throws {
        let transportCallCount = LockedValue(0)
        let capturedBodies = LockedValue<[Data]>([])
        let client = MicrosubClient(
            endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
            transport: { request in
                transportCallCount.withLock { $0 += 1 }
                capturedBodies.withLock { $0.append(request.httpBody ?? Data()) }
                if transportCallCount.value == 1 {
                    let challenge = Data(#"{"error":"use_dpop_nonce"}"#.utf8)
                    let http = HTTPURLResponse(
                        url: self.endpoint, statusCode: 401, httpVersion: nil,
                        headerFields: ["DPoP-Nonce": "server-nonce-2"]
                    )!
                    return (challenge, http)
                }
                return (Data("{}".utf8), self.response(200))
            }
        )

        try await client.follow(url: "https://feed.example/atom.xml", channel: "c1")

        #expect(transportCallCount.value == 2)
        #expect(capturedBodies.value[0] == capturedBodies.value[1])
    }

    @Test("a repeated nonce challenge still throws — caps at one retry")
    func capsRetryAtOne() async {
        let transportCallCount = LockedValue(0)
        let client = MicrosubClient(
            endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
            transport: { _ in
                transportCallCount.withLock { $0 += 1 }
                let challenge = Data(#"{"error":"use_dpop_nonce"}"#.utf8)
                let http = HTTPURLResponse(
                    url: self.endpoint, statusCode: 401, httpVersion: nil,
                    headerFields: ["DPoP-Nonce": "server-nonce-\(transportCallCount.value)"]
                )!
                return (challenge, http)
            }
        )

        await #expect(throws: MicrosubError.self) {
            _ = try await client.listChannels()
        }
        #expect(transportCallCount.value == 2)
    }

    @Test("follow posts a JSON body with action/channel/url")
    func followPostsJSONBody() async throws {
        let captured = LockedValue<URLRequest?>(nil)
        let client = MicrosubClient(
            endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
            transport: { request in
                captured.value = request
                return (Data("{}".utf8), self.response(200))
            }
        )
        try await client.follow(url: "https://feed.example/atom.xml", channel: "c1")

        #expect(captured.value?.httpMethod == "POST")
        #expect(captured.value?.url == endpoint)
        #expect(captured.value?.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONSerialization.jsonObject(with: captured.value!.httpBody!) as! [String: String]
        #expect(body["action"] == "follow")
        #expect(body["channel"] == "c1")
        #expect(body["url"] == "https://feed.example/atom.xml")
    }

    @Test("markRead sends the entry ids as a JSON array")
    func markReadSendsEntryArray() async throws {
        let captured = LockedValue<URLRequest?>(nil)
        let client = MicrosubClient(
            endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
            transport: { request in
                captured.value = request
                return (Data("{}".utf8), self.response(200))
            }
        )
        try await client.markRead(channel: "c1", entries: ["e1", "e2"])

        let body = try JSONSerialization.jsonObject(with: captured.value!.httpBody!) as! [String: Any]
        #expect(body["method"] as? String == "mark_read")
        #expect(body["entry"] as? [String] == ["e1", "e2"])
    }

    @Test("timeline decodes items and paging cursors")
    func timelineDecodesPage() async throws {
        let client = MicrosubClient(
            endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
            transport: { _ in
                let body = """
                {"items":[{"_id":"1","url":"https://feed.example/1","name":"Hello","content":{"text":"hi"}}],"paging":{"after":"cursor-2"}}
                """
                return (Data(body.utf8), self.response(200))
            }
        )
        let page = try await client.timeline(channel: "c1")

        #expect(page.items.count == 1)
        #expect(page.items[0].id == "1")
        #expect(page.items[0].name == "Hello")
        #expect(page.items[0].content?.text == "hi")
        #expect(page.paging.after == "cursor-2")
        #expect(page.paging.before == nil)
    }

    @Test("a non-2xx response throws .requestFailed with the status code")
    func nonSuccessStatusThrows() async {
        let client = MicrosubClient(
            endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
            transport: { _ in (Data("insufficient_scope".utf8), self.response(403)) }
        )
        await #expect(throws: MicrosubError.requestFailed(status: 403, body: "insufficient_scope")) {
            _ = try await client.listChannels()
        }
    }

    @Test("an undecodable response throws .decodingFailed")
    func undecodableResponseThrows() async {
        let client = MicrosubClient(
            endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
            transport: { _ in (Data("not json".utf8), self.response(200)) }
        )
        await #expect(throws: MicrosubError.self) {
            _ = try await client.listChannels()
        }
    }

    // MARK: Private feeds (#1571)

    /// The claims of the DPoP proof on `request`.
    private func proofClaims(_ request: URLRequest) throws -> [String: Any] {
        let part = try #require(request.value(forHTTPHeaderField: "DPoP")?.split(separator: ".")[1])
        let base64 = part.replacing("-", with: "+").replacing("_", with: "/")
        let data = try #require(Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("privateFeeds lists the feeds that ask for a sign-in, with a proof for that address")
    func privateFeedsDecodesResponse() async throws {
        let captured = LockedValue<URLRequest?>(nil)
        let client = MicrosubClient(
            endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
            transport: { request in
                captured.value = request
                let body = """
                {"feeds":[
                  {"url":"https://friend.example/contacts/feed","state":"sign-in-needed","followed":["https://friend.example/contacts/feed"]},
                  {"url":"https://other.example/feed","state":"sign-in-ended","followed":["http://other.example/feed"]}]}
                """
                return (Data(body.utf8), self.response(200))
            }
        )

        #expect(try await client.privateFeeds() == [
            MicrosubPrivateFeed(
                url: URL(string: "https://friend.example/contacts/feed")!, signInEnded: false,
                followed: ["https://friend.example/contacts/feed"]),
            MicrosubPrivateFeed(
                url: URL(string: "https://other.example/feed")!, signInEnded: true, followed: ["http://other.example/feed"]),
        ])
        let request = try #require(captured.value)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://owner.example/microsub/private-feeds")
        #expect(try proofClaims(request)["htu"] as? String == "https://owner.example/microsub/private-feeds")
    }

    @Test("the proof for a call with a query names the address without it")
    func proofAddressHasNoQuery() async throws {
        let captured = LockedValue<URLRequest?>(nil)
        let client = MicrosubClient(
            endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
            transport: { request in
                captured.value = request
                return (Data(#"{"channels":[]}"#.utf8), self.response(200))
            }
        )
        _ = try await client.listChannels()
        #expect(try proofClaims(try #require(captured.value))["htu"] as? String == "https://owner.example/microsub")
    }

    @Test("a site published by an earlier Anglesite has no private feeds; any other failure is thrown")
    func privateFeedsOnAnEarlierWorker() async throws {
        func client(_ status: Int) -> MicrosubClient {
            MicrosubClient(
                endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
                transport: { _ in (Data("no".utf8), self.response(status)) })
        }
        #expect(try await client(404).privateFeeds().isEmpty)
        await #expect(throws: MicrosubError.requestFailed(status: 401, body: "no")) { try await client(401).privateFeeds() }
    }

    @Test("handing a sign-in over sends the stored token once, and keeps it only when the site didn't take it")
    func handOverMovesTheToken() async throws {
        let feed = URL(string: "https://friend.example/contacts/feed")!
        let store = InMemorySecretStore()
        let signIn = PrivateFeedSignIn(secretStore: store, present: { $0 })
        let bodies = LockedValue<[[String: String]]>([])
        func reader(_ status: Int, _ body: String) -> MicrosubClient {
            MicrosubClient(
                endpoint: endpoint, accessToken: "tok-123", dpopKeyPair: DPoPKeyPair(),
                transport: { request in
                    #expect(request.httpMethod == "POST")
                    #expect(request.url?.absoluteString == "https://owner.example/microsub/private-feeds")
                    let sent = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
                    bodies.withLock { $0.append(sent) }
                    return (Data(body.utf8), self.response(status))
                })
        }
        func stored() throws -> String? { try store.readMicrosubFeedAutoAuthToken(siteID: "site-1", feedURL: feed.absoluteString) }

        // Nothing is stored yet, so there is nothing to send.
        #expect(try await signIn.handOver(feedURL: feed, siteID: "site-1", to: reader(200, #"{"state":"signed-in"}"#)) == false)
        #expect(bodies.value.isEmpty)

        try store.writeMicrosubFeedAutoAuthToken("friend-token", siteID: "site-1", feedURL: feed.absoluteString)
        await #expect(throws: MicrosubError.requestFailed(status: 500, body: "boom")) {
            try await signIn.handOver(feedURL: feed, siteID: "site-1", to: reader(500, "boom"))
        }
        #expect(try stored() == "friend-token")

        #expect(try await signIn.handOver(feedURL: feed, siteID: "site-1", to: reader(200, #"{"state":"signed-in"}"#)))
        #expect(bodies.value.last == ["url": feed.absoluteString, "token": "friend-token"])
        #expect(try stored() == nil)

        try store.writeMicrosubFeedAutoAuthToken("friend-token", siteID: "site-1", feedURL: feed.absoluteString)
        #expect(try await signIn.handOver(feedURL: feed, siteID: "site-1", to: reader(200, #"{"state":"sign-in-ended"}"#)) == false)
        #expect(try stored() == nil)
    }
    #endif
}
