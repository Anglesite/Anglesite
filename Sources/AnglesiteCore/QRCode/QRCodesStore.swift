import Foundation

/// UTM tags added to the URL a QR code opens, so the owner's analytics can count scans (#2556).
public struct QRCodeUTMTags: Sendable, Equatable, Codable {
    /// `utm_source`, `qr` by default.
    public var source: String
    /// `utm_medium`, `print` by default.
    public var medium: String
    /// `utm_campaign`.
    public var campaign: String
    /// `utm_term`, left out when empty.
    public var term: String?
    /// `utm_content`, left out when empty.
    public var content: String?

    /// Makes a tag set.
    ///
    /// - Parameters:
    ///   - source: `utm_source`.
    ///   - medium: `utm_medium`.
    ///   - campaign: `utm_campaign`.
    ///   - term: `utm_term`, or `nil`.
    ///   - content: `utm_content`, or `nil`.
    public init(source: String = "qr", medium: String = "print", campaign: String = "",
                term: String? = nil, content: String? = nil) {
        self.source = source
        self.medium = medium
        self.campaign = campaign
        self.term = term
        self.content = content
    }

    /// Copies the tags of a saved UTM code (#1092), so a QR code can share a campaign with the
    /// site's feeds.
    ///
    /// - Parameter campaign: A campaign from `utm-codes.json`.
    public init(_ campaign: UTMCodesStore.Campaign) {
        self.init(source: campaign.source, medium: campaign.medium, campaign: campaign.campaign,
                  term: campaign.term, content: campaign.content)
    }

    /// The query items, in the conventional order, without empty values.
    public var queryItems: [URLQueryItem] {
        [("utm_source", source), ("utm_medium", medium), ("utm_campaign", campaign),
         ("utm_term", term ?? ""), ("utm_content", content ?? "")]
            .map { ($0.0, $0.1.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.1.isEmpty }
            .map { URLQueryItem(name: $0.0, value: $0.1) }
    }
}

/// Builds the URL a QR code opens: the site's public URL, the page's route and any UTM tags.
public enum QRCodeTarget {
    /// Joins a site URL and a route, then adds UTM tags.
    ///
    /// The route can carry its own query and fragment (`/menu?table=4#drinks`). It may come from
    /// `qr-codes.json`, which is edited outside the app too, so it is read leniently: characters
    /// that are not allowed in a URL (a space, `é`, a stray `%`) are percent-encoded, and parts that
    /// are already percent-encoded are kept as they are. A query on the site URL is kept, and the
    /// route's query and the tags are added after it.
    ///
    /// - Parameters:
    ///   - siteURL: The site's public URL, for example `https://example.com` (see
    ///     `DeployCoordinator.resolveSiteURL(siteDirectory:)`).
    ///   - route: The page's path, for example `/menu`. Empty means the home page.
    ///   - tags: UTM tags to add, or `nil`.
    /// - Returns: The URL, or `nil` when `siteURL` is not an `http` or `https` URL with a host.
    public static func url(siteURL: String, route: String, tags: QRCodeUTMTags? = nil) -> URL? {
        guard var components = URLComponents(string: siteURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty
        else { return nil }

        var routeText = route.trimmingCharacters(in: .whitespacesAndNewlines)
        if !routeText.hasPrefix("/") { routeText = "/" + routeText }
        guard let routeParts = URLComponents(string: encodingDisallowedCharacters(routeText)) else { return nil }

        let basePath = components.percentEncodedPath.hasSuffix("/")
            ? String(components.percentEncodedPath.dropLast())
            : components.percentEncodedPath
        components.percentEncodedPath = basePath + routeParts.percentEncodedPath

        let tagQuery = (tags?.queryItems ?? [])
            .map { "\(encodeQueryPart($0.name))=\(encodeQueryPart($0.value ?? ""))" }
            .joined(separator: "&")
        let query = [components.percentEncodedQuery, routeParts.percentEncodedQuery, tagQuery]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: "&")
        components.percentEncodedQuery = query.isEmpty ? nil : query
        if let fragment = routeParts.percentEncodedFragment {
            components.percentEncodedFragment = fragment
        }
        return components.url
    }

    /// The site-absolute part of ``url(siteURL:route:tags:)``: the route's path, its query with the
    /// tags added, and its fragment, for example `/menu?utm_source=qr&utm_medium=print`.
    ///
    /// A changeable code's redirect uses this as its destination, so the redirect sends a scan to
    /// the same page, with the same tags, as a plain code would.
    ///
    /// - Parameters:
    ///   - route: The page's path. Empty means the home page.
    ///   - tags: UTM tags to add, or `nil`.
    /// - Returns: The path, query and fragment, or `nil` when the route can't make a URL.
    public static func sitePath(route: String, tags: QRCodeUTMTags? = nil) -> String? {
        guard let full = Self.url(siteURL: "https://site.invalid", route: route, tags: tags),
              let components = URLComponents(url: full, resolvingAgainstBaseURL: false)
        else { return nil }
        var path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery, !query.isEmpty { path += "?" + query }
        if let fragment = components.percentEncodedFragment, !fragment.isEmpty { path += "#" + fragment }
        return path
    }

