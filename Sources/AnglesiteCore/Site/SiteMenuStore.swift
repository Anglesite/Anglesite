import Foundation

/// Reads and writes `Source/src/data/menu.json`, the site's navigation menu (#2945).
///
/// The file is site content, so it is in the site's git repository. The template's
/// `src/lib/site-menu.ts` reads it when the site builds.
public struct SiteMenuStore: Sendable {
    /// The file, relative to `Source/`.
    public static let path = "src/data/menu.json"
    /// The links to a new site's first pages, relative to `Source/` and to the template. The site shows
    /// them while it has no menu of its own.
    static let firstLinksPath = "src/data/first-links.json"

    /// Why a site can't show a menu.
    public enum InstallError: Error, Equatable, Sendable {
        /// The layout has no place for the menu: this mark of Anglesite isn't in it any more.
        case noPlace(String)
        /// The app's own template has no such file.
        case missingTemplateFile(String)
    }

    private let sourceDirectory: URL
    private let templateDirectory: URL?
    private let store: CodableFileStore<[SiteMenu.Item]>

    /// The menu of the site whose `Source/` this is. `templateDirectory` is the app's own template, for a
    /// site that has a theme pack's links or that needs the template's component.
    public init(sourceDirectory: URL, templateDirectory: URL?, fileManager: FileManager = .default) {
        self.sourceDirectory = sourceDirectory
        self.templateDirectory = templateDirectory
        store = .json(
            fileURL: sourceDirectory.appendingPathComponent(Self.path), fileManager: fileManager,
            outputFormatting: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// The menu that the site shows now: its own, or else the four links of the older `MENU_ITEM_`
    /// settings, or else the links to its first pages.
    ///
    /// - Throws: A read error when the site has a menu file that can't be read.
    public func load() throws -> SiteMenu {
        if let items = try store.load() { return SiteMenu(items) }
        let settings = settingsLinks()
        return SiteMenu(settings.isEmpty ? firstLinks() : settings)
    }

    /// Writes the menu, and makes the site show it.
    ///
    /// - Returns: The files that changed, relative to `Source/`.
    /// - Throws: A ``SiteMenu/Problem`` or an ``InstallError`` with nothing written, or a write error.
    public func save(_ menu: SiteMenu) throws -> [String] {
        let items = try menu.completed().items
        let changed = try SiteMenuInstaller.install(sourceDirectory: sourceDirectory, templateDirectory: templateDirectory)
        try store.save(items)
        return changed + [Self.path]
    }

    /// Whether the menu shows beside a header that the owner made. Such a header can have links of its own.
    public var showsBesideOwnHeader: Bool {
        SiteMenuInstaller.hasHeader(in: sourceDirectory)
            && !SiteMenuInstaller.headerShowsMenu(in: sourceDirectory)
            && SiteMenuInstaller.earlierHeader(in: sourceDirectory) == nil
    }

    private func settingsLinks() -> [SiteMenu.Item] {
        guard let config = try? String(
            contentsOf: sourceDirectory.appendingPathComponent(".site-config"), encoding: .utf8) else { return [] }
        return (1...4).compactMap { number in
            guard let label = SiteConfigFile.value(forKey: "MENU_ITEM_\(number)_LABEL", in: config), !label.isEmpty,
                  let path = SiteConfigFile.value(forKey: "MENU_ITEM_\(number)_PATH", in: config), !path.isEmpty
            else { return nil }
            return SiteMenu.Item(label: label, path: path)
        }
    }

    /// `src/data/first-links.json`, without the pages that the site doesn't have.
    private func firstLinks() -> [SiteMenu.Item] {
        struct FirstLink: Decodable {
            let path: String
            let label: String
            let needs: String?
        }
        // A site of a theme pack from before the pack had this file shows the pack's own links.
        let pack = SiteMenuInstaller.earlierHeader(in: sourceDirectory)?.pack
        let folder = pack.flatMap { name in templateDirectory?.appendingPathComponent("packs/\(name)") } ?? sourceDirectory
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.firstLinksPath)),
              let links = try? JSONDecoder().decode([FirstLink].self, from: data) else { return [] }
        let routes = Set(SiteMenuPages.pages(in: sourceDirectory).map(\.path))
        return links.compactMap { link in
            guard routes.contains(link.path) else { return nil }
            if let needs = link.needs, !hasEntry(in: needs) { return nil }
            return SiteMenu.Item(label: link.label, path: link.path)
        }
    }

    private func hasEntry(in collection: String) -> Bool {
        let folder = sourceDirectory.appendingPathComponent("src/content/\(collection)")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.contains { !$0.hasPrefix(".") }
    }
}

/// The pages of a site that a menu can link to.
public enum SiteMenuPages {
    /// A page, with the name that a link to it starts with.
    public struct Page: Sendable, Equatable, Identifiable {
        /// The address.
        public var id: String { path }
        /// The page's address on the site, such as `/hours/`.
        public let path: String
        /// Its address in words, such as "Opening hours" for `/opening-hours/`.
        public let name: String
    }

    /// The pages under `src/pages/`, the home page first and then by address. Feeds, the page for a
    /// missing page and pages with a changing part (`[slug].astro`) aren't pages to link to.
    public static func pages(in sourceDirectory: URL, fileManager: FileManager = .default) -> [Page] {
        let root = sourceDirectory.appendingPathComponent("src/pages")
        guard let paths = fileManager.enumerator(atPath: root.path) else { return [] }
        var routes = Set<String>()
        for case let path as String in paths {
            // Windows has the other slash.
            let parts = path.split { $0 == "/" || $0 == "\\" }.map(String.init)
            guard let file = parts.last, !parts.contains(where: { $0.hasPrefix("_") || $0.hasPrefix(".") || $0.contains("[") }),
                  let dot = file.lastIndex(of: "."), ["astro", "md", "mdx", "html"].contains(file[file.index(after: dot)...])
            else { continue }
            let name = String(file[..<dot])
            guard name != "404", name != "500", !name.contains(".") else { continue }
            let route = parts.dropLast() + (name == "index" ? [] : [name])
            routes.insert(route.isEmpty ? "/" : "/" + route.joined(separator: "/") + "/")
        }
        return routes.sorted().map { Page(path: $0, name: name(of: $0)) }
    }

    private static func name(of route: String) -> String {
        guard let last = route.split(separator: "/").last else { return "Home" }
        let words = last.replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
