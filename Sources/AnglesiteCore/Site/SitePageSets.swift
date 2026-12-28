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
        PageSet("items"),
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
        guard let added = ledger(in: try WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory)) else { return [] }
        let missing = all.filter { !added.contains($0.name) }
        guard !missing.isEmpty else { return [] }
        let needed = requested.union(neededSets(
            sourceDirectory: sourceDirectory, among: Set(missing.map(\.name))))

        var written: [String] = []
        do {
            var recorded: [String] = []
            for set in missing where needed.contains(set.name) {
                if !hasPage(at: set.name, sourceDirectory: sourceDirectory) {
                    guard let files = filesToCopy(for: set, sourceDirectory: sourceDirectory, templateDirectory: templateDirectory)
                    else { continue }
                    for path in files {
                        let destination = sourceDirectory.appendingPathComponent(path)
                        try FileManager.default.createDirectory(
                            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try FileManager.default.copyItem(at: templateDirectory.appendingPathComponent(path), to: destination)
                        written.append(path)
                    }
                }
                recorded.append(set.name)
            }
            guard !recorded.isEmpty else { return [] }
            try SiteConfigFile.update(in: sourceDirectory) { contents in
                let names = (ledger(in: contents) ?? []) + recorded
                contents = SiteConfigFile.upsert([(ledgerKey, names.joined(separator: ","))], into: contents)
            }
        } catch {
            for path in written {
                try? FileManager.default.removeItem(at: sourceDirectory.appendingPathComponent(path))
            }
            throw error
        }
        return written + [WebsiteAnalyticsAsset.configRelativePath]
    }

    /// Adds the pages that the site needs now, and saves them in the site's history in a commit of
    /// their own. Best-effort, because it follows a change that already succeeded: when it fails,
    /// the next content change or the next open tries again.
    public static func addNeededAndCommit(
        sourceDirectory: URL,
        templateDirectory: URL? = TemplateRuntime.resolve().url,
        gitCommitBatch: (@Sendable (URL, [String], String) async -> String?)? = nil
    ) async {
        guard let templateDirectory,
              let paths = try? addNeeded(sourceDirectory: sourceDirectory, templateDirectory: templateDirectory),
              !paths.isEmpty else { return }
        // Resolved here, not as a default argument: see `ExistingSiteMigration.run` (#1990).
        let gitCommitBatch = gitCommitBatch ?? InboxSubmissionCommitter.processGitCommitBatch
        _ = await gitCommitBatch(sourceDirectory, paths, "feat: add the pages that this site's content needs")
    }

    /// The sets that a site got, or `nil` for a site that doesn't keep count.
    private static func ledger(in config: String) -> [String]? {
        SiteConfigFile.value(forKey: ledgerKey, in: config).map {
            $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    // MARK: - What the site needs

    /// The sets among `names` that the content under `sourceDirectory` asks for.
    static func neededSets(sourceDirectory: URL, among names: Set<String>) -> Set<String> {
        let content = sourceDirectory.appendingPathComponent("src/content", isDirectory: true)
        var needed: Set<String> = []
        let lists = listedCollections.filter { !markdownFiles(in: content.appendingPathComponent($0)).isEmpty }
        needed.formUnion(lists)
        // One type has its own list. The timeline puts several together.
        if lists.count > 1 { needed.insert("timeline") }
        // Not post types: these two are not in the timeline and have no feed of new entries.
        for name in ["blogroll", "items"] where !markdownFiles(in: content.appendingPathComponent(name)).isEmpty {
            needed.insert(name)
        }
        // Only these collections have a `tags` field (`TAGGED_COLLECTIONS` in `src/lib/collections.ts`).
        if names.contains("tags"), ["notes", "articles", "photos", "albums", "bookmarks"].contains(where: { collection in
            markdownFiles(in: content.appendingPathComponent(collection)).contains(where: hasTags)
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

    /// How many entries of every type the site has. A blogroll entry, a member and a message from
    /// the contact form have no page of their own, so they don't count.
    private static func entryCount(in content: URL) -> Int {
        let collections = (try? FileManager.default.contentsOfDirectory(atPath: content.path)) ?? []
        return collections.filter { !["blogroll", "members", "inbox"].contains($0) }
            .reduce(0) { $0 + markdownFiles(in: content.appendingPathComponent($1)).count }
    }

    private static func hasTags(_ entry: URL) -> Bool {
        guard let text = try? String(contentsOf: entry, encoding: .utf8) else { return false }
        if case .array(let tags)? = Frontmatter.parse(text)["tags"] { return !tags.isEmpty }
        return false
    }

    private static func markdownFiles(in folder: URL) -> [URL] { files(in: folder, extension: "md") }

    private static func files(in folder: URL, extension pathExtension: String) -> [URL] {
        guard let paths = FileManager.default.enumerator(atPath: folder.path) else { return [] }
        return paths.compactMap { $0 as? String }
            .filter { ($0 as NSString).pathExtension == pathExtension }
            .map { folder.appendingPathComponent($0) }
    }

    // MARK: - Copying

    /// Whether the site has a page at `/<name>/`, as a file or as a folder's index.
    private static func hasPage(at name: String, sourceDirectory: URL) -> Bool {
        let pages = sourceDirectory.appendingPathComponent("src/pages", isDirectory: true)
        return ["astro", "md", "mdx", "html"].contains { pathExtension in
            [name, "\(name)/index"].contains {
                FileManager.default.fileExists(atPath: pages.appendingPathComponent("\($0).\(pathExtension)").path)
            }
        }
    }

    /// The files to copy for `set`: its own, and each component that they import and the site
    /// doesn't have, because the site can be older than the template. Files that the site has are
    /// left out. `nil` when a page would import a file that neither has, which would stop the build.
    private static func filesToCopy(for set: PageSet, sourceDirectory: URL, templateDirectory: URL) -> [String]? {
        let fileManager = FileManager.default
        func exists(_ path: String, in root: URL) -> Bool {
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
        }

        var queue: [String] = []
        for path in set.paths {
            let url = templateDirectory.appendingPathComponent(path)
            if exists(path, in: templateDirectory) {
                queue.append(path)
            } else {
                let children = fileManager.enumerator(atPath: url.path)?.compactMap { $0 as? String } ?? []
                // Windows gives a file in a subfolder with a backslash. The template has none in a name.
                queue += children.map { "\(path)/\($0.replacingOccurrences(of: "\\", with: "/"))" }
                    .filter { exists($0, in: templateDirectory) && !$0.hasSuffix(".DS_Store") }
            }
        }
        guard !queue.isEmpty else { return nil }

        var result: [String] = []
        while let path = queue.popLast() {
            guard !result.contains(path), !exists(path, in: sourceDirectory) else { continue }
            guard let text = try? String(contentsOf: templateDirectory.appendingPathComponent(path), encoding: .utf8)
            else { return nil }
            result.append(path)
            for candidates in importedPaths(in: text, from: path) {
                if candidates.contains(where: { exists($0, in: sourceDirectory) }) { continue }
                guard let imported = candidates.first(where: { exists($0, in: templateDirectory) }) else { return nil }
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
