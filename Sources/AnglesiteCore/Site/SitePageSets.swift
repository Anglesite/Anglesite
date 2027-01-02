import Foundation

/// The pages that a site gets when it has content for them.
///
/// A new site starts with a few pages: home, About, the blog and the IndieWeb page. `scaffold.sh`
/// leaves the template's other pages out: the list and feeds of each other post type, tags, the
/// timeline, the blogroll, the resume, the community pages and search. This type copies a set of
/// them from the app's template when the site first needs it, so a page about notes exists on a
/// site that has a note.
///
/// `.site-config` keeps the names of the sets that a site already got (``ledgerKey``). So each set
/// is added only once, and a page that the owner deletes stays deleted. A site without that key was
/// made before this existed, or not by Anglesite. It has the pages it has, and nothing is added.
public enum SitePageSets {
    /// The `.site-config` key with the names of the sets that this site already got, separated by
    /// commas. `scaffold.sh` writes it.
    public static let ledgerKey = "PAGE_SETS"

    /// The `.site-config` key with the time zone that visitors read an event's times in, for example
    /// `America/Los_Angeles` (`siteTimeZone` in the template's `scripts/config.ts`). An entry has its
    /// times in UTC, and the container that builds the site is in UTC too, so only this Mac knows.
    public static let timeZoneKey = "TIME_ZONE"

    /// How many entries a site has before it gets the search page. With fewer, the lists on the
    /// site show everything there is.
    public static let entriesForSearch = 10

    /// Some of the template's pages that belong together.
    struct PageSet: Sendable, Equatable {
        /// The name in ``SitePageSets/ledgerKey``, and the set's route: `notes` for `/notes/`.
        let name: String
        /// The set's files and folders, relative to the site's `Source/`.
        let paths: [String]

        init(_ name: String, _ paths: [String]? = nil) {
            self.name = name
            self.paths = paths ?? ["src/pages/\(name)"]
        }
    }

    /// The post types that have a list page and feeds of their own. The blog is on every site.
    static let listedCollections = [
        "albums", "articles", "bookmarks", "checkins", "likes", "notes", "photos", "replies", "reposts", "rsvps",
    ]

    /// Every set. `scaffold.sh` leaves out exactly these paths (`SitePageSetsTests`).
    static let all: [PageSet] = listedCollections.map { PageSet($0) } + [
        PageSet("events"),
        // Only the list. The page of one item is on every site, so that a new item, which is a draft,
        // has a page in the preview.
        PageSet("items", ["src/pages/items/index.astro"]),
        PageSet("blogroll", ["src/pages/blogroll", "src/pages/blogroll.opml.ts"]),
        PageSet("community"),
        PageSet("resume", ["src/pages/resume.astro"]),
        PageSet("search", ["src/pages/search.astro"]),
        PageSet("tags"),
        PageSet("timeline"),
    ]

    /// Adds the pages that the site's content needs now and that it never got.
    ///
    /// A page that the site already has at the same address is the site's own: it is kept, and the
    /// set counts as added. So does a theme's or an import's.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/`.
    ///   - templateDirectory: The app's template, which has the pages.
    ///   - requested: Sets to add whatever the site's content is, for example `community` on a new
    ///     community site.
    /// - Returns: The paths that were written, relative to `sourceDirectory`, `.site-config`
    ///   included. Empty when there was nothing to add.
    /// - Throws: A read or write error. The site is then as it was.
    @discardableResult
    public static func addNeeded(
        sourceDirectory: URL, templateDirectory: URL, requested: Set<String> = []
    ) throws -> [String] {
        try add(sourceDirectory: sourceDirectory, templateDirectory: templateDirectory, requested: requested)?.paths ?? []
    }

    /// What one pass of ``addNeeded(sourceDirectory:templateDirectory:requested:)`` did, to undo it.
    private struct Addition {
        /// The site files that were written, `.site-config` last.
        let paths: [String]
        /// The sets that the site had before.
        let earlierSets: [String]
    }

