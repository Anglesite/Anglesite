import Foundation

/// Codes the owner can change after printing (#2556).
///
/// A changeable code holds a short link on the site, for example `https://example.com/q/menu`,
/// instead of the page's own address. A redirect in `Source/redirects.json` sends the short link
/// on to the page, with the UTM tags. To change where a printed code goes, the owner changes the
/// page or the tags and publishes the site: the redirect changes, and the printed code stays the
/// same.
///
/// Short links live under `/q/`, so they can't take the address of a page. A short link that a
/// printed code may hold is never dropped by an edit: when the owner changes it or turns it off,
/// it is kept in ``QRCodesStore/Entry/retiredShortPaths`` and still goes to the code's page. Only
/// deleting the code removes its redirects.
///
/// The redirects use 302 (temporary), so a browser does not keep the old destination after the
/// owner changes it. The template turns `redirects.json` into Cloudflare's `_redirects` file at
/// build time, so a change takes effect when the site is published.
public enum QRCodeShortLinks {
    /// The folder that every short link goes in.
    public static let folder = "/q/"

    /// Why ``QRCodeShortLinks/mergedRedirects(existing:previous:updated:siteUses:)`` refused a list.
    public enum ConflictError: Error, Equatable, Sendable {
        /// A redirect that no QR code made already uses this short link.
        case usedByOtherRedirect(id: UUID, path: String)
        /// A page or file of the site already has this address, or may have it (a page that a
        /// `[slug]` route makes).
        case usedByPage(id: UUID, path: String)
        /// The code's page and tags don't make a valid redirect destination.
        case invalidDestination(UUID)
    }

    /// Characters a short link may use, besides `/` between its parts.
    private static let pathCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    /// A short link in its saved form: it starts with ``folder`` (`/q/`), has no `/` at its end,
    /// and its parts use only letters, digits and `-._~`.
    ///
    /// - Parameter text: The short link as typed, for example `q/menu/`.
    /// - Returns: The saved form, for example `/q/menu`, or `nil` when the text can't be a short
    ///   link: it is not under `/q/`, it has nothing after `/q/`, it has a space, `?`, `#`, `%` or
    ///   another character a path part can't use, an empty part (`//`), or a `.` or `..` part.
    public static func normalizedPath(_ text: String) -> String? {
        var path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !path.hasPrefix("/") { path = "/" + path }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        guard path.hasPrefix(folder), path.count > folder.count else { return nil }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        for part in parts {
            guard !part.isEmpty, part != ".", part != "..",
                  part.unicodeScalars.allSatisfy({ pathCharacters.contains($0) })
            else { return nil }
        }
        return path
    }

    /// Whether a short link is already in its saved form.
    ///
    /// - Parameter path: The short link.
    /// - Returns: `true` when ``normalizedPath(_:)`` returns the same text.
    public static func isValidPath(_ path: String) -> Bool {
        normalizedPath(path) == path
    }

    /// A short link for a code, from its name: for example `/q/table-menu`, or `/q/table-menu-2`
    /// when that one is taken.
    ///
    /// - Parameters:
    ///   - entry: The code.
    ///   - taken: Short links and page addresses that are already in use.
    /// - Returns: A short link that is not in `taken`.
    public static func suggestedPath(for entry: QRCodesStore.Entry, taken: Set<String> = []) -> String {
        let words = asciiWords(entry.name)
        let base = folder + (words.isEmpty ? "code" : words.joined(separator: "-"))
        var candidate = base
        var number = 2
        while taken.contains(candidate) {
            candidate = "\(base)-\(number)"
            number += 1
        }
        return candidate
    }

    /// The lowercase ASCII words of a name, for short links and file names: `Café Menu` gives
    /// `["caf", "menu"]`.
    static func asciiWords(_ name: String) -> [String] {
        let ascii = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
        return name.lowercased()
            .components(separatedBy: ascii.inverted)
            .filter { !$0.isEmpty }
    }

    /// The redirects a code needs: from its short link, and from each retired short link, to its
    /// page with its tags.
    ///
    /// - Parameter entry: The code.
    /// - Returns: The redirects, current short link first; `[]` for a plain code, or when its page
    ///   can't make a destination.
    public static func redirects(for entry: QRCodesStore.Entry) -> [RedirectsStore.RedirectEntry] {
        guard let destination = QRCodeTarget.sitePath(route: entry.route, tags: entry.utm) else { return [] }
        return entry.allShortPaths.map {
            RedirectsStore.RedirectEntry(source: $0, destination: destination, code: .temporary)
        }
    }

