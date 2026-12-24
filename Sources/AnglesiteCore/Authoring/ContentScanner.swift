import Foundation

/// Native port of the plugin's `server/list-content.mjs` (Bucket 1, #275).
///
/// Scans a site's `Source/` directory — `src/pages/`, the article-like collections under
/// `src/content/`, and `public/images/` — into a `ContentListing`, replacing the `list_content`
/// MCP round-trip in a container-backed runtime. The scan is read-only; the
/// filesystem is the source of truth.
///
/// Unlike the Node tool (whose JSON payload is site-agnostic and stamped by `ContentListing.parse`),
/// this builds the site-scoped `SiteContentGraph` structs directly, stamping `siteID` inline.
/// Directory entries are visited in sorted order so the listing is deterministic.
public enum ContentScanner {

    /// Page source extensions that map to a navigable route.
    private static let pageExtensions: Set<String> = [".astro", ".md", ".mdx", ".markdown", ".html"]
    /// Content-collection entry extensions (Astro content layer glob: mdoc, mdx, md).
    private static let entryExtensions: Set<String> = [".md", ".mdx", ".mdoc", ".markdown"]
    /// Raster/vector image extensions surfaced from `public/images/`.
    private static let imageExtensions: Set<String> = [".jpg", ".jpeg", ".png", ".webp", ".gif", ".svg", ".avif"]
    /// The collections every site is scanned for, whether or not its content config declares them.
    /// Those are the ones whose entries can fit today's `SiteContentGraph.Post` shape well enough for
    /// navigator/search. Typed editors can grow a richer graph later; for now registry-backed
    /// collection entries still deserve to appear after File > New > Collection creates them.
    static let knownCollections = Array(Set(
        ["posts", "blog", "notes", "episodes", "experiments"]
        + ContentTypeRegistry.builtIns.compactMap(\.collection)
    )).sorted()

    /// Walks the site once and builds the full listing, also resolving each image's
    /// `usedOnPages` via `DeadAssetScanner.referencedPaths` in the same pass so orphaned images
    /// can be flagged without a second walk. Synchronous, blocking filesystem I/O — callers run
    /// it off the main actor (see ``SiteContentGraph/rescan(siteID:projectRoot:)``).
    public static func scan(projectRoot: URL, siteID: String) -> ContentListing {
        let referencedPaths = DeadAssetScanner.referencedPaths(projectRoot: projectRoot)
        return ContentListing(
            pages: scanPages(projectRoot, siteID: siteID),
            posts: scanPosts(projectRoot, siteID: siteID),
            images: scanImages(projectRoot, siteID: siteID, referencedPaths: referencedPaths)
        )
    }

    // MARK: - Pages

    private static func scanPages(_ projectRoot: URL, siteID: String) -> [SiteContentGraph.Page] {
        let pagesDir = projectRoot.appendingPathComponent("src/pages")
        var out: [SiteContentGraph.Page] = []
        for abs in walk(pagesDir) {
            let relPosix = relativePosix(abs, from: projectRoot)
            // Skip dynamic routes (`[slug]`, `[...rest]`) — templates, not concrete pages.
            if relPosix.contains("[") { continue }
            if !pageExtensions.contains(fileExtension(abs)) { continue }
            let route = routeFromPagePath(relPosix)
            out.append(SiteContentGraph.Page(
                id: "\(siteID):page:\(route)",
                siteID: siteID,
                route: route,
                filePath: relPosix,
                title: pageTitle(abs),
                lastModified: mtime(abs)
            ))
        }
        return out
    }

    /// `src/pages/index.astro` → `/`, `src/pages/blog/index.astro` → `/blog`, `…/about.astro` → `/about`.
    static func routeFromPagePath(_ relPosix: String) -> String {
        var r = relPosix
        if r.hasPrefix("src/pages/") { r.removeFirst("src/pages/".count) }
        if let dot = r.lastIndex(of: ".") { r = String(r[r.startIndex..<dot]) }  // strip final extension
        // Drop a trailing `index` segment (`(^|/)index$`), keeping the preceding slash.
        if r == "index" {
            r = ""
        } else if r.hasSuffix("/index") {
            r.removeLast("index".count)
        }
        if r.hasSuffix("/") { r.removeLast() }
        return "/" + r
    }

