import Foundation

/// An old website that is copied page by page (``PageCopier``), and what of it can be in a new site (#1615).
public struct CopiedSite: Sendable, Equatable {
    /// The address of the home page.
    public var url: URL
    public var pages: [PageCapture]
    public var feeds: [CapturedFeed]

    public init(url: URL, pages: [PageCapture], feeds: [CapturedFeed] = []) {
        self.url = url
        self.pages = pages
        self.feeds = feeds
    }

    /// A form, and the address of the page that it is on.
    public struct Form: Sendable, Equatable {
        public var page: String
        public var form: CapturedForm
    }

    private var home: PageCapture? { pages.first { key($0.address) == key(url.absoluteString) } }

    // MARK: The parts

    /// The posts and pages, in the form that ``ImportTransform`` writes.
    ///
    /// The pages themselves are the source. A feed and the microformats of a page add only what the page
    /// doesn't say: a feed can have another address for the same post, and a page can describe another one.
    ///
    /// A list of posts stays behind, because the new site makes its own. It is in ``ResolvedContent/skippedURLs``.
    public func content() -> ResolvedContent {
        let home = home
        let entries = Dictionary(
            feeds.filter { !Self.isCommentFeed($0.url) }.flatMap(Self.entries(of:)).compactMap { entry in entry.url.map { ($0, entry) } }
                .filter { !$0.0.contains("#comment") }.map { (key($0.0), $0.1) },
            uniquingKeysWith: { first, _ in first })
        let posts = Set(pages.filter { $0.kind == .post }.map { key($0.address) } + entries.keys)
        let shared = Dictionary(grouping: pages.filter { $0.extraction.canonical != nil }, by: { key($0.extraction.canonical ?? "") })

        var result = ResolvedContent(items: [], homepage: nil, skippedURLs: [], problems: [])
        var seen: Set<String> = []
        if let home { seen.insert(key(home.address)) }
        for page in pages where page.address != home?.address {
            let address = address(of: page, shared: shared)
            guard seen.insert(key(address)).inserted else { continue }
            if isList(page, posts: posts) {
                result.skippedURLs.append(page.address)
                continue
            }
            let item = item(of: page, address: address, entry: entries[key(address)] ?? entries[key(page.address)], siteLang: home?.extraction.lang)
            if item.markdown.isEmpty, item.images.isEmpty {
                result.problems.append(ImportProblem(sourceURL: item.sourceURL, message: "The page has no text that could be read"))
            } else {
                result.items.append(item)
            }
        }
        // The newest first, and then the ones without a date.
        result.items.sort { ($0.published ?? .distantPast, $1.sourceURL) > ($1.published ?? .distantPast, $0.sourceURL) }

        if let home {
            var page = CapturedPage(url: home.address, extraction: home.extraction)
            // The name of the site is in the title of the window.
            if !home.documentTitle.isEmpty { page.extraction.title = home.documentTitle }
            result.homepage = page
            if showsPosts(home, posts: posts) || (home.extraction.markdown.isEmpty && home.extraction.images.isEmpty) {
                result.skippedURLs.append(home.address)
            } else {
                result.items.append(homeItem(home))
            }
        }
        return result
    }

    /// The name of the website. The title of the home page has it, often with a line about the site or with a
    /// word such as "Home", and the titles of the other pages repeat only the name.
    public var name: String? {
        guard let home else { return nil }
        let parts = ImportSiteConfig.titleSegments(of: home.documentTitle).filter { !Self.isPlainTitle($0) }
        let others = pages.filter { $0.address != home.address }.map { ImportSiteConfig.titleSegments(of: $0.documentTitle) }
        func count(_ part: String) -> Int { others.filter { $0.contains(part) }.count }
        // The first one of those with the same count.
        return parts.reduce(nil) { best, part in best.map { count(part) > count($0) ? part : $0 } ?? part }
    }

