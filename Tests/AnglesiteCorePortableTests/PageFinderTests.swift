import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnglesiteCore

/// How Anglesite goes through an old website (#1615). All websites here are invented, and no request
/// leaves this computer.
@Suite("Finding the pages of an old website")
struct PageFinderTests {
    /// A website in memory that writes down what it was asked.
    private actor Site {
        struct Answer {
            var status = 200
            var body = ""
            var headers: [String: String] = ["Content-Type": "text/html"]
            var address: String?
        }

        private(set) var requests: [String] = []
        private(set) var agents: Set<String> = []
        private(set) var pauses: [TimeInterval] = []
        private var answers: [String: [Answer]]

        init(_ answers: [String: [Answer]]) { self.answers = answers }

        /// The last answer for an address stays.
        func answer(_ request: URLRequest) -> (Data, HTTPURLResponse) {
            let path = String(request.url!.absoluteString.dropFirst("https://old.example".count))
            requests.append(path)
            agents.insert(request.value(forHTTPHeaderField: "User-Agent") ?? "")
            let all = answers[path] ?? [Answer(status: 404)]
            if all.count > 1 { answers[path] = Array(all.dropFirst()) }
            let url = all[0].address.flatMap(URL.init(string:)) ?? request.url!
            return (Data(all[0].body.utf8), HTTPURLResponse(url: url, statusCode: all[0].status, httpVersion: nil, headerFields: all[0].headers)!)
        }

        func wait(_ seconds: TimeInterval) { pauses.append(seconds) }
    }

    private static func page(_ links: String...) -> [Site.Answer] {
        [.init(body: links.map { "<a class=x href=\"\($0)\">x</a>" }.joined())]
    }

    private static func finder(_ site: Site, home: String = "", resuming progress: PageFinder.Progress? = nil, host: WebsiteHost = .other) throws -> PageFinder {
        try PageFinder(
            website: OldWebsite(url: URL(string: "https://old.example/")!, host: host, homePage: home), resuming: progress,
            transport: { request, _ in await site.answer(request) }, sleep: { await site.wait($0) })
    }

    private static func run(_ finder: PageFinder, _ site: Site) async -> PageFinder.Stop {
        await finder.run(visit: PageFinder.plainVisit { request, _ in await site.answer(request) }, onProgress: { _ in })
    }

