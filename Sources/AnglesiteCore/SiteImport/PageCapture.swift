import Foundation

/// Everything that the app takes from one page of a live website: what `capturePage` in `JS/import-engine`
/// gives (#1615).
public struct PageCapture: Codable, Sendable, Equatable {
    /// What a page says that it is.
    public enum Kind: String, Codable, Sendable {
        /// A post of a blog.
        case post
        case page
        /// A list of posts, or a page that looks like one.
        case list
    }

    public var extraction: ExtractionRecord
    /// The address of the page, after its scripts changed it.
    public var address: String
    /// The title in the window of a browser, which also has the name of the site.
    public var documentTitle: String
    /// The address of each link on the page. Empty in a page that is saved.
    public var links: [String]
    public var tags: [String]
    /// `nil` when the page says nothing.
    public var kind: Kind?
    /// Whether the page asks for a password in place of its content.
    public var isLocked: Bool
    /// The main menu of the site as this page shows it.
    public var menu: [ImportedMenu.Link]
    public var look: SiteLook
    public var forms: [CapturedForm]

    public init(
        extraction: ExtractionRecord, address: String, documentTitle: String = "", links: [String] = [], tags: [String] = [], kind: Kind? = nil,
        isLocked: Bool = false, menu: [ImportedMenu.Link] = [], look: SiteLook = SiteLook(), forms: [CapturedForm] = []
    ) {
        self.extraction = extraction
        self.address = address
        self.documentTitle = documentTitle
        self.links = links
        self.tags = tags
        self.kind = kind
        self.isLocked = isLocked
        self.menu = menu
        self.look = look
        self.forms = forms
    }
}

/// The colors, as `#rrggbb`, and the fonts of an old website.
public struct SiteLook: Codable, Sendable, Equatable {
    public var background: String?
    public var text: String?
    /// The color of the buttons or the links.
    public var accent: String?
    public var headingFont: String?
    public var bodyFont: String?

    public init(background: String? = nil, text: String? = nil, accent: String? = nil, headingFont: String? = nil, bodyFont: String? = nil) {
        self.background = background
        self.text = text
        self.accent = accent
        self.headingFont = headingFont
        self.bodyFont = bodyFont
    }

    /// The same colors for a theme of the new site. Empty when the old one has no color of its own.
    public var themeColors: ThemeColors {
        let isDark = background.flatMap(WCAGContrast.hexToRGB).map { WCAGContrast.relativeLuminance($0) < 0.179 }
        return ThemeColors(main: accent, paper: isDark == false ? background : nil, night: isDark == true ? background : nil)
    }
}

/// A form of an old website. It stays behind, because its answers go to the old host, but the owner can
/// make the same one in the new site.
public struct CapturedForm: Codable, Sendable, Equatable {
    public struct Field: Codable, Sendable, Equatable {
        public var label: String
        /// The `type` of an HTML input, or `textarea` or `select`.
        public var type: String
        public var isRequired: Bool
        /// The choices.
        public var options: [String]

        public init(label: String, type: String, isRequired: Bool = false, options: [String] = []) {
            self.label = label
            self.type = type
            self.isRequired = isRequired
            self.options = options
        }
    }

    public var title: String?
    public var fields: [Field]

    public init(title: String?, fields: [Field]) {
        self.title = title
        self.fields = fields
    }
}

/// Opens a page of an old website as a browser does, with its scripts. The app has the one with a web view
/// (`OffscreenPageReader`).
public protocol PageReading: Sendable {
    /// - Throws: ``PageFinder/VisitError``. Another error counts as a page that doesn't answer.
    func read(_ page: URL) async throws -> PageCapture
}
