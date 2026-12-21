#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(CoreText)
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws a branded QR code with Core Graphics, for PNG and PDF export and for the scan check
/// (#2556). It draws the same ``QRCodeLayout`` as ``QRCodeSVGRenderer``, so every format matches.
public enum QRCodeRasterRenderer {
    /// Draws a layout into a bitmap.
    ///
    /// - Parameters:
    ///   - layout: The shapes to draw.
    ///   - style: The colors and font.
    ///   - logo: The logo image, or `nil`. It is drawn only when the layout has a logo area.
    ///   - pixelsPerModule: The size of one module in pixels. Fractions are allowed.
    /// - Returns: The image, or `nil` when a bitmap context cannot be made.
    public static func image(
        layout: QRCodeLayout,
        style: QRCodeStyle,
        logo: CGImage? = nil,
        pixelsPerModule: Double
    ) -> CGImage? {
        let width = max(Int((layout.width * pixelsPerModule).rounded()), 1)
        let height = max(Int((layout.height * pixelsPerModule).rounded()), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        draw(layout: layout, style: style, logo: logo, in: context,
             scale: CGFloat(width) / CGFloat(layout.width), height: CGFloat(height))
        return context.makeImage()
    }

    /// Encodes a layout as PNG.
    ///
    /// - Parameters:
    ///   - layout: The shapes to draw.
    ///   - style: The colors and font.
    ///   - logo: The logo image, or `nil`.
    ///   - pixelsPerModule: The size of one module in pixels.
    /// - Returns: The PNG file's bytes, or `nil` on failure.
    public static func pngData(
        layout: QRCodeLayout,
        style: QRCodeStyle,
        logo: CGImage? = nil,
        pixelsPerModule: Double
    ) -> Data? {
        guard let image = image(layout: layout, style: style, logo: logo, pixelsPerModule: pixelsPerModule) else {
            return nil
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Encodes a layout as a one-page vector PDF, for print.
    ///
    /// - Parameters:
    ///   - layout: The shapes to draw.
    ///   - style: The colors and font.
    ///   - logo: The logo image, or `nil`.
    ///   - pointsPerModule: The size of one module in PDF points (1/72 inch).
    /// - Returns: The PDF file's bytes, or `nil` on failure.
    public static func pdfData(
        layout: QRCodeLayout,
        style: QRCodeStyle,
        logo: CGImage? = nil,
        pointsPerModule: Double
    ) -> Data? {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: layout.width * pointsPerModule,
                              height: layout.height * pointsPerModule)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else { return nil }
        context.beginPDFPage(nil)
        draw(layout: layout, style: style, logo: logo, in: context,
             scale: CGFloat(pointsPerModule), height: mediaBox.height)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// Draws the layout with the top-left origin the layout uses.
    private static func draw(
        layout: QRCodeLayout,
        style: QRCodeStyle,
        logo: CGImage?,
        in context: CGContext,
        scale: CGFloat,
        height: CGFloat
    ) {
        let foreground = cgColor(hex: style.foreground) ?? CGColor(gray: 0, alpha: 1)
        let background = cgColor(hex: style.background) ?? CGColor(gray: 1, alpha: 1)
        func color(_ paint: QRCodeLayout.Paint) -> CGColor { paint == .foreground ? foreground : background }

        context.saveGState()
        // Flip to a top-left origin and scale to module units.
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: scale, y: -scale)
        context.setShouldAntialias(style.moduleShape != .square || style.roundedFinders)

        func fill(_ shape: QRCodeLayout.Shape) {
            switch shape {
            case let .rect(x, y, width, height, cornerRadius, paint):
                let rect = CGRect(x: x, y: y, width: width, height: height)
                context.setFillColor(color(paint))
                if cornerRadius > 0 {
                    let radius = min(CGFloat(cornerRadius), rect.width / 2, rect.height / 2)
                    context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                    context.fillPath()
                } else {
                    context.fill(rect)
                }
            case let .circle(centerX, centerY, radius, paint):
                context.setFillColor(color(paint))
                context.fillEllipse(in: CGRect(x: centerX - radius, y: centerY - radius,
                                               width: radius * 2, height: radius * 2))
            }
        }

        layout.shapes.forEach(fill)

        if let logo, let rect = layout.logoRect {
            context.setShouldAntialias(true)
            context.interpolationQuality = .high
            let target = aspectFit(CGSize(width: logo.width, height: logo.height),
                                   in: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
            // Images draw bottom-up; flip locally so the logo is upright.
            context.saveGState()
            context.translateBy(x: target.minX, y: target.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(logo, in: CGRect(origin: .zero, size: target.size))
            context.restoreGState()
        }
        // Alignment patterns inside the logo area go on top of the logo.
        context.setShouldAntialias(style.moduleShape != .square || style.roundedFinders)
        layout.overlayShapes.forEach(fill)

        if let line = layout.callToAction {
            context.setShouldAntialias(true)
            let font = ctFont(stack: style.callToActionFont, size: CGFloat(line.fontSize))
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): background,
            ]
            let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: attributes))
            let width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
            context.saveGState()
            // Text draws bottom-up too; flip it at the baseline.
            context.textMatrix = .identity
            context.translateBy(x: line.centerX - width / 2, y: line.baselineY)
            context.scaleBy(x: 1, y: -1)
            context.textPosition = .zero
            CTLineDraw(ctLine, context)
            context.restoreGState()
        }
        context.restoreGState()
    }

    /// A color from `#rrggbb`, in sRGB.
    static func cgColor(hex: String) -> CGColor? {
        guard let rgb = WCAGContrast.hexToRGB(hex) else { return nil }
        return CGColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255,
                       blue: CGFloat(rgb.b) / 255, alpha: 1)
    }

    /// The largest rect with `size`'s aspect ratio that fits inside `bounds`, centered.
    static func aspectFit(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                      width: fitted.width, height: fitted.height)
    }

    /// The first installed font in a CSS font stack, or the system font. Generic families such as
    /// `system-ui` and `sans-serif` map to the system font.
    static func ctFont(stack: String?, size: CGFloat) -> CTFont {
        let generic: Set<String> = ["system-ui", "sans-serif", "serif", "monospace", "ui-sans-serif",
                                    "ui-serif", "ui-monospace", "-apple-system", "blinkmacsystemfont", "cursive"]
        let families = (stack ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
            .filter { !$0.isEmpty && !generic.contains($0.lowercased()) }
        for family in families {
            let font = CTFontCreateWithName(family as CFString, size, nil)
            let resolved = CTFontCopyFamilyName(font) as String
            if resolved.caseInsensitiveCompare(family) == .orderedSame { return font }
        }
        return CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    }
}
#endif
