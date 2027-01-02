import Foundation

/// One built-in visual theme, decoded from `Resources/Template/scripts/themes.json`.
public struct Theme: Sendable, Identifiable, Equatable {
    /// Theme id, e.g. "formal" — the stable key persisted in settings and matched by
    /// `ThemeCatalog.theme(id:)`.
    public let id: String
    /// The JSON record's `displayName` — what the gallery shows.
    public let name: String
    /// The JSON record's `description` — one-line gallery copy, also reused as the brand
    /// summary when the theme is applied.
    public let blurb: String
    /// `[color-primary, color-accent]` for the gallery's color-chip preview (fewer entries if a
    /// theme omits one).
    public let swatch: [String]
    /// The record's `vars`: custom-property name (no leading `--`) → value, exactly what
    /// `ThemeApplier` rewrites into `global.css`.
    public let cssVars: [String: String]

    /// Attribution for a ported pack's original theme (spec §1); `nil` for built-ins.
    public struct Credit: Sendable, Equatable, Decodable {
        public let name: String
        public let url: String
        public let license: String
        public init(name: String, url: String, license: String) {
            self.name = name; self.url = url; self.license = license
        }
    }

    /// A font that a theme brings, because a visitor's computer doesn't have it.
    ///
    /// A site gets the file, and its `@font-face` rule, when it takes the theme.
    public struct WebFont: Sendable, Equatable, Decodable {
        /// The CSS family name, as the theme's `font-` values say it.
        public let family: String
        /// The rule's `font-weight`.
        public let weight: String
        /// The WOFF2 file, relative to the template and to a site's `Source/`.
        public let file: String
        /// The license text that stays beside the file.
        public let license: String
    }

    /// What the theme chooser files a theme under, in the order of its headings: first the styles for
    /// any site, then those of a time.
    public enum Group: String, Sendable, CaseIterable {
        /// Screens and light.
        case digital
        /// Order, rules and room.
        case clear
        /// Color and people.
        case warm
        /// The years from 1900 to 1979.
        case century
        /// The 1980s and the 1990s.
        case nineties
        /// The 2000s.
        case millennium
        /// A feeling more than a time.
        case moods
    }

    /// The fonts that this theme brings.
    public let fonts: [WebFont]
    /// The theme's style file, relative to the template: how the parts of a page look, beyond colors
    /// and fonts. It becomes the site's `src/styles/look.css`. `nil` for a theme that has none.
    public let look: String?
    /// The pictures that the style file uses, relative to the template and to a site's `Source/`.
    public let images: [String]
    /// The template that the theme's own files come from; `nil` for a catalog that was not read from
    /// one.
    public let templateURL: URL?

    /// Chooser category (`business|personal|blog|portfolio|organization`); `nil` = Blank
    /// (the base chassis in different palettes — all built-ins).
    public let category: String?
    /// Pack directory name under the template's `packs/`; `nil` = plain CSS-var theme.
    public let pack: String?
    /// Path (relative to the template root) of the committed picture of the theme, in light mode.
    public let thumbnail: String?
    /// The same picture in dark mode; `nil` when ``thumbnail`` is for both.
    public let thumbnailDark: String?
    /// Where the theme chooser files the theme; `nil` for a pack.
    public let group: Group?
    /// Words for what the theme is good for, which the chooser's search reads too.
    public let bestFor: [String]
    /// The chooser doesn't offer the theme: a new community site gets it without a choice.
    public let isUnlisted: Bool
    /// Original-theme attribution; pack entries only.
    public let credit: Credit?

    /// Memberwise creation — normally themes come from ``ThemeCatalog/parse(themesJSON:templateURL:)``, but
    /// tests build them directly.
    public init(id: String, name: String, blurb: String, swatch: [String], cssVars: [String: String],
                category: String? = nil, pack: String? = nil, thumbnail: String? = nil, credit: Credit? = nil,
                fonts: [WebFont] = [], look: String? = nil, images: [String] = [], templateURL: URL? = nil,
                thumbnailDark: String? = nil, group: Group? = nil, bestFor: [String] = [], isUnlisted: Bool = false) {
        self.id = id; self.name = name; self.blurb = blurb; self.swatch = swatch; self.cssVars = cssVars
        self.category = category; self.pack = pack; self.thumbnail = thumbnail; self.credit = credit
        self.fonts = fonts; self.look = look; self.images = images; self.templateURL = templateURL
        self.thumbnailDark = thumbnailDark; self.group = group; self.bestFor = bestFor; self.isUnlisted = isUnlisted
    }
}

/// The built-in themes plus the wizard's default-by-site-type mapping.
public struct ThemeCatalog: Sendable {
    /// All themes in the shared JSON's order — order matters: the first entry is the fallback
    /// default (see ``defaultThemeID(for:)``).
    public let themes: [Theme]
    /// Wraps an already-decoded theme list; production loads via ``load(templateURL:)``.
    public init(themes: [Theme]) { self.themes = themes }

    /// The theme with the given id, or `nil` — lookup by id rather than index so persisted theme
    /// choices survive catalog reordering.
    public func theme(id: String) -> Theme? { themes.first { $0.id == id } }

