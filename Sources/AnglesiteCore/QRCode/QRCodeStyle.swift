import Foundation

/// How a branded QR code looks (#2556): colors, module shape, logo and call to action.
public struct QRCodeStyle: Sendable, Equatable, Codable {
    /// The shape of each dark data module.
    public enum ModuleShape: String, Sendable, Codable, CaseIterable {
        /// Plain squares that touch, the classic look and the most reliable to scan.
        case square
        /// Squares with rounded corners.
        case rounded
        /// Round dots.
        case dots
    }

    /// The color of the dark modules, as `#rrggbb`.
    public var foreground: String
    /// The color of the light modules and the quiet zone, as `#rrggbb`.
    public var background: String
    /// The shape of the data modules.
    public var moduleShape: ModuleShape
    /// Whether the three finder patterns have rounded corners.
    public var roundedFinders: Bool
    /// Whether the site's logo goes in the center of the code.
    public var showsLogo: Bool
    /// The side of the logo area as a share of the symbol's side. The area it covers is the
    /// square of this value.
    public var logoSideFraction: Double
    /// Short text under the code, for example "Scan for the menu". `nil` or empty for no frame.
    public var callToAction: String?
    /// The font stack for the call to action, as a CSS `font-family` value.
    public var callToActionFont: String?
    /// The light margin around the symbol, in modules. Readers need at least 4.
    public var quietZone: Int

    /// The default logo size: a quarter of the symbol's side, which covers about 6% of its area.
    public static let defaultLogoSideFraction = 0.25
    /// The largest logo side allowed by the layout and by lint. Its area (about 9%) stays well
    /// inside what error correction level H can recover.
    public static let maximumLogoSideFraction = 0.30
    /// The quiet zone the QR code specification asks for.
    public static let standardQuietZone = 4

    /// Makes a style.
    ///
    /// - Parameters:
    ///   - foreground: The dark module color, as hex.
    ///   - background: The light module color, as hex.
    ///   - moduleShape: The data module shape.
    ///   - roundedFinders: Whether finder patterns have rounded corners.
    ///   - showsLogo: Whether to put the site's logo in the center.
    ///   - logoSideFraction: The logo area's side as a share of the symbol's side.
    ///   - callToAction: Text under the code, or `nil`.
    ///   - callToActionFont: The CSS font stack for that text.
    ///   - quietZone: The margin around the symbol, in modules.
    public init(
        foreground: String = "#000000",
        background: String = "#ffffff",
        moduleShape: ModuleShape = .square,
        roundedFinders: Bool = false,
        showsLogo: Bool = false,
        logoSideFraction: Double = QRCodeStyle.defaultLogoSideFraction,
        callToAction: String? = nil,
        callToActionFont: String? = nil,
        quietZone: Int = QRCodeStyle.standardQuietZone
    ) {
        self.foreground = foreground
        self.background = background
        self.moduleShape = moduleShape
        self.roundedFinders = roundedFinders
        self.showsLogo = showsLogo
        self.logoSideFraction = logoSideFraction
        self.callToAction = callToAction
        self.callToActionFont = callToActionFont
        self.quietZone = quietZone
    }

    /// The error correction this style needs. A logo covers modules, so it needs level H.
    /// Rounded modules and dots leave less dark area for the camera, so they get level Q. Plain
    /// squares use level M, the same as device pairing.
    public var errorCorrection: QRErrorCorrection {
        if showsLogo { return .high }
        return moduleShape == .square ? .medium : .quartile
    }

