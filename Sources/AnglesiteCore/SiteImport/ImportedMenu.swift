import Foundation

/// The navigation menu of the site that an import reads, with the addresses of the old site (#2945).
///
/// WordPress keeps a menu in one of two ways. With a classic theme, each link is an item of its own. With
/// a block theme, one item holds the whole menu as blocks.
public struct ImportedMenu: Sendable, Equatable {
    /// A link, with the links under it. WordPress has no limit for the levels.
    public struct Link: Codable, Sendable, Equatable {
        /// The words that a visitor sees.
        public var label: String
        /// The address on the old site, or `nil` for a title that opens nothing.
        public var url: String?
        /// The links under this one.
        public var links: [Link]

        /// A link, with the links under it.
        public init(label: String, url: String?, links: [Link] = []) {
            self.label = label
            self.url = url
            self.links = links
        }
    }

    /// The address of the old site, which tells its own pages from other sites.
    public var siteURL: String
    /// The links at the top.
    public var links: [Link]

    /// A menu with these links.
    public init(siteURL: String, links: [Link]) {
        self.siteURL = siteURL
        self.links = links
    }

    // MARK: Reading an export

    /// The main menu in a WordPress export, or `nil` when the export has none.
    ///
    /// An export doesn't say which menu is at the top of the site. A menu with a name such as "Main" or
    /// "Primary" goes first, one with a name such as "Footer" goes last, and then the longest one wins.
    public init?(channel: WXRChannel, entries: [WXREntry]) {
        let published = entries.filter { $0.status == "publish" }
        let byID = Dictionary(published.compactMap { entry in entry.id.map { ($0, entry) } }, uniquingKeysWith: { first, _ in first })
        // A block theme shows only its own kind, and an older theme's menus stay in the export.
        let blockMenus = Self.blockMenus(in: published, byID: byID)
        let menus = blockMenus.isEmpty
            ? Self.classicMenus(in: published, byID: byID, termNames: channel.termNames) : blockMenus
        guard let main = menus.enumerated().max(by: { first, second in
            let ranks = (Self.rank(first.element), Self.rank(second.element))
            return ranks.0 == ranks.1 ? first.offset > second.offset : ranks.0 < ranks.1
        }) else { return nil }
        self.init(siteURL: channel.link ?? "", links: main.element.links)
    }

    private typealias Named = (name: String, links: [Link])

    private static func rank(_ menu: Named) -> (Int, Int) {
        func says(_ words: String...) -> Bool { words.contains { menu.name.localizedCaseInsensitiveContains($0) } }
        func count(_ links: [Link]) -> Int { links.reduce(links.count) { $0 + count($1.links) } }
        let place = says("foot", "bottom", "social", "legal") ? 0 : says("main", "primary", "header", "top", "nav") ? 2 : 1
        return (place, count(menu.links))
    }

    private static func classicMenus(
        in entries: [WXREntry], byID: [String: WXREntry], termNames: [String: String]
    ) -> [Named] {
        var names: [String] = []
        var items: [String: [(id: String, item: WXREntry.MenuItem, title: String?)]] = [:]
        for entry in entries {
            guard let item = entry.menuItem, let id = entry.id else { continue }
            if items[item.menu] == nil { names.append(item.menu) }
            items[item.menu, default: []].append((id, item, entry.title))
        }
        return names.map { name in
            let all = (items[name] ?? []).sorted { $0.item.order < $1.item.order }
            let ids = Set(all.map(\.id))
            let children = Dictionary(grouping: all) { ids.contains($0.item.parent) ? $0.item.parent : "" }
            func links(under parent: String) -> [Link] {
                (children[parent] ?? []).map { id, item, title in
                    let target = item.type == "post_type" ? byID[item.objectID] : nil
                    // WordPress keeps the words only when they aren't the title of the page or the category.
                    let label = plain(title)
                    let name = item.type == "taxonomy" ? termNames[item.objectID] : target?.title
                    // Only a link that the owner typed has an address. This is the plain address of the others.
                    let url = item.type == "custom" ? item.url : "/?\(item.object)=\(item.objectID)"
                    return Link(
                        label: label.isEmpty ? plain(name) : label, url: target?.link ?? url, links: links(under: id))
                }
            }
            return (name: name, links: links(under: ""))
        }
    }

    private static func blockMenus(in entries: [WXREntry], byID: [String: WXREntry]) -> [Named] {
        entries.filter { $0.postType == "wp_navigation" }
            .map { (name: $0.title ?? "", links: blockLinks(in: $0.contentEncoded, byID: byID)) }
            .filter { !$0.links.isEmpty }
    }

    /// The links in the blocks of a navigation. An opening comment without its slash at the end has other
    /// blocks in it, up to its closing comment.
    private static func blockLinks(in content: String, byID: [String: WXREntry]) -> [Link] {
        struct Attributes: Decodable {
            var label: String?
            var url: String?
            var id: Int?
            var kind: String?
        }
        let block = #/<!--\s+(/)?wp:(navigation-link|navigation-submenu|home-link)\s+(\{.*?\}\s+)?(/)?-->/#
        var stack = [Link(label: "", url: nil)]
        func close() {
            guard stack.count > 1 else { return }
            let link = stack.removeLast()
            stack[stack.count - 1].links.append(link)
        }
        for match in content.matches(of: block) {
            if match.output.1 != nil {
                close()
                continue
            }
            let json = Data((match.output.3.map(String.init) ?? "{}").utf8)
            let attributes = (try? JSONDecoder().decode(Attributes.self, from: json)) ?? Attributes()
            let target = attributes.kind == "post-type" ? attributes.id.flatMap { byID[String($0)] } : nil
            let isHome = match.output.2 == "home-link"
            stack.append(Link(
                label: plain(attributes.label ?? target?.title ?? (isHome ? "Home" : nil)),
                url: isHome ? "/" : target?.link ?? attributes.url))
            if match.output.4 != nil { close() }
        }
        while stack.count > 1 { close() }
        return stack[0].links
    }