    /// The themes that an owner can choose: all but the unlisted one.
    public var offered: [Theme] { themes.filter { !$0.isUnlisted } }

    /// The themes that an owner can choose for a site that exists. A pack is not one of them: it has
    /// pages of its own, and a site that exists would get only its colors.
    public var offeredForExistingSite: [Theme] { offered.filter { $0.pack == nil } }

    /// The theme for a site that exists, as a person or the assistant names it: by its id, its full
    /// name, or one part of a name such as "Friendly / Approachable". Upper and lower case are the
    /// same. An unlisted theme is found too, and a pack is not.
    public func themeForExistingSite(named name: String) -> Theme? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let plain = themes.filter { $0.pack == nil }
        return plain.first { $0.id == name }
            ?? plain.first { $0.name.lowercased() == name }
            ?? offeredForExistingSite.first { $0.name.lowercased().components(separatedBy: " / ").contains(name) }
    }

    /// One heading of the theme chooser, with the themes under it.
    public struct Section: Sendable, Identifiable, Equatable {
        /// The heading; `nil` for themes that have no group.
        public let group: Theme.Group?
        /// The themes, in the catalog's order.
        public let themes: [Theme]
        /// The group, as the stable key of the heading.
        public var id: String { group?.rawValue ?? "" }
    }

    /// Files `themes` under their headings, and keeps those that have each word of `query` in their
    /// name, description or purpose. A heading with no theme is left out.
    public static func sections(of themes: [Theme], matching query: String = "") -> [Section] {
        let words = query.split(whereSeparator: \.isWhitespace)
        let found = themes.filter { theme in
            let text = ([theme.name, theme.blurb] + theme.bestFor).joined(separator: " ")
            return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        return (Theme.Group.allCases + [nil]).compactMap { group in
            let own = found.filter { $0.group == group }
            return own.isEmpty ? nil : Section(group: group, themes: own)
        }
    }

    /// The theme that is selected after a search: the same one while the results have it, the first
    /// result when they don't, and none when there is no result. A theme that the owner can't see is
    /// never the one that Create or Continue uses.
    public static func selection(_ current: String?, in themes: [Theme], matching query: String) -> Theme? {
        let found = sections(of: themes, matching: query).flatMap(\.themes)
        return found.first { $0.id == current } ?? found.first
    }

    /// App-side default theme per broad site type. Falls back to the first available theme
    /// if the preferred id isn't present (keeps the drift guard meaningful).
    public func defaultThemeID(for type: SiteType) -> String {
        // Every category with a ported pack prefers its flagship pack (spec §4); #1179's
        // five ports all landed, so only Community (a separate creation flow, not a chooser
        // category) still keeps a plain built-in.
        let preferred: [SiteType: String] = [
            .business: "astrowind", .personal: "cactus", .blog: "astropaper",
            .portfolio: "starfolio", .organization: "astroplate", .community: "community",
            .blank: "neon",
        ]
        let want = preferred[type] ?? "neon"
        if theme(id: want) != nil { return want }
        return themes.first?.id ?? want
    }

    /// Load the bundled template's theme catalog. `templateURL` is the template root
    /// (`TemplateRuntime.resolve().url`); the data lives at scripts/themes.json — the same
    /// file the template's `scripts/themes.ts` imports, so both sides share one source of truth.
    public static func load(templateURL: URL) throws -> ThemeCatalog {
        let url = templateURL.appendingPathComponent("scripts/themes.json")
        return ThemeCatalog(themes: try parse(themesJSON: Data(contentsOf: url), templateURL: templateURL))
    }

    /// The shared catalog is an ordered JSON array of theme records; decoding preserves
    /// the array order (the first entry is the fallback default theme).
    /// `templateURL` is where a theme's own files come from.
    public static func parse(themesJSON data: Data, templateURL: URL? = nil) throws -> [Theme] {
        struct Record: Decodable {
            let id: String
            let displayName: String
            let description: String
            let bestFor: [String]
            let vars: [String: String]
            let category: String?
            let pack: String?
            let thumbnail: String?
            let credit: Theme.Credit?
            let fonts: [Theme.WebFont]?
            let look: String?
            let images: [String]?
            let thumbnailDark: String?
            let group: String?
            let unlisted: Bool?
        }
        return try JSONDecoder().decode([Record].self, from: data).map { record in
            Theme(
                id: record.id,
                name: record.displayName,
                blurb: record.description,
                swatch: ["color-primary", "color-accent"].compactMap { record.vars[$0] },
                cssVars: record.vars,
                category: record.category,
                pack: record.pack,
                thumbnail: record.thumbnail,
                credit: record.credit,
                fonts: record.fonts ?? [],
                look: record.look,
                images: record.images ?? [],
                templateURL: templateURL,
                thumbnailDark: record.thumbnailDark,
                group: record.group.flatMap(Theme.Group.init),
                bestFor: record.bestFor,
                isUnlisted: record.unlisted ?? false
            )
        }
    }
}
