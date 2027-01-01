import Foundation

/// A list of redirects as text, one on each line, in the form that Squarespace has in URL mappings:
/// `/old-page -> /new-page 301` (#1615).
///
/// https://support.squarespace.com/hc/en-us/articles/205815308-URL-redirects
public struct RedirectList: Sendable, Equatable {
    /// The redirects that the lines hold.
    public private(set) var entries: [RedirectsStore.RedirectEntry] = []
    /// The lines that aren't a redirect.
    public private(set) var unreadLines: [String] = []
    /// The line of each redirect, as the owner wrote it.
    private var lines: [String] = []

    /// Reads the list. Empty lines and lines that start with `#` have no redirect.
    public init(_ text: String) {
        for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) })
        where !line.isEmpty && !line.hasPrefix("#") {
            if let entry = Self.entry(in: line) {
                entries.append(entry)
                lines.append(line)
            } else {
                unreadLines.append(line)
            }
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
    ///   - sourceDirectory: The site's `Source/`. A redirect hides the page or the file at the same
    ///     address, so the list can't add one where the site has something.
    /// - Returns: The redirects, and the lines that didn't come in: the site uses the address already, or
    ///   the line leads back to it.
    public func adding(
        to existing: [RedirectsStore.RedirectEntry], sourceDirectory: URL
    ) -> (entries: [RedirectsStore.RedirectEntry], leftOut: [String]) {
        func key(_ path: String) -> String { path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path }
        let addresses = SiteAddresses(in: sourceDirectory)
        var result = existing, leftOut: [String] = []
        var destinations = Dictionary(existing.map { (key($0.source), $0.destination) }, uniquingKeysWith: { first, _ in first })
        for (var entry, line) in zip(entries, lines) {
            entry.destination = destinations[key(entry.destination)] ?? entry.destination
            guard destinations[key(entry.source)] == nil, key(entry.source) != key(entry.destination),
                  destinations[key(entry.destination)].map(key) != key(entry.source),
                  !addresses.isInUse(entry.source)
            else {
                leftOut.append(line)
                continue
            }
            destinations[key(entry.source)] = entry.destination
            result.append(entry)
        }
        return (result, leftOut)
    }
}

/// The addresses that a site has something at: pages, entries, feeds and files.
struct SiteAddresses {
    /// The parts of each address that exists.
    private var addresses = Set<[String]>()
    /// The folders whose pages come from content, such as the blog. An entry that comes later needs its
    /// address too.
    private var listFolders = Set<[String]>()

    init(in sourceDirectory: URL) {
        for path in Self.files(in: sourceDirectory.appendingPathComponent("public")) { addresses.insert(Self.withoutIndex(path)) }
        for path in Self.files(in: sourceDirectory.appendingPathComponent("src/pages")) where !path.contains(where: { $0.hasPrefix("_") }) {
            let folder = Array(path.dropLast())
            guard !folder.contains(where: { $0.contains("[") }) else { continue }
            if path.last!.contains("[") { listFolders.insert(folder) } else { addresses.insert(Self.withoutExtension(path)) }
        }
        for path in Self.files(in: sourceDirectory.appendingPathComponent("src/content")) where path.count > 1 {
            listFolders.insert([path[0]])
            addresses.insert(Self.withoutExtension(path))
        }
    }

    /// Whether a redirect with this source hides something.
    func isInUse(_ source: String) -> Bool {
        let parts = source.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return true }
        guard parts.contains(where: Self.isOpen) else { return addresses.contains(parts) || addresses.contains(Self.decoded(parts)) }
        return addresses.contains { Self.fits($0, parts) } || listFolders.contains { Self.fits($0 + [nil], parts) }
    }

    /// Whether the pattern fits the address, part by part. A `nil` is any name.
    private static func fits(_ address: [String?], _ pattern: [String]) -> Bool {
        for (index, part) in pattern.enumerated() {
            if let star = part.firstIndex(of: "*") {
                // The star takes the rest of the address, also when there is none.
                guard index < address.count else { return index == address.count && star == part.startIndex }
                return address[index].map { $0.hasPrefix(part[..<star]) } ?? true
            }
            guard index < address.count else { return false }
            if let name = address[index], name != part, !isOpen(part) || !name.hasPrefix(part.prefix { $0 != ":" }) { return false }
            if address[index] == nil, !isOpen(part) { return false }
        }
        return address.count == pattern.count
    }

    /// Whether the part stands for more than one name.
    private static func isOpen(_ part: String) -> Bool { part.contains(#/\*|:[A-Za-z]/#) }

    private static func decoded(_ parts: [String]) -> [String] { parts.map { $0.removingPercentEncoding ?? $0 } }

    private static func withoutExtension(_ path: [String]) -> [String] {
        withoutIndex(Array(path.dropLast()) + [(path.last! as NSString).deletingPathExtension])
    }

    private static func withoutIndex(_ path: [String]) -> [String] {
        ["index", "index.html"].contains(path.last) ? Array(path.dropLast()) : path
    }

    /// Windows writes the path of a file with `\`.
    private static func isSeparator(_ sign: Character) -> Bool {
        #if os(Windows)
        sign == "/" || sign == "\\"
        #else
        sign == "/"
        #endif
    }

    /// The path of each file in the folder, in parts.
    private static func files(in folder: URL) -> [[String]] {
        guard let all = FileManager.default.enumerator(atPath: folder.path) else { return [] }
        return all.compactMap { $0 as? String }.filter { path in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path, isDirectory: &isFolder) && !isFolder.boolValue
        }.map { $0.split(whereSeparator: isSeparator).map(String.init) }
    }
}