    /// The codes with each changed or removed short link kept as retired, so its redirect stays
    /// for printed copies. A retired short link the code uses again comes back as its current one.
    ///
    /// - Parameters:
    ///   - entries: The codes to save.
    ///   - previous: The saved codes before this change.
    /// - Returns: The codes, with ``QRCodesStore/Entry/retiredShortPaths`` brought up to date.
    public static func retiringChangedShortPaths(_ entries: [QRCodesStore.Entry],
                                                 previous: [QRCodesStore.Entry]) -> [QRCodesStore.Entry] {
        let before = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return entries.map { entry -> QRCodesStore.Entry in
            var entry = entry
            var retired = entry.retiredShortPaths ?? []
            // Oldest first, so the last retired short link is the one the code used most recently.
            let saved = before[entry.id]
            let oldPaths = (saved?.retiredShortPaths ?? []) + (saved?.shortPath.map { [$0] } ?? [])
            for old in oldPaths where old != entry.shortPath && !retired.contains(old) {
                retired.append(old)
            }
            retired.removeAll { $0 == entry.shortPath }
            entry.retiredShortPaths = retired.isEmpty ? nil : retired
            return entry
        }
    }

    /// Whether the site has, or may have, a page or file at a short link: a page in `src/pages`,
    /// a file in `public/`, a `[slug]` route under the same folder, or a content collection that
    /// a root `[collection]` route serves under that folder.
    ///
    /// - Parameters:
    ///   - path: The short link, for example `/q/menu`.
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - context: The site's routes, from `GateContext.build(fromSourceDirectory:)`.
    ///   - fileManager: The file manager, injectable for tests.
    /// - Returns: `true` when a redirect there could hide something.
    public static func siteUses(_ path: String, sourceDirectory: URL, context: GateContext,
                                fileManager: FileManager = .default) -> Bool {
        if context.internalRoutes.contains(path) { return true }
        let parts = path.split(separator: "/").map(String.init)
        guard let first = parts.first else { return false }
        if context.dynamicRouteDirectories.contains(first) { return true }
        if context.dynamicRouteDirectories.contains(GateContext.rootLevelDynamicSentinel) {
            let collection = sourceDirectory.appendingPathComponent("src/content/\(first)", isDirectory: true)
            if fileManager.fileExists(atPath: collection.path) { return true }
        }
        let publicFile = sourceDirectory.appendingPathComponent("public" + path)
        return fileManager.fileExists(atPath: publicFile.path)
    }

    /// The site's redirects with the QR codes' redirects brought up to date.
    ///
    /// The redirects of `previous` codes belong to the QR codes: they are changed in place, or
    /// removed when no code in `updated` uses that short link now. Every other redirect is kept as
    /// it is, and a code may not take its short link.
    ///
    /// - Parameters:
    ///   - existing: The redirects in `redirects.json` now.
    ///   - previous: The saved codes before this change.
    ///   - updated: The codes to save, normalized.
    ///   - siteUses: Whether the site has, or may have, a page or file at a short link (see
    ///     ``siteUses(_:sourceDirectory:context:fileManager:)``). Asked only for short links that
    ///     are new, so a page added later doesn't block every save.
    /// - Returns: The redirects to save, checked with `RedirectsStore.validate(_:)`.
    /// - Throws: A ``ConflictError``, or a `RedirectsStore.ValidationError`.
    public static func mergedRedirects(
        existing: [RedirectsStore.RedirectEntry],
        previous: [QRCodesStore.Entry],
        updated: [QRCodesStore.Entry],
        siteUses: (String) -> Bool = { _ in false }
    ) throws -> [RedirectsStore.RedirectEntry] {
        let owned = Set(previous.flatMap(\.allShortPaths))
        let othersSources = Set(existing.map(\.source).filter { !owned.contains($0) })

        var wanted: [String: RedirectsStore.RedirectEntry] = [:]
        var wantedOrder: [String] = []
        for entry in updated where !entry.allShortPaths.isEmpty {
            for shortPath in entry.allShortPaths {
                guard !othersSources.contains(shortPath) else {
                    throw ConflictError.usedByOtherRedirect(id: entry.id, path: shortPath)
                }
                guard owned.contains(shortPath) || !siteUses(shortPath) else {
                    throw ConflictError.usedByPage(id: entry.id, path: shortPath)
                }
            }
            let rules = Self.redirects(for: entry)
            guard !rules.isEmpty else { throw ConflictError.invalidDestination(entry.id) }
            for rule in rules {
                wanted[rule.source] = rule
                wantedOrder.append(rule.source)
            }
        }

        // Keep the file's order, so the diff shows only what changed.
        var result: [RedirectsStore.RedirectEntry] = []
        var placed = Set<String>()
        for rule in existing {
            if owned.contains(rule.source) {
                if let replacement = wanted[rule.source], !placed.contains(rule.source) {
                    result.append(replacement)
                    placed.insert(rule.source)
                }
            } else {
                result.append(rule)
            }
        }
        for shortPath in wantedOrder where !placed.contains(shortPath) {
            if let rule = wanted[shortPath] { result.append(rule) }
            placed.insert(shortPath)
        }
        try RedirectsStore.validate(result)
        return result
    }

