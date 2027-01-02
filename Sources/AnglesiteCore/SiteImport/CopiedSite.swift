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
    /// A list of posts stays behind, because the new site makes its own. It is in ``ResolvedContent/skippedURLs``.
    public func content() -> ResolvedContent {
        let home = home
        let posts = pages.filter { $0.kind == .post }.map { path(of: $0.address) }
            + feeds.flatMap(Self.entries(of:)).compactMap(\.url).map(path(of:))
        var lists: [String] = []
        var captures: [PageCapture] = []
        for var page in pages {
            let isHome = page.address == home?.address
            if !isHome, isList(page, posts: posts) {
                lists.append(page.address)
                continue
            }
            // Some sites say that every page is the home page, or one on another website.
            if let canonical = page.extraction.canonical,
               (key(canonical) == key(url.absoluteString) && !isHome) || !OldWebsite(url: url, host: .other).contains(canonical) {
                page.extraction.canonical = nil
            }
            // The name of the site is in the title of the window.
            if isHome, !page.documentTitle.isEmpty { page.extraction.title = page.documentTitle }
            captures.append(page)
        }

        let snapshot = ImportSnapshot(
            siteURL: url.absoluteString, probes: SiteProbes(feeds: feeds),
            pages: captures.map { CapturedPage(url: $0.address, extraction: $0.extraction) }, assets: [], conversions: [:])
        var resolved = ImportSourceResolver.resolve(snapshot)
        let byAddress = Dictionary(
            captures.map { (ImportSnapshot.normalizeURL($0.extraction.canonical ?? $0.address), $0) }, uniquingKeysWith: { first, _ in first })
        let lang = home?.extraction.lang
        resolved.items = resolved.items.compactMap { item in
            guard let page = byAddress[item.sourceURL] else { return item }
            let new = complete(item, with: page, siteLang: lang)
            guard new.markdown.isEmpty, new.images.isEmpty else { return new }
            resolved.problems.append(ImportProblem(sourceURL: item.sourceURL, message: "The page has no text that could be read"))
            return nil
        }
        if let home, home.kind != .list { resolved.items.append(homeItem(home)) }
        resolved.skippedURLs += lists
        return resolved
    }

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

    /// Adds what only the page itself says to an item, which can come from a feed.
    private func complete(_ item: ImportItem, with page: PageCapture, siteLang: String?) -> ImportItem {
        var item = item
        // A feed and a microformat have a part of the text, or the text without its pictures and links.
        if !page.extraction.markdown.isEmpty { item.markdown = page.extraction.markdown }
        let isPlain = switch item.hint {
        case .none, .article, .note: true
        default: false
        }
        if isPlain {
            switch page.kind {
            case .post: item.hint = .wpPost
            case .page: item.hint = .wpPage
            case .list, nil: if item.rung == .feed { item.hint = .wpPost }
            }
        }
        let isPage = if case .wpPage = item.hint { true } else { false }
        item.title = item.title ?? (item.hint == .note ? nil : page.extraction.title)
        item.excerpt = item.excerpt ?? page.extraction.excerpt
        item.tags = page.tags
        if !isPage { item.author = page.extraction.byline }
        // The new site says the language once for all of its pages.
        item.lang = page.extraction.lang == siteLang ? nil : page.extraction.lang
        return withFiles(item, images: item.images + page.extraction.images)
    }

    private func homeItem(_ page: PageCapture) -> ImportItem {
        let name = ImportSiteConfig.seeds(fromHomepage: CapturedPage(url: page.address, extraction: ExtractionRecord(title: page.documentTitle, markdown: ""))).siteName
        let title = page.extraction.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Search engines show the title, and "Home" says nothing.
        let isPlain = ["", "home", "home page", "homepage"].contains(title.lowercased())
        return withFiles(
            ImportItem(
                sourceURL: ImportSnapshot.normalizeURL(url.absoluteString), title: isPlain ? name : title, markdown: page.extraction.markdown,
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
    private func isList(_ page: PageCapture, posts: [String]) -> Bool {
        guard page.kind == .list else { return false }
        let path = path(of: page.address)
        let segments = path.split(separator: "/").map(String.init)
        let names: Set<String> = ["blog", "news", "posts", "articles", "journal", "archive", "archives", "category", "tag", "tagged", "author", "topic", "topics"]
        return segments.contains { names.contains($0) } || posts.filter { $0.hasPrefix(path + "/") }.count > 1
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
