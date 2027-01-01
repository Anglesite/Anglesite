import Foundation

/// A single 301 redirect, matching the shape the template's `redirects.json` (and its
/// `anglesite-redirects` Astro integration) expects: `source`/`destination` are site-relative
/// paths starting with `/`, `code` is the HTTP status.
public struct RedirectEntry: Codable, Sendable, Equatable, Hashable {
    /// The old, no-longer-served path a visitor might still request.
    public var source: String
    /// The path the site now serves that content at.
    public var destination: String
    /// The HTTP redirect status code (always `301` when emitted by ``RedirectsEmitter``).
    public var code: Int

    /// Initializes a redirect entry.
    /// - Parameters:
    ///   - source: The old, no-longer-served path a visitor might still request.
    ///   - destination: The path the site now serves that content at.
    ///   - code: The HTTP redirect status code.
    public init(source: String, destination: String, code: Int) {
        self.source = source
        self.destination = destination
        self.code = code
    }
}

/// Computes 301 redirects for content whose site-relative URL changed as part of an import, and
/// merges them into the template's `redirects.json`.
///
/// A site's imported URLs rarely match the destination the Anglesite template serves them at —
/// e.g. a WordPress dated permalink `/2024/05/01/hello/` becomes a `blog` collection entry served
/// at `/blog/hello/`. Without a redirect, every inbound link and search-engine index entry for the
/// old URL 404s the moment the import lands. `entries(for:)` computes the redirect set from the
/// same `ClassifiedItem`s `ImportEmitter` renders into content files, and `merge(existingJSON:adding:)`
/// folds them into the file the `anglesite-redirects` Astro integration (`scripts/redirects.ts`)
/// reads at build time.
public enum RedirectsEmitter {
    /// Where a classified item is now served, as a site-relative path.
    ///
    /// A collection entry serves at `/<collection>/<slug>/` — verified against every v1
    /// collection's actual route page: `blog` has a dedicated `blog/[...slug].astro`, and
    /// `notes`, `photos`, `bookmarks`, `replies`, and `likes` are all listed in
    /// `ENTRY_COLLECTIONS` (`Resources/Template/src/lib/collections.ts`), so they're all served
    /// by the generic `[collection]/[...slug].astro` at the same `/<collection>/<slug>/` shape. A
    /// page serves at its route, trailing-slash normalized via ``ContentScaffold/servedRoute(_:)``
    /// — Astro's directory-format routing always includes the trailing slash at request time.
    /// - Parameter destination: The classified item's destination.
    /// - Returns: The site-relative path the destination is served at, with a trailing slash.
    public static func servedPath(for destination: ImportDestination) -> String {
        switch destination {
        case .collection(let name, let slug):
            return "/\(name)/\(slug)/"
        case .page(let route):
            return ContentScaffold.servedRoute(route)
        }
    }

    /// How many old addresses get a redirect each. Cloudflare takes 2,000 in one site, and the owner
    /// needs room for more.
    static let limitOfSingleRedirects = 1_500

    /// Computes the 301 redirects needed for a batch of classified items.
    ///
    /// For each item, compares its source URL's path against ``servedPath(for:)`` after
    /// trailing-slash normalization: an unchanged path needs no redirect, and a changed path
    /// produces one from the old path to the new. Entries are deduplicated by `source` — the
    /// first item to claim an old path wins, later items with the same old path are dropped
    /// silently, since a redirect can only point a given source path at one destination.
    ///
    /// A large blog gets one redirect with a pattern for all posts of a year, such as
    /// `/blog/2024/:n2/:n3/:slug/`, and single ones only for the posts that the pattern doesn't fit.
    /// - Parameters:
    ///   - classified: The items to compute redirects for, e.g. the same batch passed to
    ///     ``ImportEmitter/emission(for:now:)``.
    ///   - files: The addresses of other files in the new site, which no redirect may hide.
    /// - Returns: The redirects, in input order, deduped by `source`, with patterns last.
    public static func entries(for classified: [ClassifiedItem], keeping files: [String] = []) -> [RedirectEntry] {
        // A redirect goes before the page at the same address, and would hide it.
        let inUse = Set(classified.map { trailingSlashNormalized(servedPath(for: $0.destination)) })
        var seenSources = Set<String>()
        var result: [RedirectEntry] = []

        for classifiedItem in classified {
            let sourcePath = trailingSlashNormalized(writable(path(of: classifiedItem.item.sourceURL)))
            let destinationPath = trailingSlashNormalized(servedPath(for: classifiedItem.destination))

            // An address such as `/?p=12` has the path of the home page, which must stay open.
            guard sourcePath != destinationPath, sourcePath != "/", !inUse.contains(sourcePath) else { continue }
            guard !seenSources.contains(sourcePath) else { continue }

            seenSources.insert(sourcePath)
            result.append(RedirectEntry(source: sourcePath, destination: destinationPath, code: 301))
        }

        guard result.count > limitOfSingleRedirects else { return result }
        return withPatterns(result, inUse: inUse.union(files.map(trailingSlashNormalized)))
    }

