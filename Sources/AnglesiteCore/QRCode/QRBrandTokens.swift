import Foundation

/// The few brand values a branded QR code uses, read from the site's design (#2556).
///
/// Values are kept exactly as the site declares them (for example `#1d4ed8`, `0.5rem`,
/// `'Inter', system-ui, sans-serif`). ``QRBrandStyleResolver`` decides what is safe to use.
public struct QRBrandTokens: Sendable, Equatable {
    /// The brand color (`--color-primary`).
    public var primary: String?
    /// The body text color (`--color-text`), the fallback when the brand color is too light.
    public var text: String?
    /// The page background (`--color-background`).
    public var background: String?
    /// The medium corner radius (`--radius-md`); a value above zero gives rounded modules.
    public var radius: String?
    /// The heading font stack (`--font-heading`), used for the call to action under the code.
    public var headingFont: String?

    /// Makes a token set. Every value is optional, because a hand-edited site can leave any of
    /// them out.
    ///
    /// - Parameters:
    ///   - primary: The brand color.
    ///   - text: The body text color.
    ///   - background: The page background color.
    ///   - radius: The medium corner radius.
    ///   - headingFont: The heading font stack.
    public init(
        primary: String? = nil,
        text: String? = nil,
        background: String? = nil,
        radius: String? = nil,
        headingFont: String? = nil
    ) {
        self.primary = primary
        self.text = text
        self.background = background
        self.radius = radius
        self.headingFont = headingFont
    }
}

/// Where a branded QR code gets its brand values.
///
/// This is the one seam between QR codes and the site's design. Today the tokens come from
/// `src/styles/global.css` (``GlobalCSSBrandTokenSource``). When `Source/DESIGN.md` becomes the
/// source of truth for design tokens (#2555), a source that reads it replaces this one and no QR
/// code changes.
public protocol QRBrandTokenSource: Sendable {
    /// Reads the site's current brand values.
    ///
    /// - Returns: The tokens found; missing values are `nil`.
    func brandTokens() -> QRBrandTokens
}

/// Reads brand values from the CSS custom properties in a site's `src/styles/global.css`.
public struct GlobalCSSBrandTokenSource: QRBrandTokenSource {
    /// The site's `Source/` directory.
    public let sourceDirectory: URL

    /// Makes a source for one site.
    ///
    /// - Parameter sourceDirectory: The site's `Source/` directory.
    public init(sourceDirectory: URL) {
        self.sourceDirectory = sourceDirectory
    }

    /// Reads `src/styles/global.css`. A missing or unreadable file gives empty tokens, which
    /// resolve to a plain black-on-white code.
    ///
    /// - Returns: The tokens found in the file.
    public func brandTokens() -> QRBrandTokens {
        let cssURL = sourceDirectory.appendingPathComponent("src/styles/global.css")
        let css = (try? String(contentsOf: cssURL, encoding: .utf8)) ?? ""
        return Self.tokens(fromCSSVariables: ContrastGate.parseCSSCustomProperties(from: css))
    }

    /// Maps the template's CSS custom property names to brand tokens. The first declaration of a
    /// name wins, so the light palette in the top-level `:root` is used, not the dark-scheme
    /// override (see `ContrastGate.parseCSSCustomProperties(from:)`).
    ///
    /// - Parameter variables: Custom properties by name, without the leading `--`.
    /// - Returns: The brand tokens.
    public static func tokens(fromCSSVariables variables: [String: String]) -> QRBrandTokens {
        QRBrandTokens(
            primary: variables["color-primary"],
            text: variables["color-text"],
            background: variables["color-background"],
            radius: variables["radius-md"],
            headingFont: variables["font-heading"])
    }
}

/// Finds the owner's logo in a site, for the center of a branded QR code.
public enum QRCodeLogoLocator {
    /// The logo file names checked, in order. `LogoAsset` installs the new-site wizard's logo as
    /// `public/logo.<ext>`.
    public static let candidateFileNames = ["logo.svg", "logo.png", "logo.jpg", "logo.jpeg", "logo.webp"]

    /// The site's logo file, if it has one.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - fileManager: The file manager to check with.
    /// - Returns: The first logo found under `public/`, or `nil`.
    public static func logoURL(sourceDirectory: URL, fileManager: FileManager = .default) -> URL? {
        let publicDirectory = sourceDirectory.appendingPathComponent(LogoAsset.assetDirectoryRelativePath)
        return candidateFileNames
            .map { publicDirectory.appendingPathComponent($0) }
            .first { fileManager.fileExists(atPath: $0.path) }
    }

    /// The MIME type for a logo file, for embedding it in an SVG as a data URL.
    ///
    /// - Parameter url: The logo file.
    /// - Returns: The MIME type, or `nil` for an extension the QR code cannot embed.
    public static func mimeType(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        default: return nil
        }
    }
}
