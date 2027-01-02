import Foundation

/// The pages of an old website that Anglesite knows of: the ones it has to open, the ones it opened, and
/// what it left out (#1615). It is saved between two runs, so that a copy can stop and go on.
public struct PageList: Codable, Sendable, Equatable {
    /// Why an address isn't one of the pages.
    public enum Reason: String, Codable, Sendable, CaseIterable {
        /// The site's `robots.txt` asks programs not to open it.
        case askedNotTo
        /// A calendar, a filter or a search, which makes a new address for each link.
        case neverEnding
        /// A part of the site's program and not of its content: a cart, a sign-in, an admin page.
        case notContent
        /// The site has more pages than ``PageList/maximumPages``.
        case tooMany
        /// It leads to another website.
        case otherSite
        /// It asks for a password, or it isn't open to every visitor.
        case locked
        /// It isn't a page: a file, or a page that is too large to read.
        case notAPage
        /// It doesn't answer, or it answers with an error.
        case noAnswer
    }

    /// What was left out for one reason.
    public struct LeftOut: Codable, Sendable, Equatable {
        /// How many addresses.
        public var count = 0
        /// The first of them.
        public var examples: [String] = []
    }

    /// Where an address comes from.
    public enum Source: Sendable {
        /// The site map or a feed. The owner's own site says that it is a page.
        case list
        /// A link on a page.
        case link
    }

    /// The most pages of one website.
    public static let maximumPages = 5_000
    /// How many addresses of one page count when only the part after the `?` is different.
    static let maximumQueries = 100
    private static let maximumExamples = 50

    /// The address of the home page. Every other address gets its scheme and host.
    public let home: URL
    /// The addresses in the order in which they were found. The first ``openedCount`` are done.
    public private(set) var pages: [String] = []
    public private(set) var openedCount = 0
    /// What isn't in ``pages``, or was taken out of it.
    public private(set) var leftOut: [Reason: LeftOut] = [:]
    /// Whether the site maps and the feeds are read.
    public internal(set) var hasReadLists = false
    /// How many pages can be opened before the owner has to say that they are all wanted.
    public internal(set) var allowance: Int
    /// Each address that was seen, in the form that tells two pages apart.
    private var known: Set<String> = []
    private var queries: [String: Int] = [:]
    /// The ones of ``known`` that the site map or a feed has.
    private var listed: Set<String> = []
    /// How many times each page that waits didn't answer.
    private var failures: [String: Int] = [:]

    /// A list with the home page alone.
    public init(home: URL, allowance: Int = 500) {
        self.home = home
        self.allowance = allowance
        let address = WebAddress(home.absoluteString)
        add([address?.href ?? home.absoluteString], from: .list)
    }

    /// The next page to open, or `nil` when all of them are done.
    public var next: URL? { pages.indices.contains(openedCount) ? URL(string: pages[openedCount]) : nil }
    public var waitingCount: Int { pages.count - openedCount }

    /// What tells `page` from the other pages of the site, or `nil` when it is on another one.
    func key(of page: URL) -> String? {
        WebAddress(home.absoluteString).flatMap { key(page.absoluteString, on: $0) }
    }

    // MARK: Adding addresses

    /// Adds the addresses that are pages of this website and that aren't in the list yet.
    ///
    /// - Parameters:
    ///   - addresses: The addresses, which can be relative.
    ///   - source: Where they come from.
    ///   - base: The page that they are on. The home page when it is `nil`.
    public mutating func add(_ addresses: [String], from source: Source, base: URL? = nil) {
        guard let site = WebAddress(home.absoluteString), let base = WebAddress((base ?? home).absoluteString) else { return }
        for text in addresses {
            // An empty link opens the page that it is on.
            guard text.contains(where: { !$0.isWhitespace }), let address = WebAddress(text, relativeTo: base),
                  let page = Self.page(address, on: site) else { continue }
            if source == .list { listed.insert(page.key) }
            guard known.insert(page.key).inserted else { continue }
            if source == .link, let reason = Self.reason(for: page) {
                leave(page.href, for: reason)
            } else if source == .link, !page.query.isEmpty, queries[page.path, default: 0] >= Self.maximumQueries {
                leave(page.href, for: .neverEnding)
            } else if pages.count >= Self.maximumPages {
                leave(page.href, for: .tooMany)
            } else {
                if !page.query.isEmpty { queries[page.path, default: 0] += 1 }
                pages.append(page.href)
            }
        }
    }

