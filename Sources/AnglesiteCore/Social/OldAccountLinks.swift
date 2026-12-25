import Foundation

/// A place in the site that still names the owner's old Fediverse account (#2696).
public enum OldAccountLink: Sendable, Hashable, Comparable {
    /// A page or a post, by its address on the site.
    case page(address: String)
    /// The owner's profile, on the site or for the Fediverse.
    case profile
    case settings
    case redirects
    /// A component or a layout, which can be on many pages. The name has no file extension.
    case component(name: String)
    case file(name: String)
}

/// Finds the places that name an old account, for the owner to change before the old server stops
/// (#2696). It only reads: some of them, such as a post about the move, may be right as they are.
///
/// The Moved From list isn't one of these places. It must keep the old account, because it proves
/// that both accounts are the owner's.
struct OldAccountLinks: Sendable {
    /// More than any page has. A larger file is data.
    static let maximumFileBytes = 1024 * 1024
    private static let extensions: Set<String> = [
        "astro", "css", "html", "js", "json", "jsx", "md", "mdoc", "mdx", "mjs", "opml", "svg", "ts", "tsx", "txt",
        "xml", "yaml", "yml",
    ]
    private static let skippedDirectories: Set<String> = ["node_modules", "dist", ".astro", ".git"]
    /// The kept posts of an old account name it on each page, and stay right after its server stops.
    private static let oldPosts = ["public", OldPostsStore.directory]

    private static let settingsFile = ".site-config"
    /// The app's own redirects go here too. It has no extension, so it is searched by name.
    private static let redirectsFile = "public/_redirects"

    private let pattern: NSRegularExpression?

    /// - Parameters:
    ///   - handle: The old account as `@name@host`.
    ///   - actor: Its actor IRI.
    init(handle: String, actor: String) {
        guard let (name, host) = CommunityActorResolver.parseHandle(handle) else {
            pattern = nil
            return
        }
        let escape = NSRegularExpression.escapedPattern(for:)
        // The handle can end with another host than the server's own.
        let hosts = Set([host, URL(string: actor)?.host ?? host]).sorted().map(escape).joined(separator: "|")
        // Not a part of a longer name or host. `/@name.rss` is the account's feed.
        let end = #"(?![A-Za-z0-9_]|[.-](?!(?:rss|json)\b)[A-Za-z0-9])"#
        pattern = try? NSRegularExpression(
            pattern: [
                #"(?<![A-Za-z0-9.-])(?:\#(hosts))/(?:web/)?(?:@|users/)\#(escape(name))\#(end)"#,
                // Without the first `@`, it may be an email address.
                #"(?:(?<![A-Za-z0-9_.])@|acct:)\#(escape(name))@\#(escape(host))\#(end)"#,
                #"\#(escape(actor))\#(end)"#,
            ].joined(separator: "|"),
            options: .caseInsensitive)
    }

    /// Whether `text` names the old account.
    func isNamed(in text: String) -> Bool {
        pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// The places in the site at `sourceDirectory`, each one time, pages first.
    func find(in sourceDirectory: URL) -> [OldAccountLink] {
        let root = sourceDirectory.standardizedFileURL.path
        var files = [Self.settingsFile, "anglesite.json", "redirects.json", Self.redirectsFile]
            .map(sourceDirectory.appendingPathComponent)
        for directory in ["src", "public"] {
            files += Self.files(in: sourceDirectory.appendingPathComponent(directory, isDirectory: true))
        }
        let places = files.compactMap { file -> OldAccountLink? in
            guard var text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            let path = String(file.standardizedFileURL.path.dropFirst(root.count + 1))
            if path == Self.settingsFile {
                for entry in MovedFromAccounts.entries(in: text) {
                    text = MovedFromAccounts.removing(entry, from: text)
                }
            }
            return isNamed(in: text) ? Self.place(ofFile: path) : nil
        }
        return Set(places).sorted()
    }

    /// What the owner knows the file at `path` as, which is relative to `Source/`.
    static func place(ofFile path: String) -> OldAccountLink {
        let name = (path as NSString).lastPathComponent
        let bareName = (name as NSString).deletingPathExtension
        switch path {
        case "anglesite.json", "src/data/profile.json": return .profile
        case settingsFile: return .settings
        case "redirects.json", redirectsFile: return .redirects
        default: break
        }
        let isPage = ["astro", "html", "md", "mdoc", "mdx"].contains((path as NSString).pathExtension.lowercased())
        if isPage, ["src/pages/", "src/content/"].contains(where: path.hasPrefix) {
            guard let bracket = path.firstIndex(of: "[") else {
                return .page(address: SiteContentChunker.route(forRelativePath: path))
            }
            // `tags/[tag].astro` makes many pages, so it goes by the one that they are all under.
            let parent = path[..<bracket].split(separator: "/").dropFirst(2).joined(separator: "/")
            return parent.isEmpty ? .file(name: name) : .page(address: "/\(parent)")
        }
        return path.hasPrefix("src/components/") || path.hasPrefix("src/layouts/")
            ? .component(name: bareName) : .file(name: name)
    }

    private static func files(in directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: .skipsHiddenFiles)
        else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            if skippedDirectories.contains(url.lastPathComponent) || url.pathComponents.suffix(2) == oldPosts {
                enumerator.skipDescendants()
                continue
            }
            // A symbolic link isn't a regular file, so a loop of them can't happen.
            guard extensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, values.fileSize ?? 0 <= maximumFileBytes
            else { continue }
            files.append(url)
        }
        return files
    }
}
