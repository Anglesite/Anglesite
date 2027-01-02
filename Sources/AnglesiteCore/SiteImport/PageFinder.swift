import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Finds the pages of an old website, and opens each one a single time (#1615).
///
/// The pages come from the site maps, the feeds and the links on the pages themselves. The site sees one
/// request at a time with a pause after each, from a program that says its name, and what its
/// `robots.txt` asks for is done. A check that wants a person stops the work, and nothing goes around it.
///
/// What happens with a page is up to the caller: ``plainVisit(transport:)`` only reads its links. Cancel the
/// task to stop. ``progress`` then has everything for another finder to go on from there.
public actor PageFinder {
    /// What another finder needs to go on.
    public struct Progress: Codable, Sendable, Equatable {
        public var list: PageList
        /// The feeds of the site, for ``SiteProbes``.
        public var feeds: [CapturedFeed]
        /// The time that the site asked to wait for, when that is too long to wait in a run.
        public var waitsUntil: Date?

        public init(list: PageList, feeds: [CapturedFeed] = []) {
            self.list = list
            self.feeds = feeds
        }
    }

    /// What a page gave.
    public struct Visit: Sendable, Equatable {
        /// Where the address led to.
        public var address: URL
        /// The addresses of the links on the page, which can be relative.
        public var links: [String]
        /// What the relative ones start from, when it isn't ``address``.
        public var base: URL?

        public init(address: URL, links: [String], base: URL? = nil) {
            self.address = address
            self.links = links
            self.base = base
        }
    }

    /// Why a page gave nothing.
    public enum VisitError: Error, Equatable {
        /// The site asks for a pause, in seconds if it says how long.
        case askedToWait(TimeInterval?)
        /// The site wants to see that a person opens the page.
        case robotCheck
        /// The page isn't one to copy.
        case left(PageList.Reason)
    }

    /// Opens a page. Another error than ``VisitError`` counts as a page that doesn't answer.
    public typealias VisitPage = @Sendable (URL) async throws -> Visit

    /// Why the work stopped.
    public enum Stop: Sendable, Equatable {
        /// Every page is open.
        case finished
        /// The task was canceled.
        case paused
        /// The site is large, and the owner has to say that all of it is wanted: see ``allowMore()``.
        case question
        /// The site asks for a pause that is too long to wait here.
        case askedToWait(TimeInterval)
        /// The site wants to see that a person opens its pages.
        case robotCheck
        /// The site stopped to answer.
        case noAnswer
    }

    public enum Refusal: Error, Equatable {
        /// The host doesn't let a program read its websites: see ``WebsiteHost/allowsAutomaticCopy``.
        case host(WebsiteHost)
    }

    typealias Clock = @Sendable () -> Date
    typealias Sleep = @Sendable (TimeInterval) async throws -> Void

    /// The pause between two requests, in seconds, and the longest one that a site gets for its `Crawl-delay`.
    static let pause: TimeInterval = 1, longestPause: TimeInterval = 30
    /// The longest pause that is waited for here when a site asks for one.
    static let longestWait: TimeInterval = 120
    private static let maximumWaits = 3
    /// After this many pages in a row without an answer, the other pages won't answer either.
    private static let maximumFailures = 5
    /// After this many pages in a row that aren't open to visitors, the site refuses the app.
    private static let maximumRefusals = 20
    private static let maximumSiteMaps = 50
    private static let maximumFeeds = 5

    public private(set) var progress: Progress
    public var list: PageList { progress.list }

    private let website: OldWebsite
    private let transport: OldWebsite.Transport
    private let sleep: Sleep
    private let now: Clock
    private var rules = RobotsRules()
    private var isFirstRequest = true

    /// - Parameters:
    ///   - website: The old website.
    ///   - progress: What an earlier finder had, to go on with.
    ///   - transport: Sends the requests for everything but the pages. ``safeTransport`` when it is `nil`.
    /// - Throws: ``Refusal``.
    public init(website: OldWebsite, resuming progress: Progress? = nil, transport: OldWebsite.Transport? = nil) throws {
        try self.init(website: website, resuming: progress, transport: transport, sleep: nil, now: nil)
    }

    /// `sleep` waits for a number of seconds. A test gives its own.
    init(website: OldWebsite, resuming progress: Progress? = nil, transport: OldWebsite.Transport? = nil, sleep: Sleep?, now: Clock? = nil) throws {
        guard website.host.allowsAutomaticCopy else { throw Refusal.host(website.host) }
        // A list that ended without a page is of a site that didn't answer at all.
        self.progress = progress.flatMap { $0.list.home == website.url && ($0.list.openedCount > 0 || $0.list.next != nil) ? $0 : nil } ?? Progress(list: PageList(home: website.url))
        self.website = website
        self.transport = transport ?? Self.safeTransport
        self.now = now ?? { Date() }
        self.sleep = sleep ?? { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    }

    /// Goes on past the number of pages where ``Stop/question`` came. ``PageList/maximumPages`` stays the limit.
    public func allowMore() {
        progress.list.allowance = PageList.maximumPages
    }

    // MARK: The pages

    /// Opens the pages until all of them are open or something stops the work. Call it again to go on.
    ///
    /// - Parameters:
    ///   - visit: Opens a page.
    ///   - onProgress: Gets the list after each page, to show it and to save it.
    public func run(visit: VisitPage, onProgress: @Sendable (PageList) async -> Void) async -> Stop {
        if let end = progress.waitsUntil, end > now() { return .askedToWait(end.timeIntervalSince(now())) }
        progress.waitsUntil = nil
        do {
            // The file can change, so each run reads it again.
            guard try await readRules() else { return .noAnswer }
            if !list.hasReadLists {
                try await readLists()
                progress.list.hasReadLists = true
            }
            return try await openPages(visit: visit, onProgress: onProgress)
        } catch VisitError.robotCheck {
            return .robotCheck
        } catch VisitError.askedToWait(let seconds) {
            let wait = seconds ?? Self.longestWait
            progress.waitsUntil = now().addingTimeInterval(wait)
            return .askedToWait(wait)
        } catch {
            return .paused
        }
    }

    private func openPages(visit: VisitPage, onProgress: @Sendable (PageList) async -> Void) async throws -> Stop {
        var (failures, refusals, waits) = (0, 0, 0)
        var siteAnswers = false
        while let page = list.next {
            guard list.openedCount < list.allowance else { return .question }
            guard rules.allows(page) else {
                progress.list.leaveNext(for: .askedNotTo)
                continue
            }
            try await takeTurn()
            do {
                let answer = try await visit(page)
                (failures, refusals, waits, siteAnswers) = (0, 0, 0, true)
                if website.contains(answer.address.absoluteString), !rules.allows(answer.address) {
                    progress.list.leaveNext(for: .askedNotTo)
                } else if progress.list.open(landingOn: answer.address) {
                    progress.list.add(answer.links, from: .link, base: answer.base ?? answer.address)
                }
            } catch VisitError.askedToWait(let seconds) {
                waits += 1
                do {
                    try await wait(seconds, count: waits)
                } catch let stop as VisitError {
                    // Another run starts with the next page, because only this one can have the problem.
                    progress.list.postponeNext(siteAnswers: siteAnswers)
                    throw stop
                }
                continue
            } catch VisitError.left(let reason) {
                failures = 0
                refusals = reason == .locked ? refusals + 1 : 0
                progress.list.leaveNext(for: reason)
            } catch VisitError.robotCheck {
                progress.list.postponeNext(siteAnswers: siteAnswers)
                throw VisitError.robotCheck
            } catch {
                // A page that stops with the task isn't one that doesn't answer.
                try Task.checkCancellation()
                failures += 1
                progress.list.postponeNext(siteAnswers: siteAnswers)
            }
            await onProgress(list)
            if list.next != nil, failures == Self.maximumFailures || refusals == Self.maximumRefusals { return .noAnswer }
        }
        return list.openedCount == 0 && list.leftOut[.noAnswer] != nil ? .noAnswer : .finished
    }

    /// Waits as long as the site asks. `count` says how many times it asked for the same page.
    private func wait(_ seconds: TimeInterval?, count: Int) async throws {
        guard count <= Self.maximumWaits, (seconds ?? 0) <= Self.longestWait else { throw VisitError.askedToWait(seconds) }
        try await sleep(seconds ?? 30)
    }

    /// The pause between two requests.
    private func takeTurn() async throws {
        try Task.checkCancellation()
        if !isFirstRequest { try await sleep(min(max(rules.delay ?? 0, Self.pause), Self.longestPause)) }
        isFirstRequest = false
        try Task.checkCancellation()
    }

    // MARK: What the site says about its pages

    /// Reads `robots.txt`.
    /// - Returns: `false` when the site doesn't answer. The standard then says to open nothing.
    private func readRules() async throws -> Bool {
        guard let address = URL(string: "/robots.txt", relativeTo: list.home)?.absoluteURL else { return false }
        do {
            let (data, answer) = try await open(address, cap: 5 * 1024 * 1024)
            switch answer.statusCode {
            case 200...299: rules = RobotsRules(String(decoding: data, as: UTF8.self))
            // Without the file, the site asks for nothing.
            case 400...499: rules = RobotsRules()
            default: return false
            }
            return true
        } catch let stop as VisitError {
            throw stop
        } catch {
            try Task.checkCancellation()
            return false
        }
    }

    /// Reads the site maps and the feeds, which have pages that no link leads to. A site without them still
    /// has its links.
    private func readLists() async throws {
        let named = rules.siteMaps.compactMap { URL(webAddress: $0, relativeTo: list.home) }
        let usual = ["/sitemap.xml", "/wp-sitemap.xml"].compactMap { URL(webAddress: $0, relativeTo: list.home) }
        // The address in `robots.txt` can be an old one.
        if try await !readSiteMaps(named) { _ = try await readSiteMaps(usual) }
        progress.feeds = [] // An earlier run can have stopped here.
        let types: Set<String> = ["application/rss+xml", "application/atom+xml", "application/feed+json"]
        for feed in FeedEndpointDiscovery.feedURLs(in: website.homePage, base: list.home, types: types)
            .filter({ !CopiedSite.isCommentFeed($0.absoluteString) }).prefix(Self.maximumFeeds) {
            guard let (data, answer) = try await get(feed) else { continue }
            let body = WebText.html(data, response: answer)
            let captured = CapturedFeed(url: feed.absoluteString, body: body)
            progress.feeds.append(captured)
            progress.list.add(CopiedSite.entries(of: captured).compactMap(\.url), from: .list, base: feed)
        }
    }

    /// Reads site maps, and the ones that they name.
    /// - Returns: Whether one of them has an address.
    private func readSiteMaps(_ first: [URL]) async throws -> Bool {
        var maps = first
        var read: Set<URL> = []
        var hasAddresses = false
        while !maps.isEmpty, read.count < Self.maximumSiteMaps {
            let map = maps.removeFirst()
            guard read.insert(map).inserted, let (data, _) = try await get(map) else { continue }
            let text = GzipFile.isGzip(data) ? GzipFile.unpack(data, limit: 50 * 1024 * 1024) ?? Data() : data
            let (isIndex, addresses) = OldWebsite.readSiteMap(String(decoding: text, as: UTF8.self))
            if isIndex {
                maps += addresses.compactMap { URL(webAddress: $0, relativeTo: map) }
            } else {
                hasAddresses = hasAddresses || !addresses.isEmpty
                progress.list.add(addresses, from: .list, base: map)
            }
        }
        return hasAddresses
    }

    /// A file of the site that isn't a page, or `nil` when the site doesn't give it. The site still has its
    /// links, so such a file never stops the work.
    private func get(_ file: URL) async throws -> (Data, HTTPURLResponse)? {
        guard let url = list.address(of: file), rules.allows(url) else { return nil }
        do {
            let (data, answer) = try await open(url, cap: 20 * 1024 * 1024)
            return (200...299).contains(answer.statusCode) ? (data, answer) : nil
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    /// Opens a file of the site, and waits when the site asks for it.
    private func open(_ file: URL, cap: Int) async throws -> (Data, HTTPURLResponse) {
        var waits = 0
        while true {
            try await takeTurn()
            let (data, answer) = try await transport(OldWebsite.request(file), cap)
            do {
                try Self.checkForStop(data, answer)
                return (data, answer)
            } catch VisitError.askedToWait(let seconds) {
                waits += 1
                try await wait(seconds, count: waits)
            }
        }
    }

    // MARK: Reading an answer

    /// Opens a page without its scripts and reads its links.
    public static func plainVisit(transport: OldWebsite.Transport? = nil) -> VisitPage {
        let transport = transport ?? safeTransport
        return { url in
            let (data, answer): (Data, HTTPURLResponse)
            do {
                (data, answer) = try await transport(OldWebsite.request(url), 10 * 1024 * 1024)
            } catch let error as URLError where error.code == .dataLengthExceedsMaximum {
                throw VisitError.left(.notAPage)
            }
            let address = answer.url ?? url
            // Another website can have its own check, or its own problem.
            guard OldWebsite(url: url, host: .other).contains(address.absoluteString) else { throw VisitError.left(.otherSite) }
            try check(data, answer)
            let html = WebText.html(data, response: answer)
            return Visit(address: address, links: links(in: html), base: base(in: html, of: address))
        }
    }

    /// Throws when an answer isn't a page to copy.
    ///
    /// - Parameters:
    ///   - data: The page, or its start.
    ///   - answer: The answer with the header fields.
    public static func check(_ data: Data, _ answer: HTTPURLResponse) throws {
        try checkForStop(data, answer)
        switch answer.statusCode {
        case 200...299: break
        case 401, 403: throw VisitError.left(.locked)
        case 404, 410: throw VisitError.left(.noAnswer)
        // The site can have a problem with all of its pages.
        default: throw URLError(.badServerResponse)
        }
        let type = answer.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? "text/html"
        guard type.contains("html") else { throw VisitError.left(.notAPage) }
    }

    /// Throws when the site doesn't want to answer now, or not to a program.
    static func checkForStop(_ data: Data, _ answer: HTTPURLResponse) throws {
        if isRobotCheck(data, answer) { throw VisitError.robotCheck }
        if answer.statusCode == 429 || answer.statusCode == 503 {
            throw VisitError.askedToWait(answer.value(forHTTPHeaderField: "Retry-After").flatMap { retryAfter($0, now: Date()) })
        }
    }

    /// Whether the answer is a page that wants to see that a person opens the site.
    private static func isRobotCheck(_ data: Data, _ answer: HTTPURLResponse) -> Bool {
        // Cloudflare, Vercel and SiteGround say it in a header field, AWS with one of its own.
        let fields = [("cf-mitigated", "challenge"), ("x-vercel-mitigated", "challenge"), ("sg-captcha", "challenge"), ("x-amzn-waf-action", "")]
        if fields.contains(where: { answer.value(forHTTPHeaderField: $0.0)?.lowercased().contains($0.1) == true }) { return true }
        // Many pages have a form with a captcha, so only the marks of a page that is nothing but a check count:
        // those of Cloudflare, Imperva, HUMAN and DataDome.
        guard [401, 403, 405, 429, 503].contains(answer.statusCode) else { return false }
        let page = String(decoding: data.prefix(200_000), as: UTF8.self).lowercased()
        return ["_cf_chl_opt", "_incapsula_resource", "px-captcha", "captcha-delivery.com"].contains { page.contains($0) }
    }

    /// The seconds in a `Retry-After`, which has a number or a date.
    static func retryAfter(_ text: String, now: Date) -> TimeInterval? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let seconds = TimeInterval(text) { return seconds.isFinite ? max(0, seconds) : nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "GMT")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return format.date(from: text).map { max(0, $0.timeIntervalSince(now)) }
    }

    /// A page without its comments, scripts and styles, which can hold markup that isn't on the page.
    private static func withoutCode(_ html: String) -> String {
        html.replacing(#/<!--.*?-->|<(script|style)\b.*?<\/\1\s*>/#.ignoresCase().dotMatchesNewlines(), with: "")
    }

    /// The addresses of the links on a page.
    static func links(in html: String) -> [String] { addresses(of: #/<a\b([^>]*)>/#.ignoresCase(), in: withoutCode(html)) }

    /// What the relative links of a page start from, when the page says it.
    static func base(in html: String, of address: URL) -> URL? {
        addresses(of: #/<base\b([^>]*)>/#.ignoresCase(), in: withoutCode(html)).first.flatMap { URL(webAddress: $0, relativeTo: address) }
    }

    private static func addresses(of tag: Regex<(Substring, Substring)>, in html: String) -> [String] {
        html.matches(of: tag).compactMap { HTMLLinkAttributeScanning.attributeValue("href", in: String($0.output.1)).map(decodeHTMLEntities) }
    }

    // MARK: The network

    /// Whether the page can be opened: it is on the internet, and not in the owner's own network.
    public static func canOpen(_ page: URL) async -> Bool {
        await NetworkAddress.isPublic(page, resolve: NetworkAddress.systemResolve)
    }

    /// Like ``OldWebsite/standardTransport``, and it also looks up each name and opens nothing in the
    /// owner's own network, not after a redirect either.
    public static let safeTransport: OldWebsite.Transport = { request, cap in
        guard let url = request.url, await canOpen(url) else {
            throw URLError(.unsupportedURL)
        }
        let session = URLSession(
            configuration: CappedHTTPTransport.configuration(
                requestTimeout: NetworkTimeouts.wxrAssetRequest, resourceTimeout: NetworkTimeouts.wxrAssetResource),
            delegate: PublicRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await CappedHTTPTransport.fetch(request, session: session, cap: cap) { _ in URLError(.dataLengthExceedsMaximum) }
    }

    /// Follows a redirect only to an address on the internet.
    final class PublicRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            Task {
                let canOpen = if let url = request.url { await PageFinder.canOpen(url) } else { false }
                completionHandler(canOpen ? request : nil)
            }
        }
    }
}