    /// Best-effort page title: frontmatter `title`, else the `title="…"`/`title='…'` prop, else nil.
    private static func pageTitle(_ abs: URL) -> String? {
        guard let text = try? String(contentsOf: abs, encoding: .utf8) else { return nil }
        if case let .string(t)? = Frontmatter.parse(text)[ "title" ], !t.isEmpty { return t }
        return firstTitleAttribute(in: text)
    }

    /// Port of `/\btitle\s*=\s*(?:"([^"]*)"|'([^']*)')/` — the first `title="…"` or `title='…'`.
    private static var titleAttrRegex: Regex<(Substring, Substring?, Substring?)> {
        #/\btitle\s*=\s*(?:"([^"]*)"|'([^']*)')/#.matchingSemantics(.unicodeScalar)
    }
    private static func firstTitleAttribute(in text: String) -> String? {
        guard let m = text.firstMatch(of: titleAttrRegex) else { return nil }
        for substring in [m.output.1, m.output.2] {
            if let substring {
                return decodeHTMLEntities(String(substring))
            }
        }
        return nil
    }

    /// Decode exactly the five HTML entities emitted by `PageTitleEditor.attrEscaped(_:delimiter:)`.
    /// `&amp;` is decoded last so that `&amp;lt;` becomes `&lt;` rather than `<`.
    private static func decodeHTMLEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;",   with: "<")
         .replacingOccurrences(of: "&gt;",   with: ">")
         .replacingOccurrences(of: "&quot;", with: "\"")
         .replacingOccurrences(of: "&#39;",  with: "'")
         .replacingOccurrences(of: "&amp;",  with: "&")
    }

    // MARK: - Posts

    private static func scanPosts(_ projectRoot: URL, siteID: String) -> [SiteContentGraph.Post] {
        let own = scanOwnEntries(projectRoot, siteID: siteID)
        // A site can load a folder with a known name as a collection of its own; its entries are
        // listed once, under the name the site gives them.
        let ownPaths = Set(own.map(\.filePath))
        let contentDir = projectRoot.appendingPathComponent("src/content")
        var out: [SiteContentGraph.Post] = []
        for collection in knownCollections {
            let dir = contentDir.appendingPathComponent(collection)
            for abs in walk(dir) {
                let relPosix = relativePosix(abs, from: projectRoot)
                if !isEntryFile(relPosix) || ownPaths.contains(relPosix) { continue }
                out.append(entry(
                    abs, filePath: relPosix, siteID: siteID, collection: collection,
                    fileSlug: basenameWithoutExtension(abs)))
            }
        }
        return out + own
    }

    /// The entries of the collections the site brought itself (#2675), from the folders its content
    /// config loads them from.
    private static func scanOwnEntries(_ projectRoot: URL, siteID: String) -> [SiteContentGraph.Post] {
        let collections = FrontmatterSchemaReader.declaredCollections(siteDirectory: projectRoot)
            .collections.filter(\.isSiteOwn)
        guard !collections.isEmpty else { return [] }
        let routes = entryRoutes(projectRoot, collections: collections.map(\.name))
        var seen: Set<String> = []
        var ids: Set<String> = []
        var out: [SiteContentGraph.Post] = []
        for collection in collections {
            guard let directory = collection.directory else { continue }
            for abs in walk(projectRoot.appendingPathComponent(directory), skippingBuildFolders: true) {
                let relPosix = relativePosix(abs, from: projectRoot)
                guard collection.contains(relPosix), seen.insert(relPosix).inserted else { continue }
                let post = entry(
                    abs, filePath: relPosix, siteID: siteID, collection: collection.name,
                    fileSlug: collection.entryID(relPosix), declaration: collection,
                    routeBase: routes[collection.name])
                // Two files can have the same `slug`; the owner sees both.
                let isNew = ids.insert(post.id).inserted
                out.append(isNew ? post : post.with(id: "\(siteID):post:\(collection.identifier(slug: relPosix))"))
            }
        }
        return out
    }

    private static func entry(
        _ abs: URL, filePath: String, siteID: String, collection: String, fileSlug: String,
        declaration: DeclaredCollection? = nil, routeBase: String? = nil
    ) -> SiteContentGraph.Post {
        let fm = readFrontmatter(abs)
        let slug = stringField(fm, "slug") ?? fileSlug
        let title = stringField(fm, "title")
            ?? stringField(fm, "name")
            ?? stringField(fm, "itemReviewed")
            ?? slug
        let tags: [String]
        if case let .array(t)? = fm["tags"] { tags = t } else { tags = [] }
        return SiteContentGraph.Post(
            id: "\(siteID):post:\(declaration?.identifier(slug: slug) ?? slug)",
            siteID: siteID,
            collection: collection,
            slug: slug,
            title: title,
            draft: fm["draft"] == .bool(true),
            // `pubDate` is the template `blog` collection's key (#1716); the rest use `publishDate`.
            publishDate: parseDate(
                stringField(fm, "publishDate") ?? stringField(fm, "pubDate") ?? stringField(fm, "date")),
            tags: tags,
            filePath: filePath,
            lastModified: mtime(abs),
            routeBase: routeBase,
            hasKnownAddress: declaration?.files.hasCustomIDs != true
        )
    }

    /// Whether a file has an extension Astro's content loaders read entries from.
    static func isEntryFile(_ path: String) -> Bool {
        entryExtensions.contains(fileExtension(URL(fileURLWithPath: path)))
    }

    /// Where each collection's entries are served: the folder of the dynamic page that loads the
    /// collection and renders one entry of it. dwk.io's `src/pages/[...slug].astro` puts `projects`
    /// at `/`, and a `src/pages/work/[id].astro` would put it at `/work/`. A collection that no
    /// such page renders is left out, so its entries keep the `/<collection>/` convention.
    private static func entryRoutes(_ projectRoot: URL, collections: [String]) -> [String: String] {
        var routes: [String: Set<String>] = [:]
        for page in walk(projectRoot.appendingPathComponent("src/pages")) where fileExtension(page) == ".astro" {
            var folders = relativePosix(page, from: projectRoot).split(separator: "/").dropFirst(2)
            // `work/[slug]/index.astro` is the same page as `work/[slug].astro`.
            if folders.count > 1, folders.last == "index.astro" { folders.removeLast() }
            guard folders.popLast()?.contains("[") == true, !folders.contains(where: { $0.contains("[") }),
                  let source = try? String(contentsOf: page, encoding: .utf8),
                  // A tag page or a paged list also loads the collection, but renders no entry.
                  source.contains("render("), !source.contains("paginate(") else { continue }
            let base = folders.isEmpty ? "/" : "/\(folders.joined(separator: "/"))/"
            for collection in collections
            where ["'", "\"", "`"].contains(where: { source.contains("getCollection(\($0)\(collection)\($0)") }) {
                routes[collection, default: []].insert(base)
            }
        }
        // When several pages do, the one named for the collection, else the most specific one.
        return routes.reduce(into: [:]) { result, route in
            let named = "/\(route.key)/"
            result[route.key] = route.value.contains(named)
                ? named : route.value.max { ($0.count, $0) < ($1.count, $1) }
        }
    }

    // MARK: - Images

    private static func scanImages(
        _ projectRoot: URL, siteID: String, referencedPaths: [String: Set<String>]
    ) -> [SiteContentGraph.Image] {
        let imagesDir = projectRoot.appendingPathComponent("public/images")
        var out: [SiteContentGraph.Image] = []
        for abs in walk(imagesDir) {
            if !imageExtensions.contains(fileExtension(abs)) { continue }
            let relPosix = relativePosix(abs, from: projectRoot)
            let usedOnPages = (referencedPaths[relPosix.lowercased()] ?? []).sorted()
            out.append(SiteContentGraph.Image(
                id: "\(siteID):image:\(relPosix)",
                siteID: siteID,
                relativePath: relPosix,
                fileName: abs.lastPathComponent,
                byteSize: fileSize(abs),
                usedOnPages: usedOnPages,
                lastModified: mtime(abs)
            ))
        }
        return out
    }

    // MARK: - Frontmatter helpers

    private static func readFrontmatter(_ abs: URL) -> [String: FrontmatterValue] {
        guard let text = try? String(contentsOf: abs, encoding: .utf8) else { return [:] }
        return Frontmatter.parse(text)
    }

    private static func stringField(_ fm: [String: FrontmatterValue], _ key: String) -> String? {
        if case let .string(s)? = fm[key], !s.isEmpty { return s }
        return nil
    }

    /// Parse a frontmatter date the way `new Date(value).toISOString()` would for the realistic
    /// inputs: a date-only `YYYY-MM-DD` (UTC midnight) or a full ISO-8601 timestamp. Anything else
    /// (or nil) → nil, matching `dateISO` returning null for unparseable values.
    static func parseDate(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        if let date = ISO8601Timestamp.date(from: value) { return date }
        return dateOnlyFormatter.date(from: value)
    }

    // MARK: - Filesystem helpers

    /// Recursively collect files under `dir` in sorted order. Missing dir → empty.
    /// `skippingBuildFolders` leaves out hidden files and folders like `node_modules`, for a folder
    /// that a site's config names rather than one the template has.
    private static func walk(_ dir: URL, skippingBuildFolders: Bool = false) -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey],
            options: skippingBuildFolders ? [.skipsHiddenFiles] : []
        ) else { return [] }
        var files: [URL] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if skippingBuildFolders, SiteIndexPaths.skippedDirectoryNames.contains(entry.lastPathComponent) { continue }
            let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir == true {
                files.append(contentsOf: walk(entry, skippingBuildFolders: skippingBuildFolders))
            } else {
                files.append(entry)
            }
        }
        return files
    }

    /// POSIX path of `url` relative to `base` (forward slashes, no leading slash).
    private static func relativePosix(_ url: URL, from base: URL) -> String {
        let urlComponents = url.standardizedFileURL.pathComponents
        let baseComponents = base.standardizedFileURL.pathComponents
        guard urlComponents.starts(with: baseComponents) else { return url.path }
        return urlComponents.dropFirst(baseComponents.count).joined(separator: "/")
    }

    /// Lowercased extension including the leading dot (e.g. `.astro`), or `""` if none.
    private static func fileExtension(_ url: URL) -> String {
        let ext = url.pathExtension
        return ext.isEmpty ? "" : "." + ext.lowercased()
    }

    private static func basenameWithoutExtension(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }

    private static func mtime(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? Date(timeIntervalSince1970: 0)
    }

    private static func fileSize(_ url: URL) -> Int64? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return Int64(size)
    }

    // MARK: - Date formatters

    private static let dateOnlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

