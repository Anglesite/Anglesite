import Foundation

/// Codes the owner can change after printing (#2556).
///
/// A changeable code holds a short link on the site, for example `https://example.com/q/menu`,
/// instead of the page's own address. A redirect in `Source/redirects.json` sends the short link
/// on to the page, with the UTM tags. To change where a printed code goes, the owner changes the
/// page or the tags and publishes the site: the redirect changes, and the printed code stays the
/// same.
///
/// The redirects use 302 (temporary), so a browser does not keep the old destination after the
/// owner changes it. The template turns `redirects.json` into Cloudflare's `_redirects` file at
/// build time, so a change takes effect when the site is published.
public enum QRCodeShortLinks {
    /// The folder that suggested short links go in.
    public static let folder = "/q/"

    /// Why ``mergedRedirects(existing:previous:updated:pageRoutes:)`` refused a list.
    public enum ConflictError: Error, Equatable, Sendable {
        /// A redirect that no QR code made already uses this short link.
        case usedByOtherRedirect(id: UUID, path: String)
        /// A page of the site already has this address.
        case usedByPage(id: UUID, path: String)
        /// The code's page and tags don't make a valid redirect destination.
        case invalidDestination(UUID)
    }

    /// Characters a short link may use, besides `/` between its parts.
    private static let pathCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    /// A short link in its saved form: it starts with `/`, has no `/` at its end, and its parts use
    /// only letters, digits and `-._~`.
    ///
    /// - Parameter text: The short link as typed, for example `q/menu/`.
    /// - Returns: The saved form, for example `/q/menu`, or `nil` when the text can't be a short
    ///   link: it is empty or `/`, it has a space, `?`, `#`, `%` or another character a path part
    ///   can't use, an empty part (`//`), or a `.` or `..` part.
    public static func normalizedPath(_ text: String) -> String? {
        var path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !path.hasPrefix("/") { path = "/" + path }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, path != "/" else { return nil }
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
        let ascii = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
        let words = entry.name.lowercased()
            .components(separatedBy: ascii.inverted)
            .filter { !$0.isEmpty }
        let base = folder + (words.isEmpty ? "code" : words.joined(separator: "-"))
        var candidate = base
        var number = 2
        while taken.contains(candidate) {
            candidate = "\(base)-\(number)"
            number += 1
        }
        return candidate
    }

    /// The redirect a changeable code needs: from its short link to its page, with its tags.
    ///
    /// - Parameter entry: The code.
    /// - Returns: The redirect, or `nil` when the code has no short link or its page can't make a
    ///   destination.
    public static func redirect(for entry: QRCodesStore.Entry) -> RedirectsStore.RedirectEntry? {
        guard let source = entry.shortPath,
              let destination = QRCodeTarget.sitePath(route: entry.route, tags: entry.utm)
        else { return nil }
        return RedirectsStore.RedirectEntry(source: source, destination: destination, code: .temporary)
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
    ///   - pageRoutes: The site's page addresses, in `GateContext.normalizedRoute(_:)` form.
    /// - Returns: The redirects to save, checked with `RedirectsStore.validate(_:)`.
    /// - Throws: A ``ConflictError``, or a `RedirectsStore.ValidationError`.
    public static func mergedRedirects(
        existing: [RedirectsStore.RedirectEntry],
        previous: [QRCodesStore.Entry],
        updated: [QRCodesStore.Entry],
        pageRoutes: Set<String> = []
    ) throws -> [RedirectsStore.RedirectEntry] {
        let owned = Set(previous.compactMap(\.shortPath))
        let othersSources = Set(existing.map(\.source).filter { !owned.contains($0) })

        var wanted: [String: RedirectsStore.RedirectEntry] = [:]
        var wantedOrder: [String] = []
        for entry in updated {
            guard let shortPath = entry.shortPath else { continue }
            guard !othersSources.contains(shortPath) else {
                throw ConflictError.usedByOtherRedirect(id: entry.id, path: shortPath)
            }
            guard !pageRoutes.contains(shortPath) else {
                throw ConflictError.usedByPage(id: entry.id, path: shortPath)
            }
            guard let rule = Self.redirect(for: entry) else {
                throw ConflictError.invalidDestination(entry.id)
            }
            wanted[shortPath] = rule
            wantedOrder.append(shortPath)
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
        let normalized = QRCodesStore.normalized(entries)
        try QRCodesStore.validate(normalized)
        let usesShortLinks = (previous + normalized).contains { $0.shortPath != nil }
        if usesShortLinks {
            let redirects = RedirectsStore(sourceDirectory: sourceDirectory, fileManager: fileManager)
            let pageRoutes = GateContext.build(fromSourceDirectory: sourceDirectory).internalRoutes
            let merged = try mergedRedirects(existing: try redirects.load(), previous: previous,
                                             updated: normalized, pageRoutes: pageRoutes)
            try redirects.save(merged)
        }
        return try QRCodesStore(sourceDirectory: sourceDirectory, fileManager: fileManager).save(normalized)
    }
}

/// Saves a QR code into the site itself, so the owner can put it on a page (#2556).
///
/// The SVG goes in `Source/public/qr/`, and the site serves it at `/qr/<name>.svg` after the
/// next publish.
public enum QRCodeSiteAsset {
    /// The folder in `public/` that QR codes go in.
    public static let folder = "qr"

    /// The file's name, for example `table-menu-qr.svg`.
    ///
    /// - Parameter entry: The code.
    /// - Returns: The file name.
    public static func fileName(for entry: QRCodesStore.Entry) -> String {
        BrandedQRCodeMaker.fileStem(for: entry) + ".svg"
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