    /// Puts one pattern in place of each large group of redirects that it fits.
    ///
    /// The first pattern that fits an address wins, and a redirect of its own wins over all patterns. So an
    /// address keeps its own one when the pattern would open another post.
    private static func withPatterns(_ entries: [RedirectEntry], inUse: Set<String>) -> [RedirectEntry] {
        var groups: [RedirectEntry: [String]] = [:]
        for entry in entries {
            if let pattern = pattern(for: entry) { groups[pattern, default: []].append(entry.source) }
        }
        let largest = groups.filter { $0.value.count > 1 }.sorted {
            ($1.value.count, $0.key.source, $0.key.destination) < ($0.value.count, $1.key.source, $1.key.destination)
        }
        var chosen: [RedirectEntry] = [], covered = Set<String>(), exceptions = Set<String>()
        for (pattern, sources) in largest {
            // Each pattern takes two of Cloudflare's 100, with and without the last slash.
            guard chosen.count < 40 else { break }
            let own = Set(sources.filter { source in !chosen.contains { matches(source, pattern: $0.source) } })
            guard own.count > 1, !inUse.contains(where: { matches($0, pattern: pattern.source) }) else { continue }
            let others = entries.lazy.map(\.source).filter {
                !own.contains($0) && !covered.contains($0) && matches($0, pattern: pattern.source)
            }
            let all = exceptions.union(others)
            // An exception takes two lines of the 2,000, and no one may be left out.
            guard own.count > all.count - exceptions.count, all.count * 2 <= limitOfSingleRedirects else { continue }
            exceptions = all
            covered.formUnion(own)
            chosen.append(pattern)
        }
        return entries.filter { !covered.contains($0.source) } + chosen
    }

    /// The pattern for all posts of the same year. The start stays as it is, up to the year, so that the
    /// pattern can't hide a page that the owner adds later. An address without a year gets none: a pattern
    /// such as `/news/:slug/` would take each new page in that folder.
    private static func pattern(for entry: RedirectEntry) -> RedirectEntry? {
        var source = entry.source.split(separator: "/").map(String.init)
        var destination = entry.destination.split(separator: "/").map(String.init)
        guard source.count > 1, destination.count > 1, source.last == destination.last else { return nil }
        source[source.count - 1] = ":slug"
        destination[destination.count - 1] = ":slug"
        guard let year = source.firstIndex(where: { $0.wholeMatch(of: #/(19|20)\d\d/#) != nil }) else { return nil }
        for index in source.indices.dropLast() where index > year && source[index].allSatisfy(\.isNumber) {
            source[index] = ":n\(index)"
        }
        return RedirectEntry(source: "/" + source.joined(separator: "/") + "/",
                             destination: "/" + destination.joined(separator: "/") + "/", code: entry.code)
    }

    private static func matches(_ path: String, pattern: String) -> Bool {
        let segments = path.split(separator: "/"), parts = pattern.split(separator: "/")
        return segments.count == parts.count && zip(segments, parts).allSatisfy { $1.hasPrefix(":") || $0 == $1 }
    }

    /// The path without the characters that have a meaning in a redirect, or that one can't contain.
    ///
    /// Browsers send a `:` as it is, and Cloudflare reads one before a letter as a name in a pattern. So an
    /// old address such as `/caf:menu/` has no exact redirect: only its encoded form opens the new page.
    private static func writable(_ path: String) -> String {
        path.replacing(#/[*\[\]?#%\s]|:(?=[A-Za-z])/#) { sign in
            sign.output.utf8.map { String(format: "%%%02X", $0) }.joined()
        }
    }

    /// Merges newly computed redirects into the template's existing `redirects.json` contents.
    ///
    /// Decodes `existingJSON` as a `RedirectEntry` array (the template ships `[]`), appends every
    /// entry in `adding` whose `source` isn't already present — existing entries always win, so a
    /// site owner's hand edit or an earlier import's redirect is never silently overwritten — and
    /// re-encodes the result. Re-encoding (rather than string-splicing) keeps the file's formatting
    /// stable regardless of how it was previously written.
    /// - Parameters:
    ///   - existingJSON: The current contents of `redirects.json` — a JSON array of redirect
    ///     entries, `[]` for a template that hasn't been touched yet.
    ///   - adding: The redirects to merge in, e.g. from ``entries(for:keeping:)``.
    /// - Returns: The complete new `redirects.json` contents: `.prettyPrinted`, `.sortedKeys`,
    ///   with a trailing newline.
    /// - Throws: `DecodingError` if `existingJSON` isn't a valid JSON array of `RedirectEntry`.
    public static func merge(existingJSON: String, adding: [RedirectEntry]) throws -> String {
        let existing = try JSONDecoder().decode([RedirectEntry].self, from: Data(existingJSON.utf8))
        var existingSources = Set(existing.map(\.source))

        var merged = existing
        for entry in adding where !existingSources.contains(entry.source) {
            merged.append(entry)
            existingSources.insert(entry.source)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(merged)
        let json = String(decoding: data, as: UTF8.self)
        return json + "\n"
    }

    /// Extracts the path component of a URL string, ignoring scheme/host/query/fragment.
    private static func path(of urlString: String) -> String {
        URLComponents(string: urlString)?.path ?? urlString
    }

    /// Appends a trailing slash if `path` doesn't already end with one, so the served-path
    /// comparison in ``entries(for:keeping:)`` isn't defeated by a bare path missing its slash.
    private static func trailingSlashNormalized(_ path: String) -> String {
        path.hasSuffix("/") ? path : path + "/"
    }
}