extension SiteContentGraph {
    /// Scans `projectRoot` off the main actor and loads the result for `siteID` — the shared
    /// "keep me in sync with disk" glue both `ContentCreationWorkflow`'s post-mutation rescan
    /// and `SiteWindowModel`'s site-open scan (#660) need, kept off the actor itself per its
    /// documented "no I/O surface" invariant.
    ///
    /// Returns `false` without touching `siteID`'s existing state if `projectRoot` can't even be
    /// listed — a stale/revoked security-scoped bookmark, a deleted or unmounted directory — so
    /// `isPopulated` never lies about "scanned and empty" when the scan never actually ran.
    ///
    /// Claims a scan generation (#666) before the filesystem walk starts, so a slower rescan
    /// racing against a faster, newer one from another call site (`ContentCreationWorkflow`'s
    /// post-mutation rescan) never clobbers the newer result.
    @discardableResult
    public func rescan(siteID: String, projectRoot: URL) async -> Bool {
        let generation = beginScan(siteID: siteID)
        let listing = await Task.detached(priority: .utility) { () async -> ContentListing? in
            guard (try? FileManager.default.contentsOfDirectory(atPath: projectRoot.path)) != nil else {
                await LogCenter.shared.append(
                    source: "content-graph:\(siteID)", stream: .stderr,
                    text: "Couldn't list \(projectRoot.path) — leaving the content graph unpopulated "
                        + "for this scan (stale bookmark, or the directory is missing/unmounted?)"
                )
                return nil
            }
            return ContentScanner.scan(projectRoot: projectRoot, siteID: siteID)
        }.value
        guard let listing else { return false }
        await load(
            siteID: siteID,
            pages: listing.pages,
            posts: listing.posts,
            images: listing.images,
            generation: generation
        )
        return true
    }
}