    private static func add(
        sourceDirectory: URL, templateDirectory: URL, requested: Set<String>
    ) throws -> Addition? {
        guard let added = ledger(in: try WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory)) else { return nil }
        let missing = all.filter { !added.contains($0.name) }
        guard !missing.isEmpty else { return nil }
        let needed = requested.union(neededSets(
            sourceDirectory: sourceDirectory, among: Set(missing.map(\.name))))

        var written: [String] = []
        do {
            var recorded: [String] = []
            for set in missing where needed.contains(set.name) {
                if !hasPage(at: set.name, sourceDirectory: sourceDirectory) {
                    guard let files = files(
                        for: set, templateDirectory: templateDirectory,
                        notIn: { isFile($0, in: sourceDirectory) }) else { continue }
                    // The page itself comes last: a pass that stops here finds the address free again.
                    for path in files.filter({ !isPage($0, at: set.name) }) + files.filter({ isPage($0, at: set.name) }) {
                        let destination = sourceDirectory.appendingPathComponent(path)
                        try FileManager.default.createDirectory(
                            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try FileManager.default.copyItem(at: templateDirectory.appendingPathComponent(path), to: destination)
                        written.append(path)
                    }
                }
                recorded.append(set.name)
            }
            guard !recorded.isEmpty else { return nil }
            try SiteConfigFile.update(in: sourceDirectory) { contents in
                let names = (ledger(in: contents) ?? []) + recorded
                var entries = [(key: ledgerKey, value: names.joined(separator: ","))]
                // An imported site has no such key, and gets it with its first event.
                if recorded.contains("events"), SiteConfigFile.value(forKey: timeZoneKey, in: contents) == nil {
                    entries.append((key: timeZoneKey, value: TimeZone.current.identifier))
                }
                contents = SiteConfigFile.upsert(entries, into: contents)
            }
        } catch {
            remove(written, from: sourceDirectory)
            throw error
        }
        return Addition(paths: written + [WebsiteAnalyticsAsset.configRelativePath], earlierSets: added)
    }

