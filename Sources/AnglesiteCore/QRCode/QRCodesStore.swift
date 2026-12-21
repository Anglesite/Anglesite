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

        var path = route.trimmingCharacters(in: .whitespacesAndNewlines)
        var routeQuery: String?
        if let hash = path.firstIndex(of: "#") {
            components.fragment = String(path[path.index(after: hash)...])
            path = String(path[..<hash])
        }
        if let question = path.firstIndex(of: "?") {
            routeQuery = String(path[path.index(after: question)...])
            path = String(path[..<question])
        }
        if !path.hasPrefix("/") { path = "/" + path }
        let base = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = base + path
        if let routeQuery, !routeQuery.isEmpty { components.percentEncodedQuery = routeQuery }

        let extra = tags?.queryItems ?? []
        if !extra.isEmpty {
            components.queryItems = (components.queryItems ?? []) + extra
        }
        return components.url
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
        public init(id: UUID = UUID(), name: String = "", route: String = "/", utm: QRCodeUTMTags? = nil,
                    callToAction: String? = nil, showsLogo: Bool = true,
                    moduleShape: QRCodeStyle.ModuleShape? = nil) {
            self.id = id
            self.name = name
            self.route = route
            self.utm = utm
            self.callToAction = callToAction
            self.showsLogo = showsLogo
            self.moduleShape = moduleShape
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
        let normalized = entries.map { entry -> Entry in
            var entry = entry
            entry.name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            entry.route = entry.route.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmed = entry.callToAction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            entry.callToAction = trimmed.isEmpty ? nil : trimmed
            return entry
        }
        try Self.validate(normalized)
        try store.save(normalized)
        return normalized
    }

    /// Checks that every code has a name, a route that starts with `/`, and its own identifier.
    ///
    /// - Parameter entries: The codes to check.
    /// - Throws: The first ``ValidationError`` found.
    public static func validate(_ entries: [Entry]) throws {
        var seen = Set<UUID>()
        for entry in entries {
            guard seen.insert(entry.id).inserted else { throw ValidationError.duplicateID(entry.id) }
            guard !entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ValidationError.missingName(entry.id)
            }
            guard entry.route.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") else {
                throw ValidationError.invalidRoute(entry.id)
            }
        }
    }
}