    /// Characters a route may use as they are: the URL query set, plus `#` to start a fragment.
    private static let routeAllowed = CharacterSet.urlQueryAllowed.union(CharacterSet(charactersIn: "#"))

    /// Percent-encodes every character a URL does not allow, and every `%` that does not start a
    /// valid `%XX` escape. Valid escapes are kept, so an encoded route is not encoded twice.
    static func encodingDisallowedCharacters(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var result = ""
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "%" {
                let isEscape = index + 2 < scalars.count
                    && scalars[index + 1].properties.isASCIIHexDigit
                    && scalars[index + 2].properties.isASCIIHexDigit
                result += isEscape ? "%" : "%25"
            } else if routeAllowed.contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else {
                for byte in String(scalar).utf8 { result += String(format: "%%%02X", byte) }
            }
            index += 1
        }
        return result
    }

    /// Characters a UTM name or value may use without encoding: letters, digits and `-._~`.
    private static let queryPartAllowed = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    /// Percent-encodes one query name or value, so `&`, `=`, `+` and `#` in a tag cannot break
    /// the query.
    static func encodeQueryPart(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: queryPartAllowed) ?? text
    }
}

/// Reads and writes `Source/qr-codes.json`: the site's saved QR codes, so the owner can export
/// the same code again later (#2556 open choice 3).
///
/// The file is in the `Source/` git repo, next to `utm-codes.json` and `redirects.json`, because
/// a printed code is part of the site: it travels with the repo and stays editable outside the
/// app. Only the recipe is saved (page, tags, look); the image is made again on export from the
/// site's current brand.
public struct QRCodesStore: Sendable {
    /// One saved QR code.
    public struct Entry: Sendable, Equatable, Codable, Identifiable {
        /// A stable identifier.
        public var id: UUID
        /// The owner's name for the code, for example "Table menu".
        public var name: String
        /// The page's route, for example `/menu`.
        public var route: String
        /// UTM tags, or `nil` for a plain URL.
        public var utm: QRCodeUTMTags?
        /// The text under the code, or `nil` for no frame.
        public var callToAction: String?
        /// Whether the site's logo goes in the center.
        public var showsLogo: Bool
        /// The module shape, or `nil` to follow the site's corner radius.
        public var moduleShape: QRCodeStyle.ModuleShape?
        /// The short link the code opens, for example `/q/table-menu`, or `nil` for a code that
        /// opens the page directly.
        ///
        /// With a short link, the printed code holds only the short link, and a redirect in
        /// `redirects.json` sends it on to ``route`` with the tags. So the owner can change the page
        /// or the tags after the code is printed (#2556). See ``QRCodeShortLinks``.
        public var shortPath: String?
        /// Short links this code used before, or `nil` for none.
        ///
        /// Printed copies may still hold them, so their redirects stay and go to the code's
        /// current page. ``QRCodeShortLinks/save(_:previous:sourceDirectory:fileManager:)`` adds a
        /// short link here when the owner changes it or turns it off. Deleting the code removes them.
        public var retiredShortPaths: [String]?

        /// Every short link that has a redirect for this code: the current one first, then the
        /// retired ones.
        public var allShortPaths: [String] {
            (shortPath.map { [$0] } ?? []) + (retiredShortPaths ?? [])
        }

        /// Makes an entry.
        ///
        /// - Parameters:
        ///   - id: A stable identifier.
        ///   - name: The owner's name for the code.
        ///   - route: The page's route.
        ///   - utm: UTM tags, or `nil`.
        ///   - callToAction: The text under the code, or `nil`.
        ///   - showsLogo: Whether the logo goes in the center.
        ///   - moduleShape: The module shape, or `nil` to follow the site.
        ///   - shortPath: The short link, or `nil` for a code that opens the page directly.
        ///   - retiredShortPaths: Short links this code used before, or `nil`.
        public init(id: UUID = UUID(), name: String = "", route: String = "/", utm: QRCodeUTMTags? = nil,
                    callToAction: String? = nil, showsLogo: Bool = true,
                    moduleShape: QRCodeStyle.ModuleShape? = nil, shortPath: String? = nil,
                    retiredShortPaths: [String]? = nil) {
            self.id = id
            self.name = name
            self.route = route
            self.utm = utm
            self.callToAction = callToAction
            self.showsLogo = showsLogo
            self.moduleShape = moduleShape
            self.shortPath = shortPath
            self.retiredShortPaths = retiredShortPaths
        }

