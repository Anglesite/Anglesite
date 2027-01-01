import Foundation

/// Which pages of a site are the same page in different languages (#2947).
///
/// The connections are in one file of the site, `src/data/translations.json`, and the template's
/// `src/lib/translations.ts` reads it: a connected page shows links to its other languages, and the
/// page and the site map have the `hreflang` links that search engines read. One group for all the
/// languages of a page, and not a list in each page, because search engines ignore the links unless
/// every page has the same ones.
///
/// A page's language comes from its own file when that states one. ``Entry/lang`` is for a page that
/// can't, such as an `.astro` page, whose code the app doesn't rewrite.
public struct PageTranslations: Decodable, Equatable, Sendable {
    /// One page of a group.
    public struct Entry: Decodable, Equatable, Sendable {
        /// The page's address, with a slash at each end.
        public var path: String
        /// The page's file, relative to `Source/`. An entry that was typed by hand can be without it.
        public var file: String?
        /// The page's language, when its own file doesn't state it.
        public var lang: String?

        /// Creates an entry.
        public init(path: String, file: String? = nil, lang: String? = nil) {
            self.path = path
            self.file = file
            self.lang = lang
        }
    }

    /// The pages that are translations of each other, one list for each set.
    public var groups: [[Entry]]

    /// Creates the connections of a site; a site starts with none.
    public init(groups: [[Entry]] = []) {
        self.groups = groups
    }

    /// Where the file is, relative to `Source/`.
    public static let relativePath = "src/data/translations.json"

    /// Reads a site's connections. A site with no file has none.
    ///
    /// - Throws: when the file is there and can't be read, so that a save never replaces something
    ///   that somebody wrote by hand.
    public static func read(under sourceDirectory: URL) throws -> PageTranslations {
        let url = sourceDirectory.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return PageTranslations() }
        return try JSONDecoder().decode(PageTranslations.self, from: Data(contentsOf: url))
    }
}

/// Connects and disconnects the translations of a page, and says what a page is connected to.
///
/// It works out the new text of each file and writes nothing, so that the app can save all of them as
/// one change with one Undo.
public struct PageTranslationsEditor: Sendable {
    /// A page, by its address and its file in `Source/`.
    public struct Page: Equatable, Hashable, Sendable {
        /// The page's address.
        public let path: String
        /// The page's file, relative to `Source/`.
        public let file: String

        /// Creates a page. The address gets the final slash that the site's pages have.
        public init(path: String, file: String) {
            self.path = ContentScaffold.servedRoute(path)
            self.file = file
        }

        /// Whether `entry` is this page. One that was typed by hand can have the address alone.
        func has(_ entry: PageTranslations.Entry) -> Bool {
            entry.file == file || (entry.file == nil && ContentScaffold.servedRoute(entry.path) == path)
        }

        func isIn(_ group: [PageTranslations.Entry]) -> Bool { group.contains(where: has) }
    }

    /// Why visitors don't get a connected page's link.
    public enum Obstacle: Equatable, Sendable {
        /// The page is a draft.
        case draft
        /// The page's file is no longer in the site.
        case missing
        /// An earlier page of the group has the same language.
        case sameLanguage
    }

    /// One of the other languages of a page.
    public struct Translation: Equatable, Sendable, Identifiable {
        /// The page's address, which no two pages share.
        public var id: String { path }
        /// The page's address.
        public let path: String
        /// The page's file, when the connection names it.
        public let file: String?
        /// The page's language tag, or `nil` when it went with the page's file.
        public let language: String?
        /// Why visitors don't see it, or `nil` when they do.
        public let obstacle: Obstacle?
    }

    /// The new text of one file.
    public struct Change: Equatable, Sendable {
        /// The file, relative to `Source/`.
        public let relativePath: String
        /// Its text before the change, or `nil` for a new file.
        public let before: String?
        /// Its text after the change.
        public let after: String

        /// Creates a change.
        public init(relativePath: String, before: String?, after: String) {
            self.relativePath = relativePath
            self.before = before
            self.after = after
        }
    }

    /// Why two pages can't be connected.
    public enum ConnectError: Error, Equatable {
        /// Two pages of the group would have the same language. `file` is the one that has it already.
        case sameLanguage(tag: String, file: String?)
        /// The page's own code states a language, and the app doesn't change that code.
        case statesOtherLanguage(file: String)
    }

    private let sourceDirectory: URL
    /// The text of a page that isn't in the site yet, by its file.
    private var newFiles: [String: String] = [:]

    /// An editor for the site whose `Source/` this is.
    public init(sourceDirectory: URL) {
        self.sourceDirectory = sourceDirectory
    }