    // MARK: Opening pages

    /// Says that the next page is done.
    ///
    /// - Parameter address: Where it led to.
    /// - Returns: Whether this is a page of the site that wasn't opened before.
    @discardableResult
    public mutating func open(landingOn address: URL) -> Bool {
        guard pages.indices.contains(openedCount) else { return false }
        guard let site = WebAddress(home.absoluteString), let landed = WebAddress(address.absoluteString),
              let page = Self.page(landed, on: site)
        else {
            leaveNext(for: .otherSite)
            return false
        }
        if page.key != key(pages[openedCount], on: site) {
            // A page for members often leads to the sign-in.
            if !listed.contains(page.key), let reason = Self.reason(for: page) {
                leaveNext(for: reason)
                return false
            }
            // Two addresses of one page. Its other address can be in the list too.
            if !known.insert(page.key).inserted, let other = pages.firstIndex(where: { key($0, on: site) == page.key }) {
                guard other > openedCount else {
                    pages.remove(at: openedCount)
                    return false
                }
                pages.remove(at: other)
            }
            pages[openedCount] = page.href
        }
        openedCount += 1
        return true
    }

    /// Takes the next page out of the list.
    public mutating func leaveNext(for reason: Reason) {
        guard pages.indices.contains(openedCount) else { return }
        leave(pages.remove(at: openedCount), for: reason)
    }

    /// Says that the next page didn't answer. It gets another try after all the others. Then it is left out
    /// if other pages do answer, and after three tries in any case.
    mutating func postponeNext(siteAnswers: Bool) {
        guard pages.indices.contains(openedCount) else { return }
        let page = pages[openedCount]
        let tries = failures[page, default: 0] + 1
        if tries > 2 || (tries == 2 && siteAnswers) {
            failures[page] = nil
            leaveNext(for: .noAnswer)
        } else {
            failures[page] = tries
            pages.append(pages.remove(at: openedCount))
        }
    }

    /// The address of a file of this site with the scheme and the host of the home page, or `nil` when it is
    /// on another site. The app can't open an `http` address.
    func address(of file: URL) -> URL? {
        guard let site = WebAddress(home.absoluteString), let address = WebAddress(file.absoluteString), let origin = site.origin,
              Self.page(address, on: site) != nil else { return nil }
        return URL(webAddress: origin + address.path + (address.query.map { "?" + $0 } ?? ""))
    }

    private mutating func leave(_ address: String, for reason: Reason) {
        leftOut[reason, default: LeftOut()].count += 1
        if leftOut[reason, default: LeftOut()].examples.count < Self.maximumExamples { leftOut[reason]?.examples.append(address) }
    }

    // MARK: Reading an address

    private struct Page {
        var href: String
        var path: String
        var query: [(name: String, value: String)]
        var key: String { path.lowercasedEscapes + (query.isEmpty ? "" : "?" + query.map { "\($0.name)=\($0.value)" }.sorted().joined(separator: "&")) }
    }

    private func key(_ href: String, on site: WebAddress) -> String? {
        WebAddress(href).flatMap { Self.page($0, on: site)?.key }
    }

    /// The address as it is on `site`, or `nil` when it is on another one.
    private static func page(_ address: WebAddress, on site: WebAddress) -> Page? {
        guard address.isWeb, let host = address.host, let own = site.host, name(host) == name(own), let origin = site.origin,
              address.port == site.port, address.username.isEmpty, address.password.isEmpty
        else { return nil }
        let query = (address.query ?? "").split(separator: "&").map { part -> (name: String, value: String) in
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(pair[0]), pair.count > 1 ? String(pair[1]) : "")
        }.filter { !isTracking($0.name.lowercased()) && !isSession($0.name.lowercased()) }
        // `/about/` and `/about` are one page, and so are `/` and `/index.html`.
        let full = address.path.replacing(#/;jsessionid=[^\/;]*/#.ignoresCase(), with: "")
        var path = full
        if let last = path.split(separator: "/").last, query.isEmpty,
           ["index.html", "index.htm", "index.php", "default.aspx", "default.asp"].contains(last.lowercased()), path.hasSuffix(last) {
            path = String(path.dropLast(last.count))
        }
        let href = origin + full + (query.isEmpty ? "" : "?" + query.map { $0.value.isEmpty ? $0.name : "\($0.name)=\($0.value)" }.joined(separator: "&"))
        return Page(href: href, path: path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path, query: query)
    }