        /// The style for this entry: the site's brand style with the entry's choices on top.
        ///
        /// - Parameter brand: The site's resolved brand style.
        /// - Returns: The style to render.
        public func style(over brand: QRCodeStyle) -> QRCodeStyle {
            var style = brand
            style.showsLogo = brand.showsLogo && showsLogo
            style.callToAction = callToAction
            if let moduleShape {
                style.moduleShape = moduleShape
                style.roundedFinders = moduleShape != .square
            }
            return style
        }
    }

    /// Why ``QRCodesStore/save(_:)`` refused a list.
    public enum ValidationError: Error, Equatable, Sendable {
        /// A code has no name.
        case missingName(UUID)
        /// A code's route does not start with `/`.
        case invalidRoute(UUID)
        /// Two codes share an identifier.
        case duplicateID(UUID)
        /// A code's short link is not a valid path (see ``QRCodeShortLinks/isValidPath(_:)``).
        case invalidShortPath(UUID)
        /// Two codes share a short link.
        case duplicateShortPath(UUID)
        /// A code's short link is the same as its own page, so the redirect would loop.
        case shortPathIsRoute(UUID)
        /// A code's page is a short link of a QR code, so one redirect would lead to another.
        case routeIsShortLink(UUID)
    }

    private let store: CodableFileStore<[Entry]>

    /// Roots the store at `<sourceDirectory>/qr-codes.json`.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - fileManager: The file manager, injectable for tests.
    public init(sourceDirectory: URL, fileManager: FileManager = .default) {
        self.store = .json(
            fileURL: sourceDirectory.appendingPathComponent("qr-codes.json"),
            fileManager: fileManager)
    }

    /// The saved codes; `[]` when the file does not exist yet.
    ///
    /// - Returns: The saved codes, in the owner's order.
    /// - Throws: A decoding or read error for a damaged file.
    public func load() throws -> [Entry] {
        try store.load() ?? []
    }

    /// Validates, trims and writes the whole list.
    ///
    /// - Parameter entries: The codes to save, in order.
    /// - Returns: The normalized list that was written.
    /// - Throws: A ``ValidationError`` before writing, or the write error.
    @discardableResult
    public func save(_ entries: [Entry]) throws -> [Entry] {
        let normalized = Self.normalized(entries)
        try Self.validate(normalized)
        try store.save(normalized)
        return normalized
    }

    /// The list as ``save(_:)`` writes it: names, routes and short links trimmed, an empty call to
    /// action removed, and each short link in ``QRCodeShortLinks/normalizedPath(_:)`` form.
    ///
    /// - Parameter entries: The codes, in order.
    /// - Returns: The normalized codes, in the same order.
    public static func normalized(_ entries: [Entry]) -> [Entry] {
        entries.map { entry -> Entry in
            var entry = entry
            entry.name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            entry.route = entry.route.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmed = entry.callToAction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            entry.callToAction = trimmed.isEmpty ? nil : trimmed
            if let shortPath = entry.shortPath?.trimmingCharacters(in: .whitespacesAndNewlines) {
                // An invalid short link, an empty one too, is kept as typed, so `validate` refuses
                // it. Only `nil` makes a plain code: an emptied field must not drop a live redirect.
                entry.shortPath = QRCodeShortLinks.normalizedPath(shortPath) ?? shortPath
            }
            if let retired = entry.retiredShortPaths {
                entry.retiredShortPaths = retired.isEmpty ? nil : retired
            }
            return entry
        }
    }

    /// Checks that every code has a name, a route that starts with `/`, and its own identifier;
    /// that each short link is a valid path that no other code uses; and that no code's page is a
    /// short link.
    ///
    /// - Parameter entries: The codes to check.
    /// - Throws: The first ``ValidationError`` found.
    public static func validate(_ entries: [Entry]) throws {
        var seen = Set<UUID>()
        var seenShortPaths = Set<String>()
        for entry in entries {
            guard seen.insert(entry.id).inserted else { throw ValidationError.duplicateID(entry.id) }
            guard !entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ValidationError.missingName(entry.id)
            }
            guard entry.route.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") else {
                throw ValidationError.invalidRoute(entry.id)
            }
            for shortPath in entry.allShortPaths {
                guard QRCodeShortLinks.isValidPath(shortPath) else {
                    throw ValidationError.invalidShortPath(entry.id)
                }
                guard seenShortPaths.insert(shortPath).inserted else {
                    throw ValidationError.duplicateShortPath(entry.id)
                }
                guard GateContext.normalizedRoute(entry.route) != shortPath else {
                    throw ValidationError.shortPathIsRoute(entry.id)
                }
            }
        }
        for entry in entries where seenShortPaths.contains(GateContext.normalizedRoute(entry.route)) {
            throw ValidationError.routeIsShortLink(entry.id)
        }
    }
}