    /// The call to action with surrounding white space removed, or `nil` when there is none.
    public var trimmedCallToAction: String? {
        let trimmed = callToAction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Turns a site's brand tokens into a QR code style that still scans (#2556).
public enum QRBrandStyleResolver {
    /// The contrast the dark modules need against the background: the WCAG AA text ratio.
    public static let minimumContrast = 4.5

    /// Makes the default style for a site.
    ///
    /// The background is the site's background when it is light, and white otherwise, because
    /// many readers cannot read light modules on a dark background. The modules use the brand
    /// color when it is darker than the background with enough contrast, then the text color,
    /// then black. A corner radius above zero gives rounded modules and finders.
    ///
    /// - Parameters:
    ///   - tokens: The site's brand values.
    ///   - hasLogo: Whether the site has a logo to put in the center.
    /// - Returns: A style that passes ``QRCodeLint``'s color checks.
    public static func style(for tokens: QRBrandTokens, hasLogo: Bool) -> QRCodeStyle {
        let background = normalizedHex(tokens.background).flatMap { isLight($0) ? $0 : nil } ?? "#ffffff"
        let foreground = [tokens.primary, tokens.text]
            .compactMap(normalizedHex)
            .first { isReadable(foreground: $0, on: background) } ?? "#000000"
        let rounded = radiusIsAboveZero(tokens.radius)
        return QRCodeStyle(
            foreground: foreground,
            background: background,
            moduleShape: rounded ? .rounded : .square,
            roundedFinders: rounded,
            showsLogo: hasLogo,
            callToActionFont: usableFontStack(tokens.headingFont))
    }

    /// A font stack that works outside the site's CSS, or `nil`. A value that refers to another
    /// custom property (`var(--font-body)`) means nothing in a standalone SVG, so it is dropped
    /// and the system font is used instead.
    ///
    /// - Parameter value: A CSS `font-family` value.
    /// - Returns: The value, or `nil` when it is empty or uses `var()`.
    public static func usableFontStack(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.contains("var(") ? nil : trimmed
    }

    /// Whether `foreground` modules on `background` read as dark on light with enough contrast.
    ///
    /// - Parameters:
    ///   - foreground: The module color, as hex.
    ///   - background: The background color, as hex.
    /// - Returns: `false` for unparseable colors.
    public static func isReadable(foreground: String, on background: String) -> Bool {
        guard let fg = WCAGContrast.hexToRGB(foreground), let bg = WCAGContrast.hexToRGB(background) else {
            return false
        }
        return WCAGContrast.relativeLuminance(fg) < WCAGContrast.relativeLuminance(bg)
            && WCAGContrast.contrastRatio(foreground, background) >= minimumContrast
    }

    /// Whether a color is light: black text on it has more contrast than white text.
    ///
    /// - Parameter hex: The color, as hex.
    /// - Returns: `false` for an unparseable color.
    public static func isLight(_ hex: String) -> Bool {
        WCAGContrast.contrastRatio(hex, "#000000") > WCAGContrast.contrastRatio(hex, "#ffffff")
    }

    /// A color in the `#rrggbb` lower-case form, or `nil` when it is not a hex color. Tokens in
    /// other forms (`oklch(…)`, `rgb(…)`, `var(…)`) are left to the fallbacks.
    ///
    /// - Parameter value: A CSS color value.
    /// - Returns: The normalized hex color.
    public static func normalizedHex(_ value: String?) -> String? {
        guard let value, let rgb = WCAGContrast.hexToRGB(value.trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        return String(format: "#%02x%02x%02x", rgb.r, rgb.g, rgb.b)
    }

    /// Whether a CSS length is above zero, for example `0.5rem` or `8px`.
    ///
    /// - Parameter value: A CSS length.
    /// - Returns: `false` for `nil`, zero, or a value that does not start with a number.
    public static func radiusIsAboveZero(_ value: String?) -> Bool {
        guard let value else { return false }
        let number = value.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber || $0 == "." }
        return (Double(number) ?? 0) > 0
    }
}

/// A reason a branded QR code may not scan, found before any rendering (#2556).
public enum QRCodeProblem: Sendable, Equatable {
    /// A color is not a hex color, so its contrast cannot be checked.
    case unreadableColor(String)
    /// The modules are lighter than the background. Many readers cannot read inverted codes.
    case invertedColors
    /// The modules do not have enough contrast with the background.
    case lowContrast(ratio: Double)
    /// The light margin around the code is under 4 modules.
    case quietZoneTooSmall(modules: Int)
    /// The requested logo is larger than the layout allows (`QRCodeStyle.maximumLogoSideFraction`
    /// of the side). The layout draws it at that cap, so the code still scans, but not at the
    /// size asked for.
    case logoTooLarge(sideFraction: Double)
}

/// Checks a style against the rules a QR code needs to scan: dark on light, enough contrast, a
/// 4-module quiet zone, and a logo no larger than the layout draws.
public enum QRCodeLint {
    /// Lists the problems with a style, most serious first.
    ///
    /// - Parameter style: The style to check.
    /// - Returns: An empty array when the style is safe to export.
    public static func problems(for style: QRCodeStyle) -> [QRCodeProblem] {
        var problems: [QRCodeProblem] = []
        for color in [style.foreground, style.background] where WCAGContrast.hexToRGB(color) == nil {
            problems.append(.unreadableColor(color))
        }
        if problems.isEmpty,
           let fg = WCAGContrast.hexToRGB(style.foreground),
           let bg = WCAGContrast.hexToRGB(style.background) {
            if WCAGContrast.relativeLuminance(fg) >= WCAGContrast.relativeLuminance(bg) {
                problems.append(.invertedColors)
            } else {
                let ratio = WCAGContrast.contrastRatio(style.foreground, style.background)
                if ratio < QRBrandStyleResolver.minimumContrast {
                    problems.append(.lowContrast(ratio: ratio))
                }
            }
        }
        if style.quietZone < QRCodeStyle.standardQuietZone {
            problems.append(.quietZoneTooSmall(modules: style.quietZone))
        }
        // The same cap `QRCodeLayout.logoHole(symbolSize:sideFraction:)` applies, so lint warns
        // exactly when the drawn logo would be smaller than the one asked for.
        if style.showsLogo && style.logoSideFraction > QRCodeStyle.maximumLogoSideFraction {
            problems.append(.logoTooLarge(sideFraction: style.logoSideFraction))
        }
        return problems
    }
}
