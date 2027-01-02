import Foundation

/// Gives a page or a post another address (#569). Its file goes to the place for that address, its
/// paths to other files of the site still lead there, and the old address sends visitors to the new one.
public enum PageMover {
    /// Why an address can't be used.
    public enum Problem: Error, Equatable, Sendable {
        /// Nothing in the words can be part of an address.
        case noAddress
        /// A page or a post has this address.
        case taken(String)
        /// The home page, and an entry whose address the site works out in code.
        case cannotMove
    }

    /// A move that can be made.
    public struct Move: Equatable, Sendable {
        /// The file now, and its new place, in the site's folder.
        public let from, to: String
        /// The address now, and the new one.
        public let oldRoute, newRoute: String
    }

    // MARK: The new place

    /// The move of a page to another address, or `nil` when it has this address already.
    ///
    /// - Parameters:
    ///   - file: The page's file in the site's folder.
    ///   - route: Its address now.
    ///   - address: The address that the owner wants.
    ///   - source: The site's folder.
    ///   - fileManager: The files.
    public static func move(
        page file: String, at route: String, to address: String, in source: URL, fileManager: FileManager = .default
    ) throws(Problem) -> Move? {
        let old = plain(route)
        guard old != "/", !file.contains("[") else { throw .cannotMove }
        let new = ContentScaffold.normalizeRoute(address)
        guard new != "/" else { throw .noAddress }
        guard new != old else { return nil }
        guard !hasPage(at: new, in: source, fileManager) else { throw .taken(new) }
        let to = ContentScaffold.pageRelativePath(normalizedRoute: new, extension: (file as NSString).pathExtension)
        return Move(from: file, to: to, oldRoute: old, newRoute: ContentScaffold.servedRoute(new))
    }

    /// The move of a post, or `nil` when it has the address already. It stays in its collection.
    ///
    /// - Parameters:
    ///   - path: The post's file in the site's folder.
    ///   - route: Its address now. `nil` when the site works it out in code.
    ///   - address: The last part of the address that the owner wants.
    ///   - source: The site's folder.
    ///   - fileManager: The files.
    public static func move(
        post path: String, at route: String?, to address: String, in source: URL, fileManager: FileManager = .default
    ) throws(Problem) -> Move? {
        let file = path as NSString
        let name = (file.lastPathComponent as NSString).deletingPathExtension
        // The address of a folder's index comes from the folder, and pictures can be in there too.
        guard let old = route.map(plain), name != "index" else { throw .cannotMove }
        let parts = old.split(separator: "/")
        let slug = ContentScaffold.slugify(address)
        guard !slug.isEmpty else { throw .noAddress }
        guard let last = parts.last, String(last) != slug else { return nil }
        // An address that is not the file's name comes from a field of the entry.
        guard String(last) == EntryAddresses.encoded(name) || String(last) == ContentScaffold.slugify(name),
              let text = try? String(contentsOf: source.appending(path: path), encoding: .utf8),
              ContentScanner.ownSlug(inText: text) == nil else { throw .cannotMove }
        let new = "/" + (parts.dropLast().map(String.init) + [slug]).joined(separator: "/")
        let folder = file.deletingLastPathComponent
        let isTaken = pageExtensions.contains { ending in
            [".\(ending)", "/index.\(ending)"].contains {
                fileManager.fileExists(atPath: source.appending(path: "\(folder)/\(slug)\($0)").path(percentEncoded: false))
            }
        }
        guard !isTaken else { throw .taken(new) }
        return Move(
            from: path, to: "\(folder)/\(slug).\(file.pathExtension)", oldRoute: old,
            newRoute: ContentScaffold.servedRoute(new))
    }

    private static let pageExtensions = ["astro", "md", "mdx", "mdoc", "markdown", "html"]

    private static func hasPage(at route: String, in source: URL, _ fileManager: FileManager) -> Bool {
        pageExtensions.contains { ending in
            ["src/pages\(route).\(ending)", "src/pages\(route)/index.\(ending)"].contains {
                fileManager.fileExists(atPath: source.appending(path: $0).path(percentEncoded: false))
            }
        }
    }

