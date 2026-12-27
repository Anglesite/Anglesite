import Foundation

/// Where a site serves its content entries, read from its content config and its pages.
///
/// Everything that shows an entry's address or sends it to someone asks this one type: the preview,
/// webmentions, cross-posts, the outbox, the site documents and Repurpose. So they can't disagree
/// (#2772). Search goes by the scan's result. Reads files, so make one off the main actor.
struct EntryAddresses: Sendable {
    /// The collections the site brought itself (#2675).
    let ownCollections: [DeclaredCollection]
    /// The collections of the site's content config that have a name and a folder Anglesite knows.
    private let knownCollections: [DeclaredCollection]
    /// The folder of the page that renders each collection's entries, with a slash at both ends.
    private let folders: [String: String]

    /// - Parameter projectRoot: The site's `Source/`.
    init(projectRoot: URL) {
        let declared = FrontmatterSchemaReader.declaredCollections(siteDirectory: projectRoot).collections
        ownCollections = declared.filter(\.isSiteOwn)
        knownCollections = declared.filter { !$0.isSiteOwn }
        folders = Self.servedFolders(projectRoot)
    }

    /// The folder that a collection's entries are served in (`/` or `/work/`), or `nil` when no page
    /// says so. Its entries then keep the template's `/<collection>/`.
    func folder(ofCollection name: String) -> String? { folders[name] }

    /// The collection that an entry's file is in, as the site declares it: its loader's `base` is
    /// what the entries' ids are relative to. A folder of `src/content/` that no collection of the
    /// config covers is one as the template has it. `nil` for a file outside every collection.
    func collection(ofFile file: String) -> DeclaredCollection? {
        if let declared = (ownCollections + knownCollections).first(where: { $0.contains(file) }) { return declared }
        let parts = file.split(separator: "/")
        guard parts.count >= 4, parts[0] == "src", parts[1] == "content" else { return nil }
        return .conventional(String(parts[2]))
    }

    /// The path of an entry on the site, not percent-encoded: `/hello/` or `/blog/2026/hello/`.
    ///
    /// - Parameters:
    ///   - file: The entry's file, relative to `Source/`.
    ///   - frontmatter: The entry's frontmatter, whose `slug` replaces the file's name.
    /// - Returns: `nil` for a file outside every collection, and for an entry whose address the site
    ///   works out in code, so that no guess is sent to another site.
    func path(ofFile file: String, frontmatter: [String: FrontmatterValue]) -> String? {
        guard let collection = collection(ofFile: file), !collection.hasUnknownIDs else { return nil }
        var slug = collection.entryID(file)
        if case .string(let given)? = frontmatter["slug"], !given.isEmpty { slug = given }
        return Self.path(collection: collection.name, folder: folders[collection.name], slug: slug)
    }

    /// The path of the entry `slug` in the folder that serves its collection, or in the template's
    /// `/<collection>/` when that isn't known.
    static func path(collection: String, folder: String?, slug: String) -> String {
        "\(folder ?? "/\(collection)/")\(slug)/"
    }

    /// The path as a URL has it: a collection or slug with spaces, Unicode or reserved characters
    /// would otherwise produce an invalid URL path and 404 silently in the preview.
    static func encoded(_ path: String) -> String {
        path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
    }

    /// Where each collection's entries are served: the folder of the dynamic page that loads the
    /// collection and renders one entry of it. dwk.io's `src/pages/[...slug].astro` puts `projects`
    /// at `/`, and a `src/pages/work/[id].astro` would put it at `/work/`. A collection that no
    /// such page renders is left out.
    private static func servedFolders(_ projectRoot: URL) -> [String: String] {
        var found: [String: Set<String>] = [:]
        for page in ContentScanner.walk(projectRoot.appendingPathComponent("src/pages"))
        where page.pathExtension.lowercased() == "astro" {
            var folders = ContentScanner.relativePosix(page, from: projectRoot).split(separator: "/").dropFirst(2)
            // `work/[slug]/index.astro` is the same page as `work/[slug].astro`.
            if folders.count > 1, folders.last == "index.astro" { folders.removeLast() }
            guard folders.popLast()?.contains("[") == true, !folders.contains(where: { $0.contains("[") }),
                  let source = try? String(contentsOf: page, encoding: .utf8),
                  // A tag page or a paged list also loads the collection, but renders no entry.
                  source.contains("render("), !source.contains("paginate(") else { continue }
            let folder = folders.isEmpty ? "/" : "/\(folders.joined(separator: "/"))/"
            for match in source.matches(of: loadedCollection) {
                guard let name = match.output.1 ?? match.output.2 ?? match.output.3 else { continue }
                found[String(name), default: []].insert(folder)
            }
        }
        // When several pages do, the one named for the collection, else the most specific one.
        return found.reduce(into: [:]) { result, collection in
            let named = "/\(collection.key)/"
            result[collection.key] = collection.value.contains(named)
                ? named : collection.value.max { ($0.count, $0) < ($1.count, $1) }
        }
    }

    /// `getCollection("posts"`, with any of the three kinds of quotes.
    private static var loadedCollection: Regex<(Substring, Substring?, Substring?, Substring?)> {
        #/getCollection\(\s*(?:"([^"]+)"|'([^']+)'|`([^`]+)`)/#.matchingSemantics(.unicodeScalar)
    }
}
