import Foundation
import Testing
@testable import AnglesiteCore

/// `WebSubPublishPing` (V-3.3, #361): the post-deploy publish pings that tell the site's own
/// WebSub hub its feeds changed. Transport is a closure (the `GreenHostChecker` pattern), so
/// these run without any network.
@Suite("WebSubPublishPing")
struct WebSubPublishPingTests {

    private final class RequestRecorder: @unchecked Sendable {
        private(set) var requests: [URLRequest] = []
        private let lock = NSLock()
        /// The pings only, without the reads of the home page and the feeds.
        var pings: [URLRequest] { requests.filter { $0.httpMethod == "POST" } }
        /// The topics that were pinged, in order.
        var topics: [String] {
            pings.compactMap { request in
                var form = URLComponents()
                form.percentEncodedQuery = request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
                return form.queryItems?.first { $0.name == "hub.url" }?.value
            }
        }
        func record(_ request: URLRequest) {
            lock.lock()
            defer { lock.unlock() }
            requests.append(request)
        }
    }

    private static func transport(
        recording recorder: RequestRecorder, status: Int = 202
    ) -> WebSubPublishPing.Transport {
        { request in
            recorder.record(request)
            let http = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil
            )!
            return (Data(), http)
        }
    }

    /// A published site with `home` as its home page and nothing at the paths in `missing`.
    private static func site(
        home: String, missing: Set<String> = [], recording recorder: RequestRecorder
    ) -> WebSubPublishPing.Transport {
        { request in
            recorder.record(request)
            let url = request.url!
            let status = request.httpMethod == "POST" ? 202 : missing.contains(url.path) ? 404 : 200
            let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (Data(url.path == "/" ? home.utf8 : "".utf8), http)
        }
    }

    @Test("pings the feed that the home page links to, not the template's feeds that aren't there (#2774)")
    func pingsLinkedFeed() async {
        let recorder = RequestRecorder()
        let home = """
            <link rel="alternate" type="application/rss+xml" href="/feed.xml">
            <link rel="Alternate" type="Application/Atom+XML" href="https://example.com/blog/index.xml#top">
            <a rel="alternate" type="application/rss+xml" href="feed.xml">Feed</a>
            <link rel="alternate" type="application/rss+xml" href="/?feed=rss2&amp;lang=en">
            <link rel="alternate" type="application/rss+xml" href="/comments/feed/">
            <!-- <link rel="alternate" type="application/rss+xml" href="/old.xml"> -->
            <script>const tag = '<link rel="alternate" type="application/rss+xml" href="/script.xml">';</script>
            <link rel="alternate" type="application/feed+json" href="https://elsewhere.example/feed.json">
            <link rel="alternate" hreflang="de" href="/de/">
            <link rel="stylesheet" type="application/rss+xml" href="/not-a-feed.xml">
            """
        let ping = WebSubPublishPing(transport: Self.site(
            home: home, missing: Set(WebSubPublishPing.topicPaths + ["/comments/feed", "/comments/feed/"]),
            recording: recorder))

        let outcomes = await ping.notify(siteURL: "https://example.com")

        #expect(recorder.topics == [
            "https://example.com/feed.xml", "https://example.com/blog/index.xml",
            "https://example.com/?feed=rss2&lang=en",
        ])
        #expect(outcomes.map(\.topic) == recorder.topics)
        #expect(outcomes.allSatisfy { $0.accepted })
    }

    @Test("still pings a template feed that the home page doesn't link to")
    func pingsUnlinkedTemplateFeed() async {
        let recorder = RequestRecorder()
        let ping = WebSubPublishPing(transport: Self.site(
            home: #"<link rel="alternate" type="application/rss+xml" href="/rss.xml">"#,
            missing: ["/feed.json"], recording: recorder))

        _ = await ping.notify(siteURL: "https://example.com")

        #expect(recorder.topics == ["https://example.com/rss.xml", "https://example.com/atom.xml"])
    }

    @Test("a site from the template costs one extra request, for its home page")
    func templateSiteReadsOnlyItsHomePage() async {
        let recorder = RequestRecorder()
        let home = """
            <link rel="alternate" type="application/rss+xml" title="RSS" href="/rss.xml" />
            <link rel="alternate" type="application/atom+xml" title="Atom" href="/atom.xml" />
            <link rel="alternate" type="application/feed+json" title="JSON Feed" href="/feed.json" />
            """
        let ping = WebSubPublishPing(transport: Self.site(home: home, recording: recorder))

        _ = await ping.notify(siteURL: "https://example.com")

        #expect(recorder.requests.count == 4)
        #expect(recorder.topics == WebSubPublishPing.topicPaths.map { "https://example.com\($0)" })
    }

    @Test("POSTs one form-encoded publish ping per feed topic to the site's hub")
    func pingsEveryFeedTopic() async {
        let recorder = RequestRecorder()
        let ping = WebSubPublishPing(transport: Self.transport(recording: recorder))

        let outcomes = await ping.notify(siteURL: "https://example.com")

        #expect(outcomes.count == 3)
        #expect(outcomes.allSatisfy { $0.accepted })
        #expect(recorder.pings.count == 3)
        for request in recorder.pings {
            #expect(request.url?.absoluteString == "https://example.com/websub")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        }
        let bodies = recorder.pings.compactMap { $0.httpBody.flatMap { String(data: $0, encoding: .utf8) } }
        #expect(bodies == [
            "hub.mode=publish&hub.url=https%3A%2F%2Fexample.com%2Frss.xml",
            "hub.mode=publish&hub.url=https%3A%2F%2Fexample.com%2Fatom.xml",
            "hub.mode=publish&hub.url=https%3A%2F%2Fexample.com%2Ffeed.json",
        ])
    }

    @Test("a non-2xx hub response is reported as a failed outcome, not thrown")
    func non2xxReportsFailure() async {
        let recorder = RequestRecorder()
        let ping = WebSubPublishPing(transport: Self.transport(recording: recorder, status: 503))

        let outcomes = await ping.notify(siteURL: "https://example.com")

        #expect(outcomes.count == 3)
        #expect(outcomes.allSatisfy { !$0.accepted })
        #expect(outcomes.allSatisfy { $0.detail?.contains("HTTP 503") == true })
        // The home page couldn't be read either, so the template's feeds aren't checked first.
        #expect(recorder.requests.count == 4)
    }

    @Test("a transport error is reported as a failed outcome, not thrown")
    func transportErrorReportsFailure() async {
        let ping = WebSubPublishPing(transport: { _ in throw URLError(.notConnectedToInternet) })

        let outcomes = await ping.notify(siteURL: "https://example.com")

        #expect(outcomes.count == 3)
        #expect(outcomes.allSatisfy { !$0.accepted })
    }

    @Test("an unparseable site URL yields no pings")
    func unparseableSiteURLSkips() async {
        let recorder = RequestRecorder()
        let ping = WebSubPublishPing(transport: Self.transport(recording: recorder))

        #expect(await ping.notify(siteURL: "not a url").isEmpty)
        #expect(await ping.notify(siteURL: "ftp://example.com").isEmpty)
        #expect(recorder.requests.isEmpty)
    }

    @Test("origin folds a path or trailing slash away but keeps an explicit port")
    func originDerivation() {
        #expect(WebSubPublishPing.origin(from: "https://example.com") == "https://example.com")
        #expect(WebSubPublishPing.origin(from: "https://example.com/") == "https://example.com")
        #expect(WebSubPublishPing.origin(from: "https://example.com/some/page") == "https://example.com")
        #expect(WebSubPublishPing.origin(from: "http://localhost:4321") == "http://localhost:4321")
        #expect(WebSubPublishPing.origin(from: " https://example.com ") == "https://example.com")
        #expect(WebSubPublishPing.origin(from: "example.com") == nil)
        #expect(WebSubPublishPing.origin(from: "") == nil)
    }

    @Test("topic paths mirror the template's WebSub topic list")
    func topicPathsMatchTemplate() {
        #expect(WebSubPublishPing.topicPaths == ["/rss.xml", "/atom.xml", "/feed.json"])
    }

    @Test("the default transport's session enforces a bounded per-request timeout, not URLSession.shared's ~60s default")
    func defaultTransportHasABoundedTimeout() {
        #expect(WebSubPublishPing.requestTimeoutSeconds > 0)
        #expect(WebSubPublishPing.requestTimeoutSeconds < 60)
        #expect(WebSubPublishPing.defaultSession.configuration.timeoutIntervalForRequest == WebSubPublishPing.requestTimeoutSeconds)
    }
}