    /// An address with no `/` at its end, as `redirects.json` and a page's file name have it.
    private static func plain(_ route: String) -> String {
        route.count > 1 && route.hasSuffix("/") ? String(route.dropLast()) : route
    }

    // MARK: The files

    /// Makes the move on disk. When a step fails, the site is as it was.
    ///
    /// - Returns: The changed files, for the site's history and for Undo.
    public static func apply(_ move: Move, in source: URL, fileManager: FileManager = .default) throws -> [FileChange] {
        let (old, new) = (source.appending(path: move.from), source.appending(path: move.to))
        let list = source.appending(path: "redirects.json")
        let before = try String(contentsOf: old, encoding: .utf8)
        let after = repointed(before, from: move.from, to: move.to, in: source, fileManager)
        let redirectsBefore = try? String(contentsOf: list, encoding: .utf8)
        try fileManager.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(after.utf8).write(to: new, options: .atomic)
        do {
            let store = RedirectsStore(sourceDirectory: source)
            try store.save(redirects(try store.load(), after: move))
            try fileManager.removeItem(at: old)
        } catch {
            try? fileManager.removeItem(at: new)
            if let redirectsBefore { try? Data(redirectsBefore.utf8).write(to: list, options: .atomic) } else { try? fileManager.removeItem(at: list) }
            throw error
        }
        return [
            FileChange(path: move.to, before: nil, after: after),
            FileChange(path: move.from, before: before, after: nil),
            FileChange(path: "redirects.json", before: redirectsBefore, after: try String(contentsOf: list, encoding: .utf8)),
        ]
    }

    /// One file of a change, with what was in it and what is in it now. `nil` is a file that isn't there.
    public struct FileChange: Equatable, Sendable {
        public let path: String
        public let before, after: String?

        /// A change from `before` to `after`.
        public init(path: String, before: String?, after: String?) { (self.path, self.before, self.after) = (path, before, after) }
    }

    /// The old address leads to the new one, also from addresses that the page had before.
    static func redirects(_ entries: [RedirectsStore.RedirectEntry], after move: Move) -> [RedirectsStore.RedirectEntry] {
        let new = plain(move.newRoute)
        var entries = entries.filter { ![new, move.oldRoute].contains(plain($0.source)) }
        for index in entries.indices where plain(entries[index].destination) == move.oldRoute {
            entries[index].destination = move.newRoute
        }
        return entries + [.init(source: move.oldRoute, destination: move.newRoute)]
    }

    /// Changes the relative paths of a file that goes to another folder, such as the one of its layout. Only
    /// a path that leads to a file of the site changes, so an address in a link stays as it is.
    static func repointed(
        _ contents: String, from old: String, to new: String, in source: URL, _ fileManager: FileManager = .default
    ) -> String {
        func folder(_ path: String) -> [String] { path.split(separator: "/").dropLast().map(String.init) }
        let (oldFolder, newFolder) = (folder(old), folder(new))
        guard oldFolder != newFolder else { return contents }
        let path = #/(?<start>["'`(]|^layout:\s*)(?<path>\.{1,2}/[^"'`)\s]+)/#.anchorsMatchLineEndings()
        return contents.replacing(path) { match in
            var target = oldFolder
            for part in match.path.split(separator: "/") {
                switch part {
                case ".": continue
                case "..": if target.popLast() == nil { return String(match.0) }
                default: target.append(String(part))
                }
            }
            // `import "../scripts/menu"` can leave out the ending.
            let isThere = ["", ".ts", ".js", ".mjs", ".tsx", ".jsx", "/index.ts", "/index.js"].contains {
                let file = (target.joined(separator: "/") + $0).split(separator: "?")[0]
                // A folder is an address in a link, such as `../blog/`.
                var isFolder: ObjCBool = false
                let path = source.appending(path: String(file)).path(percentEncoded: false)
                return fileManager.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
            }
            guard isThere else { return String(match.0) }
            let shared = zip(newFolder, target).prefix { $0 == $1 }.count
            let up = newFolder.count - shared
            return match.start + (up == 0 ? "./" : String(repeating: "../", count: up)) + target.dropFirst(shared).joined(separator: "/")
        }
    }
}