    /// The words of a title, without the tags that a theme's icons need.
    private static func plain(_ title: String?) -> String {
        decodeHTMLEntities((title ?? "").replacing(#/<[^>]*>/#, with: ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Making the new menu

    /// The menu of the new site, and what isn't in it.
    public struct Result: Sendable, Equatable {
        /// The links and folders.
        public var menu: SiteMenu
        /// The words of each link to a page that isn't in the new site.
        public var leftOut: [String]
    }

    /// The menu with the addresses of the new site.
    ///
    /// A link with other links under it becomes a folder. A folder opens and has no page of its own, so its
    /// first link opens the page that the title opened before. Deeper levels go into the same folder.
    /// An item that had a password is a draft or isn't in the new site, so no link opens it.
    ///
    /// - Parameters:
    ///   - classified: The posts and pages of the import, with their places in the new site.
    ///   - routes: The other pages of the new site.
    public func resolved(for classified: [ClassifiedItem], routes: Set<String> = []) -> Result {
        let served = Dictionary(
            classified.filter { !$0.item.hadPassword }.map { (Self.key($0.item.sourceURL), RedirectsEmitter.servedPath(for: $0.destination)) },
            uniquingKeysWith: { first, _ in first })
        // The template can have a page of its own at the same address, such as About.
        let closed = Set(classified.filter(\.item.hadPassword).map { Self.key($0.item.sourceURL) })
        var leftOut: [String] = []

        func entry(_ link: Link) -> SiteMenu.Item? {
            switch address(of: link.url, served: served, closed: closed, routes: routes) {
            case .some(let path) where !link.label.isEmpty: return SiteMenu.Item(label: link.label, path: path)
            case .some: return nil
            case .none:
                if !Self.opensNothing(link.url), !link.label.isEmpty { leftOut.append(link.label) }
                return nil
            }
        }
        func flat(_ links: [Link]) -> [SiteMenu.Item] {
            links.flatMap { link in [entry(link)].compactMap { $0 } + flat(link.links) }
        }
        let items = links.flatMap { link -> [SiteMenu.Item] in
            let own = [entry(link)].compactMap { $0 }
            let inside = flat(link.links)
            // With no title there is no folder to open.
            guard !inside.isEmpty, !link.label.isEmpty else { return own + inside }
            let first = own.filter { page in !inside.contains { $0.path == page.path } }
            return [SiteMenu.Item(label: link.label, links: first + inside)]
        }
        return Result(menu: SiteMenu(items), leftOut: leftOut)
    }

    /// Writes the menu into the new site, and what isn't in it into the import's report. A menu that
    /// can't be written doesn't stop the import.
    ///
    /// - Parameters:
    ///   - content: What the import wrote.
    ///   - now: The time that the import used, so that each address is the same as there.
    ///   - sourceDirectory: The new site's `Source/`.
    ///   - templateDirectory: The app's own template.
    ///   - report: The report of this import. The caller saves it.
    public func install(
        for content: ResolvedContent, now: Date, sourceDirectory: URL, templateDirectory: URL, report: inout ImportReport
    ) {
        let result = resolved(
            for: ContentClassifier.classify(content, now: now),
            routes: Set(SiteMenuPages.pages(in: sourceDirectory).map(\.path)))
        if !result.leftOut.isEmpty { report.menuLinksLeftOut = result.leftOut }
        guard !result.menu.items.isEmpty else { return }
        do {
            _ = try SiteMenuStore(sourceDirectory: sourceDirectory, templateDirectory: templateDirectory).save(result.menu)
        } catch {
            report.writeProblems.append(ImportProblem(
                sourceURL: SiteMenuStore.path, message: "Could not write the menu: \(error.localizedDescription)",
                kind: .menuNotSaved))
        }
    }

    private static func opensNothing(_ url: String?) -> Bool {
        ["", "#"].contains(url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }

    /// The address on the new site, or `nil` for a page that isn't there or an address that a menu can't open.
    private func address(
        of url: String?, served: [String: String], closed: Set<String>, routes: Set<String>
    ) -> String? {
        guard let url = url?.trimmingCharacters(in: .whitespacesAndNewlines), !Self.opensNothing(url),
              let address = SiteMenu.address(from: url) else { return nil }
        if address.hasPrefix("#") { return address }
        // An export without the site's address still has paths and the addresses of other sites.
        guard let site = WebAddress(siteURL) ?? WebAddress("https://site.invalid/"),
              let target = WebAddress(address, relativeTo: site) else { return nil }
        if !target.isWeb || Self.host(target) != Self.host(site) { return address }
        let end = target.fragment.map { "#\($0)" } ?? ""
        let key = Self.key(target.url?.absoluteString ?? address)
        if let path = served[key] { return path + end }
        if key == Self.key(siteURL) || key.isEmpty { return "/" + end }
        guard !closed.contains(key) else { return nil }
        return routes.contains(key + "/") ? key + "/" + end : nil
    }

    private static func host(_ address: WebAddress) -> String {
        let host = address.host ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The part of an address that tells the pages of one site apart: the path without its last slash, and
    /// the query, which an address such as `/?page_id=2` needs.
    private static func key(_ url: String) -> String {
        guard let parts = URLComponents(string: url) else { return url }
        let path = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        return path + (parts.query.map { "?\($0)" } ?? "")
    }
}
