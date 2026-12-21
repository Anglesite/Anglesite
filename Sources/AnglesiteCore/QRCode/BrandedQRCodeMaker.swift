import Foundation
#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO
#endif

/// Why ``BrandedQRCodeMaker`` could not make a code.
public enum BrandedQRCodeError: Error, Equatable, Sendable {
    /// The site has never been published and has no domain, so there is no public URL to point
    /// at. A QR code to the preview would not open on anyone's phone.
    case notPublished
    /// The site URL or the route does not make a valid `http(s)` URL.
    case invalidURL
    /// This platform has no QR encoder yet.
    case encoderUnavailable
}

/// Puts the QR code pieces together for one site, so the app's sheet and the Shortcuts action
/// make the same code from the same saved entry (#2556).
public enum BrandedQRCodeMaker {
    /// The site's default QR style: its brand tokens, and its logo when it has one.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - tokenSource: Where to read brand values. Defaults to `global.css`; swap in a
    ///     `DESIGN.md` reader once #2555 lands.
    /// - Returns: The brand style.
    public static func brandStyle(
        sourceDirectory: URL,
        tokenSource: (any QRBrandTokenSource)? = nil
    ) -> QRCodeStyle {
        let source = tokenSource ?? GlobalCSSBrandTokenSource(sourceDirectory: sourceDirectory)
        let hasLogo = QRCodeLogoLocator.logoURL(sourceDirectory: sourceDirectory) != nil
        return QRBrandStyleResolver.style(for: source.brandTokens(), hasLogo: hasLogo)
    }

    /// The URL a saved entry's printed code holds: the page with its tags, or, for a code the
    /// owner can change later, its short link (see ``QRCodeShortLinks``).
    ///
    /// - Parameters:
    ///   - siteURL: The site's public URL, or `nil` when it has none.
    ///   - entry: The saved code.
    /// - Returns: The URL.
    /// - Throws: ``BrandedQRCodeError/notPublished`` or ``BrandedQRCodeError/invalidURL``.
    public static func targetURL(siteURL: String?, entry: QRCodesStore.Entry) throws -> URL {
        guard let siteURL, !siteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BrandedQRCodeError.notPublished
        }
        let made: URL?
        if let shortPath = entry.shortPath {
            made = QRCodeTarget.url(siteURL: siteURL, route: shortPath)
        } else {
            made = QRCodeTarget.url(siteURL: siteURL, route: entry.route, tags: entry.utm)
        }
        guard let url = made else {
            throw BrandedQRCodeError.invalidURL
        }
        return url
    }

    /// Makes the design for a saved entry.
    ///
    /// - Parameters:
    ///   - siteURL: The site's public URL, or `nil` when it has none.
    ///   - entry: The saved code.
    ///   - brand: The site's brand style (see ``brandStyle(sourceDirectory:tokenSource:)``).
    ///   - hasLogoImage: Whether a logo image is loaded to fill the logo area.
    ///   - encoder: The QR encoder; `nil` uses the platform default.
    /// - Returns: The design.
    /// - Throws: A ``BrandedQRCodeError`` or a ``QRCodeEncodingError``.
    public static func design(
        siteURL: String?,
        entry: QRCodesStore.Entry,
        brand: QRCodeStyle,
        hasLogoImage: Bool,
        encoder: (any QRCodeEncoding)? = nil
    ) throws -> QRCodeDesign {
        let url = try targetURL(siteURL: siteURL, entry: entry)
        guard let encoder = encoder ?? QRCodeEncoders.platformDefault else {
            throw BrandedQRCodeError.encoderUnavailable
        }
        return try QRCodeDesign.make(payload: url.absoluteString, style: entry.style(over: brand),
                                     hasLogoImage: hasLogoImage, encoder: encoder)
    }

    /// A short, file-name-safe name for exports, from the entry's name.
    ///
    /// - Parameter entry: The saved code.
    /// - Returns: For example `table-menu-qr`.
    public static func fileStem(for entry: QRCodesStore.Entry) -> String {
        let allowed = CharacterSet.alphanumerics
        let words = entry.name.lowercased()
            .components(separatedBy: allowed.inverted)
            .filter { !$0.isEmpty }
        return (words.isEmpty ? ["qr", "code"] : words + ["qr"]).joined(separator: "-")
    }
}

#if canImport(ImageIO) && canImport(CoreGraphics)
/// Loads a logo file as an image for PNG and PDF export.
public enum QRCodeLogoLoader {
    /// Decodes a bitmap logo (PNG, JPEG, WebP) with ImageIO.
    ///
    /// ImageIO cannot read SVG, so an SVG logo returns `nil` here; the app loads SVG logos
    /// through AppKit instead, and the SVG export embeds the file as it is.
    ///
    /// - Parameter url: The logo file.
    /// - Returns: The image, or `nil` when it cannot be decoded.
    public static func cgImage(contentsOf url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
#endif