    /// Saves the codes, and brings their redirects in `redirects.json` up to date first.
    ///
    /// A short link that a code changes or turns off is kept as retired (see
    /// ``retiringChangedShortPaths(_:previous:)``), so printed copies keep working. A code that is
    /// not in `entries` any more loses its redirects.
    ///
    /// When no code had or has a short link, `redirects.json` is not read or written. Otherwise
    /// a damaged `redirects.json` stops the save, so it is not replaced. The redirects are written
    /// before `qr-codes.json`: if that second write fails, the next save puts the redirects right.
    ///
    /// - Parameters:
    ///   - entries: The codes to save, in order.
    ///   - previous: The saved codes before this change.
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - fileManager: The file manager, injectable for tests.
    /// - Returns: The normalized list that was written.
    /// - Throws: A `QRCodesStore.ValidationError`, a ``ConflictError``, a
    ///   `RedirectsStore.ValidationError`, or a read or write error.
    @discardableResult
    public static func save(
        _ entries: [QRCodesStore.Entry],
        previous: [QRCodesStore.Entry],
        sourceDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> [QRCodesStore.Entry] {
        let normalized = retiringChangedShortPaths(QRCodesStore.normalized(entries), previous: previous)
        try QRCodesStore.validate(normalized)
        let usesShortLinks = (previous + normalized).contains { !$0.allShortPaths.isEmpty }
        if usesShortLinks {
            let redirects = RedirectsStore(sourceDirectory: sourceDirectory, fileManager: fileManager)
            let context = GateContext.build(fromSourceDirectory: sourceDirectory)
            let merged = try mergedRedirects(existing: try redirects.load(), previous: previous, updated: normalized) {
                siteUses($0, sourceDirectory: sourceDirectory, context: context, fileManager: fileManager)
            }
            try redirects.save(merged)
        }
        return try QRCodesStore(sourceDirectory: sourceDirectory, fileManager: fileManager).save(normalized)
    }
}

/// Saves a QR code into the site itself, so the owner can put it on a page (#2556).
///
/// The SVG goes in `Source/public/qr/`, and the site serves it at `/qr/<name>.svg` after the
/// next publish. The name ends in the start of the code's identifier, so two codes with the same
/// name never share a file.
public enum QRCodeSiteAsset {
    /// The folder in `public/` that QR codes go in.
    public static let folder = "qr"

    /// The file's name, for example `table-menu-qr-1a2b3c4d.svg`: the ASCII words of the code's
    /// name, then `qr`, then the first 8 characters of its identifier.
    ///
    /// - Parameter entry: The code.
    /// - Returns: The file name.
    public static func fileName(for entry: QRCodesStore.Entry) -> String {
        let id = String(entry.id.uuidString.lowercased().prefix(8))
        return (QRCodeShortLinks.asciiWords(entry.name) + ["qr", id]).joined(separator: "-") + ".svg"
    }

    /// Whether the code's file is in the site now.
    ///
    /// - Parameters:
    ///   - entry: The code.
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - fileManager: The file manager, injectable for tests.
    /// - Returns: `true` when ``fileURL(for:sourceDirectory:)`` exists.
    public static func exists(for entry: QRCodesStore.Entry, sourceDirectory: URL,
                              fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: fileURL(for: entry, sourceDirectory: sourceDirectory).path)
    }

    /// The address the site serves the file at, for example `/qr/table-menu-qr.svg`.
    ///
    /// - Parameter entry: The code.
    /// - Returns: The site-absolute path.
    public static func servedPath(for entry: QRCodesStore.Entry) -> String {
        "/\(folder)/\(fileName(for: entry))"
    }

    /// Where the file goes: `<sourceDirectory>/public/qr/<name>.svg`.
    ///
    /// - Parameters:
    ///   - entry: The code.
    ///   - sourceDirectory: The site's `Source/` directory.
    /// - Returns: The file URL.
    public static func fileURL(for entry: QRCodesStore.Entry, sourceDirectory: URL) -> URL {
        sourceDirectory
            .appendingPathComponent("public", isDirectory: true)
            .appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent(fileName(for: entry))
    }

    /// Writes the SVG into the site, and makes the folder when it is not there yet. A file with
    /// the same name is replaced.
    ///
    /// - Parameters:
    ///   - svg: The SVG document, from `QRCodeSVGRenderer`.
    ///   - entry: The code.
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - fileManager: The file manager, injectable for tests.
    /// - Returns: The file that was written.
    /// - Throws: A write error.
    @discardableResult
    public static func write(svg: String, for entry: QRCodesStore.Entry, sourceDirectory: URL,
                             fileManager: FileManager = .default) throws -> URL {
        let url = fileURL(for: entry, sourceDirectory: sourceDirectory)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(svg.utf8).write(to: url, options: .atomic)
        return url
    }
}
