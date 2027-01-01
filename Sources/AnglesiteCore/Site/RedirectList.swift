import Foundation

/// A list of redirects as text, one on each line, in the form that Squarespace has in URL mappings:
/// `/old-page -> /new-page 301` (#1615).
///
/// https://support.squarespace.com/hc/en-us/articles/205815308-URL-redirects
public struct RedirectList: Sendable, Equatable {
    /// The redirects that the lines hold.
    public var entries: [RedirectsStore.RedirectEntry] = []
    /// The lines that aren't a redirect.
    public var unreadLines: [String] = []

    /// Reads the list. Empty lines and lines that start with `#` have no redirect.
    public init(_ text: String) {
        for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) })
        where !line.isEmpty && !line.hasPrefix("#") {
            if let entry = Self.entry(in: line) { entries.append(entry) } else { unreadLines.append(line) }
        }
    }

    private static func entry(in line: String) -> RedirectsStore.RedirectEntry? {
        guard let parts = line.wholeMatch(of: #/(\S+)\s*(?:->|→)\s*(\S+)(?:\s+(\d{3}))?/#),
              let code = RedirectsStore.RedirectEntry.Code(rawValue: parts.3.flatMap { Int($0) } ?? 301)
        else { return nil }
        // Squarespace writes the part that can change as `[name]`, and Cloudflare as `:name`.
        func changed(_ path: Substring) -> String {
            String(path).replacing(#/\[([A-Za-z]\w*)\]/#) { ":" + $0.output.1 }
        }
        let entry = RedirectsStore.RedirectEntry(source: changed(parts.1), destination: changed(parts.2), code: code)
        return (try? RedirectsStore.validate([entry])) == nil ? nil : entry
    }

    /// The redirects of a site with the ones of this list after them.
    ///
    /// A redirect that the site has stays as it is. When the list points to an address that the site
    /// redirects, the new one goes directly to the last address.
    ///
    /// - Parameters:
    ///   - existing: The redirects of the site.
    ///   - sourceDirectory: The site's `Source/`. A redirect hides the page at the same address, so the
    ///     list can't add one where the site has a page.
    public func adding(
        to existing: [RedirectsStore.RedirectEntry], sourceDirectory: URL
    ) -> [RedirectsStore.RedirectEntry] {
        func key(_ path: String) -> String { path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path }
        var result = existing
        var destinations = Dictionary(existing.map { (key($0.source), $0.destination) }, uniquingKeysWith: { first, _ in first })
        for var entry in entries {
            entry.destination = destinations[key(entry.destination)] ?? entry.destination
            guard destinations[key(entry.source)] == nil, key(entry.source) != key(entry.destination),
                  destinations[key(entry.destination)].map(key) != key(entry.source),
                  !Self.hasPage(at: entry.source, in: sourceDirectory)
            else { continue }
            destinations[key(entry.source)] = entry.destination
            result.append(entry)
        }
        return result
    }

    private static func hasPage(at path: String, in sourceDirectory: URL) -> Bool {
        let segments = path.split(separator: "/")
        let fixed = segments.prefix { !$0.contains(":") && !$0.contains("*") }
        let name = fixed.joined(separator: "/")
        if fixed.count < segments.count {
            // A pattern would hide each page in the folder.
            return name.isEmpty || ["src/pages/\(name)", "src/content/\(name)"].contains {
                FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent($0).path)
            }
        }
        let files = ["src/pages/\(name).md", "src/pages/\(name).astro", "src/pages/\(name)/index.md", "src/pages/\(name)/index.astro",
                     "src/content/\(name).md", "src/content/\(name).mdx", "src/content/\(name).mdoc"]
        return name.isEmpty || files.contains { FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent($0).path) }
    }
}