    /// The same editor with one page more, which the caller saves together with the changes.
    func withNewFile(_ file: String, contents: String) -> PageTranslationsEditor {
        var editor = self
        editor.newFiles[file] = contents
        return editor
    }

    // MARK: - Reading

    /// The site's own language tag.
    public var siteLanguage: String {
        SiteLanguageAsset.parseSettings(from: text(of: ".site-config") ?? "").lang
    }

    /// The other languages of `page`, in the order of their links.
    public func translations(of page: Page) throws -> [Translation] {
        guard let group = try PageTranslations.read(under: sourceDirectory).groups.first(where: { page.isIn($0) })
        else { return [] }
        var seen: Set<String> = []
        return group.compactMap { entry in
            let language = knownLanguage(of: entry)
            let obstacle: Obstacle? = if isMissing(entry) {
                .missing
            } else if isDraft(entry) {
                .draft
            } else if !seen.insert(self.language(of: entry).lowercased()).inserted {
                .sameLanguage
            } else {
                nil
            }
            guard !page.has(entry) else { return nil }
            return Translation(path: entry.path, file: entry.file, language: language, obstacle: obstacle)
        }
    }

    /// The language tag of `page`: its own, else its connection's, else the site's.
    public func language(of page: Page) -> String {
        let entries = (try? PageTranslations.read(under: sourceDirectory))?.groups.joined()
        return language(of: entries?.first(where: page.has) ?? .init(path: page.path, file: page.file))
    }

    /// Whether the page's own code states its language, so that only somebody who edits that code can
    /// change it.
    public func isLanguageFixed(of page: Page) -> Bool {
        !Self.isFrontmatterFile(page.file) && statedLanguage(ofFile: page.file) != nil
    }

    private func language(of entry: PageTranslations.Entry) -> String { knownLanguage(of: entry) ?? siteLanguage }

    /// `nil` for a page that stated its own language and was deleted. The site's language would be a
    /// guess, and most of the time a wrong one.
    private func knownLanguage(of entry: PageTranslations.Entry) -> String? {
        entry.file.flatMap(statedLanguage) ?? entry.lang.flatMap { $0.isEmpty ? nil : $0 }
            ?? (isMissing(entry) ? nil : siteLanguage)
    }

    private func statedLanguage(ofFile file: String) -> String? {
        text(of: file).flatMap { Self.statedLanguage(in: $0, file: file) }
    }

    /// The language that a page's own file states: `lang` in its frontmatter, or on the layout of an
    /// `.astro` page. The template's `statedInFile` reads the same.
    static func statedLanguage(in contents: String, file: String) -> String? {
        let stated: String
        if isFrontmatterFile(file) {
            stated = PageMetadataEditor.read(contents).lang
        } else {
            let layout = #/<BaseLayout\b(?:[^>"']|"[^"]*"|'[^']*')*?\slang=(?:"([^"]*)"|'([^']*)'|\{\s*["']([^"']*)["']\s*\})/#
            guard let match = contents.firstMatch(of: layout) else { return nil }
            stated = String(match.1 ?? match.2 ?? match.3 ?? "")
        }
        let tag = stated.trimmingCharacters(in: .whitespaces)
        return tag.isEmpty ? nil : tag
    }

    /// `contents` of a new `.astro` page with `language` where its code states one. The code of a page
    /// that is in the site already isn't changed.
    static func changingStatedLanguage(in contents: String, file: String, to language: String) -> String {
        guard !isFrontmatterFile(file) else { return contents }
        let stated = #/(<(?:BaseLayout|html)\b(?:[^>"']|"[^"]*"|'[^']*')*?\slang=)(?:"[^"]*"|'[^']*'|\{\s*["'][^"']*["']\s*\})/#
        return contents.replacing(stated, maxReplacements: 1) { "\($0.1)\"\(language)\"" }
    }

    private static func sameTag(_ one: String, _ other: String) -> Bool { one.lowercased() == other.lowercased() }

    private static func isFrontmatterFile(_ file: String) -> Bool {
        ["md", "mdx", "markdown"].contains((file as NSString).pathExtension.lowercased())
    }

