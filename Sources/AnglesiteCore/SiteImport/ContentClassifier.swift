import Foundation

/// A destination for classified content within the Anglesite site structure.
public enum ImportDestination: Sendable, Equatable {
    /// A collection entry (blog, notes, photos, bookmarks, replies, likes, etc.).
    /// - Parameters:
    ///   - name: The collection name (e.g., "blog", "notes", "photos").
    ///   - slug: The entry's slug, derived from the item's source URL.
    case collection(name: String, slug: String)

    /// A site page (e.g., /about, /contact).
    /// - Parameters:
    ///   - route: The page route, normalized from the source URL path.
    case page(route: String)
}

/// An import item paired with its destination within the site structure.
public struct ClassifiedItem: Sendable, Equatable {
    /// The item being classified.
    public var item: ImportItem

    /// The destination for this item.
    public var destination: ImportDestination

    /// Initializes a classified item with an item and its destination.
    /// - Parameters:
    ///   - item: The import item.
    ///   - destination: The destination for this item.
    public init(item: ImportItem, destination: ImportDestination) {
        self.item = item
        self.destination = destination
    }

    /// Whether the import must leave this item out of the new site, because it had a password on the
    /// old one and can't be a draft here. The template has drafts for collection entries only, so a page
    /// would be open to everyone. An item whose text the source didn't give has nothing to keep.
    public var isLeftOut: Bool {
        guard item.hadPassword else { return false }
        if case .page = destination { return true }
        return item.markdown.isEmpty
    }
}

/// Classifies resolved content items into their target site structure destinations.
///
/// Classification assigns each `ImportItem` to a destination — either a collection
/// (blog, notes, photos, etc.) or a page — based on semantic hints and URL patterns.
public enum ContentClassifier {
    /// Classifies resolved content items into their destination structure.
    ///
    /// Items are classified using the following rule order:
    /// 1. `.wpPost` → `collection("blog", slug)`
    /// 2. `.wpPage` or `.page` → `page(route:)` from URL path
    /// 3. Microformat hints → `.bookmark` → bookmarks, `.like` → likes, `.reply` → replies,
    ///    `.photo` → photos, `.note` → notes, `.article` → blog
    /// 4. `.none` with blog/posts patterns or date paths → `collection("blog", slug)`
    /// 5. Otherwise → `page(route:)` from URL path
    ///
    /// Titled blog items without a published date are assigned `published = now` at
    /// classification time, since emitters require a date.
    ///
    /// Destinations are deduplicated as they're assigned: a source site's URL shape frequently
    /// maps two distinct posts onto the same slug (`/2024/01/hello/` and `/2025/03/hello/` both
    /// reduce to `hello`), and every downstream stage — the emitted file path, the served path,
    /// the redirect destination — is derived from the destination alone. Left alone, the second
    /// item's file silently overwrites the first's and both source URLs redirect to the one
    /// surviving post. The item whose old address is already the one it gets here keeps it. Any
    /// other repeat instead gets `-2`, `-3`, … appended to its slug (or to a page
    /// route's last segment); the counter walks forward until the result is itself unused, so a
    /// site that already has a literal `hello-2` doesn't collide with the generated one. Numbering
    /// follows `resolved.items` order, which ``ImportSourceResolver/resolve(_:)`` already sorts
    /// deterministically, so the same snapshot always produces the same assignment. Collections
    /// and pages are deduplicated in separate namespaces — they write to different trees
    /// (`src/content/<collection>/` vs `src/pages/`) and serve at different paths, so a `blog`
    /// entry and a page may share a slug without conflict.
    ///
    /// - Parameters:
    ///   - resolved: The resolved content items to classify.
    ///   - now: The current date, used as a fallback for undated blog items and URL-based slugs.
    /// - Returns: An array of classified items, one per input item, in input order.
    public static func classify(_ resolved: ResolvedContent, now: Date) -> [ClassifiedItem] {
        let wanted = resolved.items.map { classifyDestination(for: $0, now: now) }
        // An item that can stay at its old address goes first, so that no other takes it.
        var used: Set<String> = []
        let stays = zip(resolved.items, wanted).map { item, destination in
            let path = URLComponents(string: item.sourceURL)?.path ?? ""
            return (path.hasSuffix("/") ? path : path + "/") == RedirectsEmitter.servedPath(for: destination)
                && used.insert(identity(of: destination)).inserted
        }

        return resolved.items.indices.map { index in
            let item = resolved.items[index]
            var classifiedItem = item
            let destination = stays[index] ? wanted[index] : deduplicating(wanted[index], used: &used)

            // Titled blog items with no published date get published = now
            if case .collection(let name, _) = destination, name == "blog",
               item.title != nil && !item.title!.trimmingCharacters(in: .whitespaces).isEmpty,
               item.published == nil {
                classifiedItem.published = now
            }

            return ClassifiedItem(item: classifiedItem, destination: destination)
        }
    }