    /// The line that the website says about itself to search engines, if it is short enough for one.
    public var tagline: String? {
        guard let home, let line = home.extraction.excerpt?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty, line.count <= 200,
              // Without such a line, this is the start of the page.
              !home.extraction.markdown.contains(line.prefix(20)) else { return nil }
        return line
    }

    /// Search engines show the title, and "Home" says nothing.
    private static func isPlainTitle(_ title: String) -> Bool { ["", "home", "home page", "homepage"].contains(title.lowercased()) }

    /// The main menu: the one of the home page, or of the first page that shows one.
    public var menu: ImportedMenu? {
        let links = home.map(\.menu).flatMap { $0.isEmpty ? nil : $0 } ?? pages.lazy.map(\.menu).first { !$0.isEmpty }
        return links.map { ImportedMenu(siteURL: url.absoluteString, links: $0) }
    }

    public var look: SiteLook? { (home ?? pages.first)?.look }

    /// Each form once, also when it is at the end of every page.
    public var forms: [Form] {
        var seen: [[CapturedForm.Field]] = []
        return pages.flatMap { page in page.forms.map { Form(page: page.address, form: $0) } }.filter { form in
            guard !seen.contains(form.form.fields) else { return false }
            seen.append(form.form.fields)
            return true
        }
    }

    // MARK: One page

    private func item(of page: PageCapture, address: String, entry: RawFeedEntry?, siteLang: String?) -> ImportItem {
        let own = microformat(of: page, address: address)
        var hint = own?.hint ?? .none
        // A program that only marks its posts says the same as the page. A picture with a long text is a post.
        switch hint {
        case .bookmark, .like, .reply: break
        case .photo where page.extraction.markdown.count < 500: break
        default:
            switch page.kind {
            case .post: hint = .wpPost
            case .page: hint = .wpPage
            case .list, nil: if entry != nil { hint = .wpPost } else if case .photo = hint { hint = .article }
            }
        }
        let isPage = if case .wpPage = hint { true } else { false }
        // Many themes mark a post without its title, and then only the page has it.
        let hasNoTitle = hint == .note
        var item = ImportItem(
            sourceURL: address, title: hasNoTitle ? nil : entry?.title ?? page.extraction.title,
            published: entry?.published ?? own?.published ?? page.extraction.publishedISO.flatMap(Self.date(from:)),
            // The new site says the language once for all of its pages.
            lang: page.extraction.lang == siteLang ? nil : page.extraction.lang, markdown: page.extraction.markdown, excerpt: page.extraction.excerpt,
            tags: page.tags, rung: .readability, hint: hint)
        if !isPage { item.author = page.extraction.byline }
        return withFiles(item, images: (own?.images ?? []) + page.extraction.images)
    }

    /// What the page says about itself in microformats. A page can also describe another one, such as the post
    /// that a teaser opens.
    private func microformat(of page: PageCapture, address: String) -> ImportItem? {
        let alone = ImportSnapshot(
            siteURL: url.absoluteString, probes: SiteProbes(), pages: [CapturedPage(url: page.address, extraction: page.extraction)], assets: [],
            conversions: [:])
        let items = MicroformatsRung.items(from: alone).items
        guard items.count == 1, [key(page.address), key(address)].contains(key(items[0].sourceURL)) else { return nil }
        return items[0]
    }

    /// The address that the page has on the site, in one form for all pages.
    ///
    /// A page can name another address as its main one. Some websites name the same one on every page, and others
    /// the home page or another website.
    private func address(of page: PageCapture, shared: [String: [PageCapture]]) -> String {
        let own = onSite(page.address)
        guard let canonical = page.extraction.canonical, OldWebsite(url: url, host: .other).contains(canonical), key(canonical) != key(url.absoluteString)
        else { return own }
        let others = shared[key(canonical)] ?? []
        // The same text at two addresses is one page.
        return others.allSatisfy { $0.extraction.markdown == page.extraction.markdown } ? onSite(canonical) : own
    }