    private func isMissing(_ entry: PageTranslations.Entry) -> Bool {
        guard let file = entry.file, newFiles[file] == nil else { return false }
        return !FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent(file).path)
    }

    private func isDraft(_ entry: PageTranslations.Entry) -> Bool {
        guard let file = entry.file, Self.isFrontmatterFile(file), let text = text(of: file) else { return false }
        return Frontmatter.parse(text)["draft"] == .bool(true)
    }

    private func text(of file: String) -> String? {
        newFiles[file] ?? (try? String(contentsOf: sourceDirectory.appendingPathComponent(file), encoding: .utf8))
    }

    // MARK: - Changing

    /// The changes that make `translation` a translation of `page`, and of every page that either one
    /// is connected to already. An empty language tag is the site's language.
    ///
    /// The language goes into the page's own file when that can state it. A deleted page gives up its
    /// language to a new one.
    ///
    /// - Throws: ``ConnectError``, or the error of a connections file that can't be read.
    public func connect(
        _ page: Page, language pageLanguage: String, to translation: Page, language translationLanguage: String
    ) throws -> [Change] {
        var connections = try connectionsText()
        var changes: [Change] = []
        let site = siteLanguage
        let chosen = [page.file: pageLanguage, translation.file: translationLanguage].mapValues { $0.isEmpty ? site : $0 }

        // The first group that has one of the two pages keeps its place in the file.
        let known = Set([page, translation].compactMap { connections.groups.firstIndex(where: $0.isIn) }).sorted()
        if known.isEmpty {
            try connections.appendGroup([.init(path: page.path, file: page.file)])
        } else if known.count == 2 {
            try connections.merge(group: known[1], into: known[0])
        }
        let group = known.first ?? connections.groups.count - 1

        for page in [page, translation] {
            let stated = statedLanguage(ofFile: page.file)
            var entry = PageTranslations.Entry(path: page.path, file: page.file)
            if let wanted = chosen[page.file], !Self.sameTag(stated ?? site, wanted) {
                if let change = stateLanguage(wanted, inFile: page.file) {
                    changes.append(change)
                } else if stated == nil {
                    entry.lang = wanted
                } else {
                    throw ConnectError.statesOtherLanguage(file: page.file)
                }
            }
            if let index = connections.groups[group].firstIndex(where: page.has) {
                try connections.set(entry, at: index, inGroup: group)
            } else {
                try connections.append(entry, toGroup: group)
            }
        }

        var languages: [String: String?] = [:]
        for entry in connections.groups[group] where !isMissing(entry) {
            let tag = entry.file.flatMap { chosen[$0] } ?? language(of: entry)
            if let other = languages[tag.lowercased()] {
                // Name the page that had the language first, and not the one that is being added.
                throw ConnectError.sameLanguage(tag: tag, file: entry.file == translation.file ? other : entry.file)
            }
            languages[tag.lowercased()] = .some(entry.file)
        }
        for (index, entry) in connections.groups[group].enumerated().reversed() where isMissing(entry) {
            let isReplaced = knownLanguage(of: entry).map { languages.keys.contains($0.lowercased()) } ?? false
            if isReplaced || [page.path, translation.path].contains(entry.path) {
                try connections.removeEntry(at: index, fromGroup: group)
            }
        }
        return changes + [change(to: connections)].compactMap { $0 }
    }

    /// The changes that take the page at `path` out of the group of `page`. The other pages stay
    /// connected, and each page keeps its language.
    public func disconnect(path: String, from page: Page) throws -> [Change] {
        var connections = try connectionsText()
        guard let group = connections.groups.firstIndex(where: page.isIn),
              let index = connections.groups[group].firstIndex(where: { $0.path == path }) else { return [] }
        // An entry alone connects nothing, but it can be the only place that has its page's language.
        func isNeededAlone(_ entry: PageTranslations.Entry) -> Bool { entry.lang != nil && !isMissing(entry) }
        if isNeededAlone(connections.groups[group][index]) {
            try connections.separateEntry(at: index, inGroup: group)
        } else {
            try connections.removeEntry(at: index, fromGroup: group)
        }
        if connections.groups[group].count < 2, !connections.groups[group].contains(where: isNeededAlone) {
            try connections.removeGroup(at: group)
        }
        return [change(to: connections)].compactMap { $0 }
    }

    /// Writes `changes` to the site at `sourceDirectory`: all of them or, when one can't be written, none.
    public static func write(_ changes: [Change], under sourceDirectory: URL) throws {
        var written: [Change] = []
        do {
            for change in changes {
                let url = sourceDirectory.appendingPathComponent(change.relativePath)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try change.after.write(to: url, atomically: true, encoding: .utf8)
                written.append(change)
            }
        } catch {
            for change in written {
                let url = sourceDirectory.appendingPathComponent(change.relativePath)
                if let before = change.before {
                    try? before.write(to: url, atomically: true, encoding: .utf8)
                } else {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            throw error
        }
    }

    /// `language` in the page's own frontmatter, or `nil` when the page has none or the site's content
    /// config refuses the field there, which would stop the site's build.
    private func stateLanguage(_ language: String, inFile file: String) -> Change? {
        guard Self.isFrontmatterFile(file), let before = text(of: file) else { return nil }
        let parts = file.split(separator: "/")
        if parts.count > 3, parts[0] == "src", parts[1] == "content",
           !FrontmatterSchemaReader.refusedFields(
               ["lang"], inCollection: String(parts[2]), siteDirectory: sourceDirectory).isEmpty { return nil }
        var metadata = PageMetadataEditor.read(before)
        metadata.lang = language
        return Change(relativePath: file, before: before, after: PageMetadataEditor.write(metadata, into: before))
    }

    private func connectionsText() throws -> PageTranslationsText {
        let url = sourceDirectory.appendingPathComponent(PageTranslations.relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return try PageTranslationsText(nil) }
        return try PageTranslationsText(String(contentsOf: url, encoding: .utf8))
    }

    private func change(to connections: PageTranslationsText) -> Change? {
        let before = text(of: PageTranslations.relativePath)
        guard before != connections.text else { return nil }
        return Change(relativePath: PageTranslations.relativePath, before: before, after: connections.text)
    }

    // MARK: - The site's layout

    /// Whether the site's pages show the links.
    public enum Layout: Equatable, Sendable {
        /// They do.
        case showsLinks
        /// The layout is the template's from before #2947. This change makes it show them.
        case older(Change)
        /// The layout is the owner's own, so the app leaves it alone. Only the site map has the links.
        case ownersOwn
    }

    /// The layout that every page of a site has.
    public static let layoutPath = ProfileLinksLayoutMigration.layoutPath
    /// The template files that the layout loads. The app keeps both current in each site.
    static let filesTheLayoutLoads = ["src/lib/LanguageLinks.astro", "src/lib/translations.ts"]

    /// The template's change to the layout, as text edits: every template and theme pack since July
    /// 2026 has each of these lines exactly once. None of them comes between the lines of
    /// ``ProfileLinksLayoutMigration``, so that a site can get the two changes in either order.
    static let layoutEdits: [StandardSiteLayoutMigration.Edit] = [
        .init(
            old: "\nimport { readConfig, siteLang } from \"../../scripts/config\";\n",
            new: """

                import { readConfig, siteLang } from "../../scripts/config";
                import LanguageLinks from "../lib/LanguageLinks.astro";
                import { pageTranslations } from "../lib/translations.ts";

                """),
        .init(
            old: "\nconst effectiveLang = lang || frontmatter?.lang || siteLang();\n",
            new: """

                const translations = pageTranslations(Astro.url.pathname);
                const effectiveLang = lang || frontmatter?.lang || translations.lang || siteLang();

                """),
        .init(
            old: "\n    <slot name=\"head\" />\n",
            new: """

                    <slot name="head" />
                    {translations.alternates.map(({ hreflang, path }) => (
                      <link rel="alternate" hreflang={hreflang} href={new URL(path, Astro.site ?? Astro.url).href} />
                    ))}

                """),
        .init(
            old: "\n    <main id=\"main\"",
            new: "\n    <LanguageLinks links={translations.links} />\n    <main id=\"main\""),
    ]

    /// The state of the site's layout.
    public func layout() -> Layout {
        guard let contents = text(of: Self.layoutPath) else { return .ownersOwn }
        if contents.contains("<LanguageLinks") { return .showsLinks }
        guard Self.filesTheLayoutLoads.allSatisfy({ text(of: $0) != nil }), !contents.contains("pageTranslations"),
              let updated = StandardSiteLayoutMigration.updating(contents, with: Self.layoutEdits) else { return .ownersOwn }
        return .older(Change(relativePath: Self.layoutPath, before: contents, after: updated))
    }

    // MARK: - Words

    /// The name of a language for the owner, in `locale`. It has the country only when another of
    /// `tags` is the same language, such as the English of two countries.
    public static func languageName(_ tag: String, among tags: [String] = [], locale: Locale = .current) -> String {
        func code(_ tag: String) -> String { tag.split(separator: "-").first.map { $0.lowercased() } ?? "" }
        let needsAll = tags.contains { $0.lowercased() != tag.lowercased() && code($0) == code(tag) }
        let name = needsAll ? locale.localizedString(forIdentifier: tag) : locale.localizedString(forLanguageCode: code(tag))
        return name.flatMap { $0.isEmpty ? nil : $0 } ?? tag
    }
}