    /// Returns `destination` if its identity is still free, otherwise the same destination with
    /// the lowest unused `-<n>` suffix (`n` ≥ 2) appended to its slug or route tail. Records
    /// whichever identity it returns in `used`.
    private static func deduplicating(
        _ destination: ImportDestination, used: inout Set<String>
    ) -> ImportDestination {
        var candidate = destination
        var suffix = 1
        while used.contains(identity(of: candidate)) {
            suffix += 1
            candidate = suffixed(destination, with: suffix)
        }
        used.insert(identity(of: candidate))
        return candidate
    }

    /// The uniqueness key for a destination: one namespace per collection, plus a separate one
    /// for page routes (`page:` can't collide with a collection name, which never contains `:`).
    private static func identity(of destination: ImportDestination) -> String {
        switch destination {
        case .collection(let name, let slug):
            return "\(name):\(slug)"
        case .page(let route):
            return "page:\(route)"
        }
    }

    /// `destination` with `-<suffix>` appended: to a collection entry's slug, or to the last
    /// segment of a page route (`/team/about` → `/team/about-2`).
    private static func suffixed(_ destination: ImportDestination, with suffix: Int) -> ImportDestination {
        switch destination {
        case .collection(let name, let slug):
            return .collection(name: name, slug: "\(slug)-\(suffix)")
        case .page(let route):
            return .page(route: "\(route)-\(suffix)")
        }
    }

    /// Classifies a single item to its destination.
    private static func classifyDestination(for item: ImportItem, now: Date) -> ImportDestination {
        let slug = extractSlug(from: item.sourceURL, now: now)
        let route = pageRoute(of: item)

        // Rule 1: .wpPost → collection("blog", slug)
        if case .wpPost = item.hint {
            return .collection(name: "blog", slug: slug)
        }

        // Rule 2: .wpPage / .page → page(route)
        if case .wpPage = item.hint {
            return .page(route: route)
        }
        if case .page = item.hint {
            return .page(route: route)
        }

        // Rule 3: Microformat hints
        switch item.hint {
        case .bookmark:
            return .collection(name: "bookmarks", slug: slug)
        case .like:
            return .collection(name: "likes", slug: slug)
        case .reply:
            return .collection(name: "replies", slug: slug)
        case .photo:
            return .collection(name: "photos", slug: slug)
        case .note:
            return .collection(name: "notes", slug: slug)
        case .article:
            return .collection(name: "blog", slug: slug)
        case .wpPost, .wpPage, .page, .none:
            break
        }

        // Rule 4: .none with blog/posts patterns or date paths
        if case .none = item.hint {
            let path = URLComponents(string: item.sourceURL)?.path ?? ""
            if isBlogPath(path) {
                return .collection(name: "blog", slug: slug)
            }
        }

        // Rule 5: Otherwise → page(route)
        return .page(route: route)
    }

    /// Extracts a slug from an item's source URL.
    ///
    /// The slug is the last non-empty path segment, run through `ContentScaffold.slugify`.
    /// If the last segment is empty or missing, falls back to `ContentScaffold.slugFromURL` with
    /// the provided date, ensuring deterministic output.
    private static func extractSlug(from sourceURL: String, now: Date) -> String {
        let path = URLComponents(string: sourceURL)?.path ?? ""
        let lastSegment = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? ""

        if lastSegment.isEmpty {
            // Fallback to date-based slug from URL using the provided date
            return ContentScaffold.slugFromURL(sourceURL, now: now)
        }

        return ContentScaffold.slugify(lastSegment)
    }

    /// The route of a page. WordPress can have addresses such as `/?page_id=2`, with no words for a
    /// route in them, and then the title has the words.
    private static func pageRoute(of item: ImportItem) -> String {
        if item.isHomePage { return "/" }
        let route = normalizeRoute(from: item.sourceURL)
        guard route == "/", let query = URLComponents(string: item.sourceURL)?.query, !query.isEmpty else { return route }
        let title = ContentScaffold.slugify(item.title ?? "")
        return "/" + (title.isEmpty ? ContentScaffold.slugify(query) : title)
    }

    /// Normalizes a route from an item's source URL path.
    private static func normalizeRoute(from sourceURL: String) -> String {
        let path = URLComponents(string: sourceURL)?.path ?? ""
        return ContentScaffold.normalizeRoute(path)
    }

    /// Whether a URL path matches blog/posts patterns or looks like a dated archive.
    ///
    /// Returns true if the path contains `/blog/` or `/posts/`, or matches the pattern
    /// `/YYYY/MM/` (four digits, slash, two digits, slash).
    private static func isBlogPath(_ path: String) -> Bool {
        if path.contains("/blog/") || path.contains("/posts/") {
            return true
        }

        // Match YYYY/MM date pattern
        let datePattern = "^/[0-9]{4}/[0-9]{2}/"
        let regex = try? NSRegularExpression(pattern: datePattern)
        let range = NSRange(path.startIndex..<path.endIndex, in: path)
        return regex?.firstMatch(in: path, range: range) != nil
    }
}