    /// `address` with the scheme and the host of the home page.
    private func onSite(_ address: String) -> String {
        guard let complete = URL(webAddress: ImportSnapshot.normalizeURL(address)),
              var parts = URLComponents(url: complete, resolvingAgainstBaseURL: false) else { return address }
        parts.scheme = url.scheme
        parts.host = url.host
        parts.port = url.port
        return parts.string ?? address
    }

    /// A time, or only a day, as many hand-made pages have it. The middle of the day is the same day almost everywhere.
    static func date(from text: String) -> Date? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let date = ISO8601Timestamp.date(from: text) { return date }
        if text.wholeMatch(of: #/\d{4}-\d{2}-\d{2}/#) != nil { return ISO8601Timestamp.date(from: text + "T12:00:00Z") }
        // Without a zone, or with a space in place of the T.
        guard let parts = text.wholeMatch(of: #/(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2})(:\d{2})?(?:\.\d+)?\s*([+-]\d{2}:?\d{2}|Z)?/#) else { return nil }
        return ISO8601Timestamp.date(from: "\(parts.output.1)T\(parts.output.2)\(parts.output.3 ?? ":00")\(parts.output.4 ?? "Z")")
    }

    private func homeItem(_ page: PageCapture) -> ImportItem {
        let title = page.extraction.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return withFiles(
            ImportItem(
                sourceURL: ImportSnapshot.normalizeURL(url.absoluteString), title: Self.isPlainTitle(title) ? name : title, markdown: page.extraction.markdown,
                excerpt: page.extraction.excerpt, rung: .readability, hint: .wpPage, isHomePage: true),
            images: page.extraction.images)
    }

    private func withFiles(_ item: ImportItem, images: [String]) -> ImportItem {
        var item = item
        let linked = ImportedFile.links(in: item.markdown, images: images, siteURL: url.absoluteString)
        (item.markdown, item.images, item.files) = (linked.text, linked.images, linked.files)
        return item
    }

    /// Whether a page only lists posts. Other pages can look like a list too, such as one about a team, so
    /// it also has to be where the posts are, or to have the name of such a page.
    private func isList(_ page: PageCapture, posts: Set<String>) -> Bool {
        let path = path(of: page.address)
        let segments = path.split(separator: "/").map(String.init)
        // A page about the writer can be at `/author`.
        if page.kind == .list || (page.kind == nil && segments.count > 1), let first = segments.first,
           ["tag", "tags", "category", "categories", "author", "search"].contains(first) { return true }
        guard page.kind == .list else { return false }
        if segments.contains(where: { ["category", "tag", "tagged", "author", "topic", "topics", "archive", "archives"].contains($0) }) { return true }
        // The second page of a list, such as `/blog/page/2`.
        let last = segments.last(where: { $0 != "page" && Int($0) == nil })
        let names: Set<String> = ["blog", "news", "posts", "articles", "journal"]
        return last.map(names.contains) ?? true || posts.filter { $0.hasPrefix(key(page.address) + "/") }.count > 1
    }

    /// Whether the home page only shows the newest posts, as the new one does too.
    private func showsPosts(_ home: PageCapture, posts: Set<String>) -> Bool {
        guard home.kind == .list else { return false }
        let links = Set(home.extraction.markdown.matches(of: #/\]\(([^)\s]+)/#)
            .compactMap { URL(webAddress: String($0.output.1), relativeTo: url).map { key($0.absoluteString) } })
        return links.intersection(posts).count > 1
    }

    static func isCommentFeed(_ address: String) -> Bool {
        URL(webAddress: address)?.path.split(separator: "/").contains("comments") == true
    }

    // MARK: Addresses

    private func key(_ address: String) -> String { WXRRung.addressKey(address) }

    private func path(of address: String) -> String {
        URL(webAddress: address, relativeTo: url).map(SwitchedOffPage.path(of:)) ?? ""
    }

    static func entries(of feed: CapturedFeed) -> [RawFeedEntry] {
        feed.body.drop(while: \.isWhitespace).hasPrefix("{") ? JSONFeedParser.entries(from: feed.body) : FeedXMLParser.entries(from: feed.body)
    }
}