    private static func name(_ host: String) -> Substring {
        host.hasPrefix("www.") ? host.dropFirst(4) : host[...]
    }

    /// Why a link doesn't lead to a page with content, or `nil` when it can be one.
    private static func reason(for page: Page) -> Reason? {
        let segments = page.path.lowercased().split(separator: "/").map(String.init)
        if let first = segments.first, programs.contains(first) { return .notContent }
        if let last = segments.last {
            if ["feed", "rss", "atom", "amp"].contains(last) { return .notContent }
            if let dot = last.lastIndex(of: "."), files.contains(String(last[last.index(after: dot)...])) { return .notAPage }
        }
        if page.query.contains(where: { isSearchOrFilter($0.name.lowercased()) }) { return .neverEnding }
        // A calendar has a page for each month or day, also for those without an event.
        let end = segments.suffix(3).joined(separator: "/")
        if end.firstMatch(of: #/(^|\/)(19|20)\d\d[\/-](0?[1-9]|1[0-2])([\/-](0?[1-9]|[12]\d|3[01]))?$/#) != nil { return .neverEnding }
        // A wrong relative link makes an address that gets longer with each page.
        let repeats = Dictionary(segments.map { ($0, 1) }, uniquingKeysWith: +).values.max() ?? 0
        return repeats > 2 || segments.count > 20 || page.href.utf8.count > 2_000 ? .neverEnding : nil
    }

    /// The folders of a site's program.
    private static let programs: Set<String> = [
        "wp-admin", "wp-login.php", "wp-json", "xmlrpc.php", "cdn-cgi", "cart", "checkout", "my-account", "login", "logout", "signin", "search",
    ]

    private static let files: Set<String> = [
        "7z", "aac", "ai", "apk", "avi", "avif", "bmp", "css", "csv", "dmg", "doc", "docx", "eps", "epub", "exe", "gif", "gpx", "gz", "heic",
        "ico", "ics", "jpeg", "jpg", "js", "json", "key", "kml", "m4a", "m4v", "mov", "mp3", "mp4", "mpeg", "mpg", "numbers", "odp", "ods", "odt",
        "ogg", "pages", "pdf", "pkg", "png", "pps", "ppt", "pptx", "psd", "rar", "rtf", "svg", "tar", "tif", "tiff", "txt", "vcf", "wav",
        "webm", "webmanifest", "webp", "woff", "woff2", "xls", "xlsx", "xml", "zip",
    ]

    /// What an address has for statistics. It never changes the page.
    private static func isTracking(_ name: String) -> Bool {
        name.hasPrefix("utm_") || ["fbclid", "gclid", "dclid", "msclkid", "mc_cid", "mc_eid", "igshid", "ref", "_ga", "hslang"].contains(name)
    }

    /// What an old program puts into each link for a visitor without cookies. It is new in each answer.
    private static func isSession(_ name: String) -> Bool {
        name.hasPrefix("aspsessionid") || ["phpsessid", "jsessionid", "sessionid", "session_id", "sid", "oscsid", "zenid", "cfid", "cftoken"].contains(name)
    }

    private static func isSearchOrFilter(_ name: String) -> Bool {
        name.hasPrefix("filter") || name.hasPrefix("tribe") || [
            "s", "q", "search", "query", "orderby", "order", "sort", "sortby", "min_price", "max_price", "rating_filter", "per_page", "replytocom",
            "share", "add-to-cart", "add_to_wishlist", "remove_item", "print", "action", "redirect_to", "return_to", "preview", "_wpnonce", "format",
            "month", "year", "day", "date", "week", "ical", "outlook-ical", "eventdisplay",
        ].contains(name)
    }
}

private extension String {
    /// Two escapes that differ only in the case of their letters are the same one.
    var lowercasedEscapes: String { replacing(#/%[0-9A-Fa-f]{2}/#) { $0.output.lowercased() } }
}