    @Test("It opens the site map, the feed and each link one time, with a pause")
    func wholeSite() async throws {
        let feed = "<rss><channel><item><link>https://old.example/post</link><title>A</title></item></channel></rss>"
        let site = Site([
            "/sitemap.xml": [.init(body: "<urlset><url><loc>https://old.example/map</loc></url></urlset>")], "/feed": [.init(body: feed)],
            "/": Self.page("/about", "/map", "https://other.example/"), "/about": Self.page("/", "team"), "/team": Self.page(),
            "/map": Self.page(), "/post": Self.page("/gone"),
        ])
        let finder = try Self.finder(site, home: #"<link rel="alternate" type="application/rss+xml" href="/feed">"#)
        #expect(await Self.run(finder, site) == .finished)
        #expect(await site.requests == ["/robots.txt", "/sitemap.xml", "/wp-sitemap.xml", "/feed", "/", "/map", "/post", "/about", "/gone", "/team"])
        #expect(await finder.list.pages.count == 5)
        #expect(await finder.list.leftOut.mapValues(\.count) == [.noAnswer: 1])
        #expect(await finder.progress.feeds == [CapturedFeed(url: "https://old.example/feed", body: feed)])
        #expect(await site.pauses == Array(repeating: 1, count: 9))
        #expect(await site.agents == ["Anglesite (+https://github.com/Anglesite/Anglesite)"])
    }

    @Test("It does what robots.txt asks for")
    func robots() async throws {
        let site = Site([
            "/robots.txt": [.init(body: "User-agent: *\nCrawl-delay: 5\nDisallow: /private\nSitemap: https://old.example/maps.xml")],
            "/maps.xml": [.init(body: "<sitemapindex><sitemap><loc>https://other.example/a.xml</loc></sitemap><sitemap><loc>/b.xml</loc></sitemap></sitemapindex>")],
            "/b.xml": [.init(body: "<urlset><url><loc>https://old.example/private/a</loc></url></urlset>")],
            "/": Self.page("/a"), "/a": [.init(address: "https://old.example/private/b")],
        ])
        let finder = try Self.finder(site)
        #expect(await Self.run(finder, site) == .finished)
        #expect(await site.requests == ["/robots.txt", "/maps.xml", "/b.xml", "/", "/a"])
        #expect(await finder.list.pages == ["https://old.example/"])
        #expect(await finder.list.leftOut[.askedNotTo]?.count == 2)
        #expect(await site.pauses == [5, 5, 5, 5])
    }

    @Test("A site whose robots.txt has an error is left alone")
    func robotsError() async throws {
        let site = Site(["/robots.txt": [.init(status: 500)], "/": Self.page()])
        #expect(await Self.run(try Self.finder(site), site) == .noAnswer)
        #expect(await site.requests == ["/robots.txt"])
    }

    @Test("A host that names copying in its terms is refused", arguments: WebsiteHost.allCases)
    func hosts(host: WebsiteHost) throws {
        let site = Site([:])
        if [.other, .wordPress, .wordPressCom, .blogger].contains(host) {
            _ = try Self.finder(site, host: host)
        } else {
            #expect(throws: PageFinder.Refusal.host(host)) { _ = try Self.finder(site, host: host) }
        }
    }

    @Test("A check for robots stops the work, and the page waits", arguments: [
        (403, ["cf-mitigated": "challenge"], ""), (200, ["cf-mitigated": "challenge"], ""), (202, ["SG-Captcha": "challenge"], ""),
        (403, [:], "<script>window._cf_chl_opt = {}</script>"),
    ] as [(Int, [String: String], String)])
    func robotCheck(status: Int, headers: [String: String], body: String) async throws {
        let site = Site(["/": Self.page("/a", "/b"), "/a": [.init(status: status, body: body, headers: headers)]])
        let finder = try Self.finder(site)
        #expect(await Self.run(finder, site) == .robotCheck)
        #expect(await !site.requests.contains("/b"))
        #expect(await finder.list.waitingCount == 2)
        // Another run starts with the page after it.
        #expect(await finder.list.next?.path == "/b")
    }

    @Test("A page with a form for visitors isn't a check", arguments: [200, 403])
    func formCheck(status: Int) async throws {
        let site = Site(["/": Self.page("/a"), "/a": [.init(status: status, body: "<div class='g-recaptcha'></div>")]])
        let finder = try Self.finder(site)
        #expect(await Self.run(finder, site) == .finished)
        #expect(await finder.list.leftOut[.locked]?.count == (status == 403 ? 1 : nil))
    }

    @Test("A link that leads to another website doesn't stop the work")
    func otherSite() async throws {
        let site = Site(["/": Self.page("/away"), "/away": [.init(status: 403, headers: ["cf-mitigated": "challenge"], address: "https://other.example/")]])
        let finder = try Self.finder(site)
        #expect(await Self.run(finder, site) == .finished)
        #expect(await finder.list.leftOut[.otherSite]?.count == 1)
    }

    @Test("A site map that isn't there, that is busy or that has an old address")
    func siteMaps() async throws {
        let map = "<urlset><url><loc>http://old.example/map</loc></url></urlset>"
        let site = Site([
            "/robots.txt": [.init(body: "Sitemap: http://old.example/old.xml\nSitemap: http://old.example/busy.xml")], "/busy.xml": [.init(status: 503)],
            "/sitemap.xml": [.init(status: 429, headers: ["Retry-After": "4"]), .init(body: map)], "/": Self.page(), "/map": Self.page(),
        ])
        let finder = try Self.finder(site)
        #expect(await Self.run(finder, site) == .finished)
        #expect(await finder.list.pages == ["https://old.example/", "https://old.example/map"])
        #expect(await site.requests.filter { $0 == "/busy.xml" }.count == 4)
        #expect(await site.pauses.contains(4))
    }

    @Test("A site that refuses page after page is left alone")
    func refused() async throws {
        let links = (1...40).map { "/p\($0)" }
        var answers = Dictionary(uniqueKeysWithValues: links.map { ($0, [Site.Answer(status: 403)]) })
        answers["/"] = [.init(body: links.map { "<a href='\($0)'>x</a>" }.joined())]
        let site = Site(answers)
        #expect(await Self.run(try Self.finder(site), site) == .noAnswer)
        #expect(await site.requests.filter { $0.hasPrefix("/p") }.count == 20)
    }

    @Test("It waits as long as the site asks, and stops when that is long")
    func retryAfter() async throws {
        let site = Site(["/": [.init(status: 429, headers: ["Retry-After": "7"]), .init(status: 503)] + Self.page()])
        let finder = try Self.finder(site)
        #expect(await Self.run(finder, site) == .finished)
        #expect(await site.pauses.filter { $0 > 1 } == [7, 30])
        #expect(await finder.list.pages.count == 1)

        let long = Site(["/": [.init(status: 429, headers: ["Retry-After": "3600"])]])
        #expect(await Self.run(try Self.finder(long), long) == .askedToWait(3600))
        let always = Site(["/": [.init(status: 503)]])
        #expect(await Self.run(try Self.finder(always), always) == .askedToWait(PageFinder.longestWait))
        #expect(await always.requests.filter { $0 == "/" }.count == 4)
    }

    @Test("A date in Retry-After")
    func retryDate() throws {
        let now = try #require(ISO8601Timestamp.date(from: "2031-01-01T10:00:00Z"))
        #expect(PageFinder.retryAfter("Wed, 01 Jan 2031 10:01:00 GMT", now: now) == 60)
        #expect(PageFinder.retryAfter("Wed, 01 Jan 2031 09:00:00 GMT", now: now) == 0)
        #expect(PageFinder.retryAfter("soon", now: now) == nil)
    }

    @Test("A site that stops to answer loses no page")
    func noAnswer() async throws {
        let links = (1...8).map { "/p\($0)" }
        var answers = Dictionary(uniqueKeysWithValues: links.map { ($0, [Site.Answer(status: 500), Site.Answer()]) })
        answers["/"] = [.init(body: links.map { "<a href='\($0)'>x</a>" }.joined())]
        let site = Site(answers)
        let finder = try Self.finder(site)
        #expect(await Self.run(finder, site) == .noAnswer)
        #expect(await finder.list.waitingCount == 8)
        #expect(await finder.list.leftOut.isEmpty)
        #expect(await Self.run(finder, site) == .finished)
        #expect(await finder.list.pages.count == 9)
    }

    @Test("Pages that never answer don't hide the ones after them")
    func alwaysFails() async throws {
        let links = (1...9).map { "/p\($0)" }
        var answers = Dictionary(uniqueKeysWithValues: links.map { ($0, [Site.Answer(status: $0 > "/p5" ? 200 : 500)]) })
        answers["/"] = [.init(body: links.map { "<a href='\($0)'>x</a>" }.joined())]
        let site = Site(answers)
        let finder = try Self.finder(site)
        #expect(await Self.run(finder, site) == .noAnswer)
        #expect(await Self.run(finder, site) == .finished)
        #expect(await finder.list.pages.count == 5)
        #expect(await finder.list.leftOut[.noAnswer]?.count == 5)
    }

    @Test("A site whose home page doesn't answer isn't an empty site")
    func noHomePage() async throws {
        let site = Site([:])
        #expect(await Self.run(try Self.finder(site), site) == .noAnswer)
    }

    @Test("It asks after many pages, and goes on from a saved list without a second request for a page")
    func goOn() async throws {
        var answers = Dictionary(uniqueKeysWithValues: (1...5).map { ("/p\($0)", Self.page("/p\($0 + 1)")) })
        answers["/"] = Self.page("/p1")
        answers["/p6"] = Self.page()
        let site = Site(answers)
        let first = try Self.finder(site, resuming: .init(list: PageList(home: URL(string: "https://old.example/")!, allowance: 3)))
        #expect(await Self.run(first, site) == .question)
        #expect(await first.list.openedCount == 3)

        let saved = try JSONDecoder().decode(PageFinder.Progress.self, from: JSONEncoder().encode(await first.progress))
        let second = try Self.finder(site, resuming: saved)
        await second.allowMore()
        #expect(await Self.run(second, site) == .finished)
        let requests = await site.requests
        #expect(requests.filter { $0.hasPrefix("/p") || $0 == "/" } == ["/", "/p1", "/p2", "/p3", "/p4", "/p5", "/p6"])
        #expect(requests.filter { $0 == "/sitemap.xml" }.count == 1)
    }

    @Test("A canceled task leaves the page that it was at in the list")
    func pause() async throws {
        let site = Site(["/": Self.page("/a", "/b"), "/a": Self.page(), "/b": Self.page()])
        let finder = try Self.finder(site)
        let visit = PageFinder.plainVisit { request, _ in await site.answer(request) }
        let task = Task {
            await finder.run(visit: { url in
                if url.path == "/a" { withUnsafeCurrentTask { $0?.cancel() }; throw URLError(.cancelled) }
                return try await visit(url)
            }, onProgress: { _ in })
        }
        #expect(await task.value == .paused)
        #expect(await finder.list.next?.path == "/a")
        #expect(await finder.list.leftOut.isEmpty)
        #expect(await Self.run(finder, site) == .finished)
        #expect(await finder.list.pages.count == 3)
    }

    @Test("What a page isn't", arguments: [
        (200, "application/pdf", PageFinder.VisitError.left(.notAPage)), (401, "text/html", .left(.locked)), (403, "text/html", .left(.locked)),
        (410, "text/html", .left(.noAnswer)),
    ])
    func notPages(status: Int, type: String, error: PageFinder.VisitError) throws {
        let answer = HTTPURLResponse(url: URL(string: "https://old.example/a")!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type])!
        #expect(throws: error) { try PageFinder.check(Data(), answer) }
    }

    @Test("The links of a page")
    func links() {
        let html = """
            <!-- <a href="/no1">x</a> --><script>a = '<a href="/no2">'</script><A title="a" HREF='/one?a=1&amp;b=2'>x</A><a name="x">y</a>
            <a href=/two>x</a><link href="/no3">
            """
        #expect(PageFinder.links(in: html) == ["/one?a=1&b=2", "/two"])
        let page = URL(string: "https://old.example/a/b")!
        #expect(PageFinder.base(in: "<!-- <base href='https://other.example/'> --><base target=_blank><base href='/c/'>", of: page)?.absoluteString == "https://old.example/c/")
        #expect(PageFinder.base(in: html, of: page) == nil)
    }
}