    private static func remove(_ paths: [String], from sourceDirectory: URL) {
        for path in paths {
            let file = sourceDirectory.appendingPathComponent(path)
            try? FileManager.default.removeItem(at: file)
            // A folder that is left empty was made for the file.
            let folder = file.deletingLastPathComponent()
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    /// Adds the pages that the site needs now, and saves them in the site's history in a commit of
    /// their own. Best-effort, because it follows a change that already succeeded. The preview and a
    /// publish read the site's history, so pages that can't be saved there are taken out again, and
    /// the next content change, publish or open tries again. When the app quits before the commit, the
    /// next pass commits the pages.
    public static func addNeededAndCommit(
        sourceDirectory: URL,
        templateDirectory: URL? = TemplateRuntime.resolve().url,
        gitCommitBatch: (@Sendable (URL, [String], String) async -> String?)? = nil
    ) async {
        guard let templateDirectory else { return }
        // Resolved here, not as a default argument: see `ExistingSiteMigration.run` (#1990).
        let gitCommitBatch = gitCommitBatch ?? InboxSubmissionCommitter.processGitCommitBatch
        // One pass at a time, so that none skips a file that another is about to take out again. Not
        // the site's own turn: the commit takes that one itself, and would wait for this for ever.
        await SiteHistoryQueue.run(in: sourceDirectory.appendingPathComponent("src/pages")) {
            let addition = try? add(sourceDirectory: sourceDirectory, templateDirectory: templateDirectory, requested: [])
            let unsaved = await unsavedFiles(sourceDirectory: sourceDirectory, templateDirectory: templateDirectory)
            let paths = Set(addition?.paths ?? []).union(unsaved)
            guard !paths.isEmpty else { return }
            let message = "feat: add the pages that this site's content needs"
            guard await gitCommitBatch(
                sourceDirectory, paths.union([WebsiteAnalyticsAsset.configRelativePath]).sorted(), message) == nil,
                let addition else { return }
            remove(Array(addition.paths.dropLast()), from: sourceDirectory)
            try? SiteConfigFile.update(in: sourceDirectory) { contents in
                contents = SiteConfigFile.upsert([(ledgerKey, addition.earlierSets.joined(separator: ","))], into: contents)
            }
        }
    }

    /// The files of the site's sets that its history doesn't have: the app quit before it could
    /// commit them. Only files with the template's own text, so work that the owner didn't finish in
    /// another app stays theirs to commit.
    private static func unsavedFiles(sourceDirectory: URL, templateDirectory: URL) async -> [String] {
        guard let config = try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory),
              let added = ledger(in: config),
              let uncommitted = await ExistingSiteMigrationCommitter.uncommittedPaths(sourceDirectory), !uncommitted.isEmpty
        else { return [] }
        func isUnsaved(_ path: String) -> Bool {
            // A folder that is new as a whole is one path, with `/` at its end.
            uncommitted.contains { $0 == path || ($0.hasSuffix("/") && path.hasPrefix($0)) }
                && FileManager.default.contentsEqual(
                    atPath: sourceDirectory.appendingPathComponent(path).path,
                    andPath: templateDirectory.appendingPathComponent(path).path)
        }
        let paths = all.filter { added.contains($0.name) }.flatMap { set in
            files(for: set, templateDirectory: templateDirectory,
                  notIn: { isFile($0, in: sourceDirectory) && !isUnsaved($0) }) ?? []
        }
        return Set(paths).filter(isUnsaved).sorted()
    }

    /// Counts sets as added, for a site whose own pages have what those sets are for.
    static func markAdded(_ names: [String], in config: inout String) {
        guard !names.isEmpty else { return }
        let earlier = ledger(in: config) ?? []
        let all = earlier + names.filter { !earlier.contains($0) }
        config = SiteConfigFile.upsert([(key: ledgerKey, value: all.joined(separator: ","))], into: config)
    }

    /// The sets that a site got, or `nil` for a site that doesn't keep count.
    private static func ledger(in config: String) -> [String]? {
        SiteConfigFile.value(forKey: ledgerKey, in: config).map {
            $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    // MARK: - What the site needs

    /// The sets among `names` that the content under `sourceDirectory` asks for. A draft asks for
    /// nothing, because visitors would find a list with nothing in it.
    static func neededSets(sourceDirectory: URL, among names: Set<String>) -> Set<String> {
        let content = sourceDirectory.appendingPathComponent("src/content", isDirectory: true)
        var needed: Set<String> = []
        let lists = listedCollections.filter { !entries(in: content.appendingPathComponent($0)).isEmpty }
        needed.formUnion(lists)
        // The timeline puts the blog and the other types together. The home page links to it, so
        // visitors find the first list too.
        if !lists.isEmpty { needed.insert("timeline") }
        // Not post types: these are not in the timeline and have no feed of new entries.
        for name in ["blogroll", "events", "items"] where !entries(in: content.appendingPathComponent(name)).isEmpty {
            needed.insert(name)
        }
        // A site's own collection of that name has other fields, and Anglesite's list can't show them.
        if !needed.isDisjoint(with: ["events", "items"]) {
            for collection in FrontmatterSchemaReader.declaredCollections(siteDirectory: sourceDirectory).collections
            where collection.isSiteOwn || (collection.name == "events" && collection.isWithoutField("start")) {
                needed.remove(collection.name)
            }
        }
        // Only these collections have a `tags` field (`TAGGED_COLLECTIONS` in `src/lib/collections.ts`).
        if names.contains("tags"), ["blog", "notes", "articles", "photos", "albums", "bookmarks"].contains(where: { collection in
            entries(in: content.appendingPathComponent(collection)).contains(where: hasTags)
        }) { needed.insert("tags") }
        if names.contains("search"), entryCount(in: content) >= entriesForSearch { needed.insert("search") }
        if FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent("src/data/resume.json").path) {
            needed.insert("resume")
        }
        if ["data/community-members", "data/community-posts"].contains(where: {
            !files(in: sourceDirectory.appendingPathComponent($0), extension: "json").isEmpty
        }) { needed.insert("community") }
        return needed.intersection(names)
    }

    /// How many entries of every type visitors can see. A blogroll entry, a member and a message from
    /// the contact form have no page of their own, so they don't count.
    private static func entryCount(in content: URL) -> Int {
        let collections = (try? FileManager.default.contentsOfDirectory(atPath: content.path)) ?? []
        return collections.filter { !["blogroll", "members", "inbox"].contains($0) }
            .reduce(0) { $0 + entries(in: content.appendingPathComponent($1)).count }
    }

    private static func hasTags(_ entry: [String: FrontmatterValue]) -> Bool {
        if case .array(let tags)? = entry["tags"] { return !tags.isEmpty }
        return false
    }

    /// The frontmatter of each entry in a collection's folder, without the drafts.
    private static func entries(in folder: URL) -> [[String: FrontmatterValue]] {
        files(in: folder, extension: "md").compactMap { file in
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            let entry = Frontmatter.parse(text)
            return entry["draft"] == .bool(true) ? nil : entry
        }
    }

    private static func files(in folder: URL, extension pathExtension: String) -> [URL] {
        guard let paths = FileManager.default.enumerator(atPath: folder.path) else { return [] }
        return paths.compactMap { $0 as? String }
            .filter { ($0 as NSString).pathExtension == pathExtension }
            .map { folder.appendingPathComponent($0) }
    }

    // MARK: - Copying

    /// Whether the site has a page at `/<name>/`, as a file or as a folder's index.
    private static func hasPage(at name: String, sourceDirectory: URL) -> Bool {
        pagePaths(at: name).contains {
            FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent($0).path)
        }
    }

    /// Whether `path` is the page at `/<name>/`.
    private static func isPage(_ path: String, at name: String) -> Bool {
        pagePaths(at: name).contains(path)
    }

    private static func pagePaths(at name: String) -> [String] {
        ["astro", "md", "mdx", "html"].flatMap { ["src/pages/\(name).\($0)", "src/pages/\(name)/index.\($0)"] }
    }

    private static func isFile(_ path: String, in root: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }

    /// The template's files for `set`: its own, and each component that they import, because the
    /// site can be older than the template. Files that the site has (`siteHas`) are left out. `nil`
    /// when a page would import a file that neither has, which would stop the build.
    private static func files(
        for set: PageSet, templateDirectory: URL, notIn siteHas: (String) -> Bool
    ) -> [String]? {
        var queue: [String] = []
        for path in set.paths {
            let url = templateDirectory.appendingPathComponent(path)
            if isFile(path, in: templateDirectory) {
                queue.append(path)
            } else {
                let children = FileManager.default.enumerator(atPath: url.path)?.compactMap { $0 as? String } ?? []
                // Windows gives a file in a subfolder with a backslash. The template has none in a name.
                queue += children.map { "\(path)/\($0.replacingOccurrences(of: "\\", with: "/"))" }
                    .filter { isFile($0, in: templateDirectory) && !$0.hasSuffix(".DS_Store") }
            }
        }
        guard !queue.isEmpty else { return nil }

        var result: [String] = []
        while let path = queue.popLast() {
            guard !result.contains(path), !siteHas(path) else { continue }
            guard let text = try? String(contentsOf: templateDirectory.appendingPathComponent(path), encoding: .utf8)
            else { return nil }
            result.append(path)
            for candidates in importedPaths(in: text, from: path) {
                if candidates.contains(where: siteHas) { continue }
                guard let imported = candidates.first(where: { isFile($0, in: templateDirectory) }) else { return nil }
                queue.append(imported)
            }
        }
        return result.sorted()
    }

    /// The site files that `text` imports with a relative path, or names as its `layout`. Each is
    /// the list of paths that the import can mean, since it can leave out the extension.
    private static func importedPaths(in text: String, from path: String) -> [[String]] {
        let pattern = #"(?:\bfrom\s+|\bimport\s+|^layout:\s*)["']?(\.{1,2}/[^"'\s;]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return [] }
        let folder = (path as NSString).deletingLastPathComponent
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range(at: 1), in: text) else { return nil }
            var parts = folder.split(separator: "/").map(String.init)
            for part in text[range].split(separator: "/") {
                switch part {
                case ".": continue
                case "..": _ = parts.popLast()
                default: parts.append(String(part))
                }
            }
            let resolved = parts.joined(separator: "/")
            return [resolved, "\(resolved).ts", "\(resolved).astro", "\(resolved)/index.ts"]
        }
    }
}
