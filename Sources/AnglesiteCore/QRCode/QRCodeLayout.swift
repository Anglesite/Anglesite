import Foundation

/// The shapes that draw one branded QR code, in module units (#2556).
///
/// The SVG renderer and the PDF/PNG renderer both draw this same list, in order, so every export
/// format shows the same code. Coordinates start at the top left of the whole image (frame
/// included); one unit is one module.
public struct QRCodeLayout: Sendable, Equatable {
    /// Which style color fills a shape.
    public enum Paint: Sendable, Equatable {
        /// The dark module color.
        case foreground
        /// The light background color.
        case background
    }

    /// One filled shape.
    public enum Shape: Sendable, Equatable {
        /// A rectangle, with rounded corners when `cornerRadius` is above zero.
        case rect(x: Double, y: Double, width: Double, height: Double, cornerRadius: Double, paint: Paint)
        /// A circle.
        case circle(centerX: Double, centerY: Double, radius: Double, paint: Paint)
    }

    /// A rectangle in module units.
    public struct Rect: Sendable, Equatable {
        /// The left edge.
        public var x: Double
        /// The top edge.
        public var y: Double
        /// The width.
        public var width: Double
        /// The height.
        public var height: Double
    }

    /// The call to action text, centered under the code.
    public struct TextLine: Sendable, Equatable {
        /// The text.
        public var text: String
        /// The horizontal center of the text.
        public var centerX: Double
        /// The baseline of the text.
        public var baselineY: Double
        /// The font size, in module units.
        public var fontSize: Double
    }

    /// The width of the whole image.
    public let width: Double
    /// The height of the whole image.
    public let height: Double
    /// The shapes, in drawing order.
    public let shapes: [Shape]
    /// Where the logo image goes, or `nil` for no logo.
    public let logoRect: Rect?
    /// The call to action, or `nil` for none.
    public let callToAction: TextLine?
    /// The symbol's size in modules, without the quiet zone.
    public let symbolSize: Int

    /// The width of the frame's border, when there is a call to action.
    public static let frameBorder = 1.0
    /// The height of the band under the code that holds the call to action.
    public static let callToActionBand = 5.0

    /// Lays out a matrix in a style.
    ///
    /// The quiet zone always stays the background color; the frame and its call to action sit
    /// outside it. The modules under the logo are left out, and the logo area is centered so it
    /// never reaches a finder pattern.
    ///
    /// - Parameters:
    ///   - matrix: The encoded symbol.
    ///   - style: The look to draw it in.
    ///   - hasLogoImage: Whether a logo image is available. With no image, no modules are left
    ///     out even when the style asks for a logo, so the code never has an empty hole.
    /// - Returns: The layout.
    public static func make(matrix: QRCodeMatrix, style: QRCodeStyle, hasLogoImage: Bool) -> QRCodeLayout {
        let n = matrix.size
        let quiet = Double(max(style.quietZone, 0))
        let codeSide = Double(n) + 2 * quiet
        let callToAction = style.trimmedCallToAction
        let framed = callToAction != nil
        let border = framed ? frameBorder : 0
        let width = codeSide + 2 * border
        let height = codeSide + 2 * border + (framed ? callToActionBand - border : 0)
        let rounded = style.roundedFinders || style.moduleShape != .square

        var shapes: [Shape] = []
        if framed {
            shapes.append(.rect(x: 0, y: 0, width: width, height: height,
                                cornerRadius: rounded ? 2 : 0, paint: .foreground))
            shapes.append(.rect(x: border, y: border, width: codeSide, height: codeSide,
                                cornerRadius: rounded ? 1.5 : 0, paint: .background))
        } else {
            shapes.append(.rect(x: 0, y: 0, width: width, height: height, cornerRadius: 0, paint: .background))
        }

        let originX = border + quiet
        let originY = border + quiet

        // The logo hole, in symbol modules: centered, an odd or even side to match the symbol so
        // the margins on both sides are equal.
        var hole: Range<Int>?
        var logoRect: Rect?
        if style.showsLogo && hasLogoImage {
            let fraction = min(max(style.logoSideFraction, 0), QRCodeStyle.maximumLogoSideFraction)
            var side = Int((Double(n) * fraction).rounded(.up))
            if (n - side) % 2 != 0 { side += 1 }
            if side > 0 && side < n {
                let start = (n - side) / 2
                hole = start..<(start + side)
                let inset = 0.5
                logoRect = Rect(x: originX + Double(start) + inset, y: originY + Double(start) + inset,
                                width: Double(side) - 2 * inset, height: Double(side) - 2 * inset)
            }
        }

        for y in 0..<n {
            for x in 0..<n where matrix[x, y] && !matrix.isFinderModule(x: x, y: y) {
                if let hole, hole.contains(x), hole.contains(y) { continue }
                let left = originX + Double(x)
                let top = originY + Double(y)
                switch style.moduleShape {
                case .square:
                    shapes.append(.rect(x: left, y: top, width: 1, height: 1, cornerRadius: 0, paint: .foreground))
                case .rounded:
                    shapes.append(.rect(x: left, y: top, width: 1, height: 1, cornerRadius: 0.3, paint: .foreground))
                case .dots:
                    shapes.append(.circle(centerX: left + 0.5, centerY: top + 0.5, radius: 0.45, paint: .foreground))
                }
            }
        }

        for finder in matrix.finderOrigins {
            let fx = originX + Double(finder.x)
            let fy = originY + Double(finder.y)
            let r = style.roundedFinders
            shapes.append(.rect(x: fx, y: fy, width: 7, height: 7, cornerRadius: r ? 2 : 0, paint: .foreground))
            shapes.append(.rect(x: fx + 1, y: fy + 1, width: 5, height: 5, cornerRadius: r ? 1.4 : 0, paint: .background))
            shapes.append(.rect(x: fx + 2, y: fy + 2, width: 3, height: 3, cornerRadius: r ? 0.9 : 0, paint: .foreground))
        }

        // Shrink a long call to action so it fits inside the frame. 0.56 em is a typical average
        // glyph width; the renderers also center the text, so a small error stays inside the band.
        let line = callToAction.map { text in
            let bandHeight = callToActionBand - border
            let fitting = (width - 2 * border - 2) / (Double(max(text.count, 1)) * 0.56)
            return TextLine(text: text, centerX: width / 2,
                            baselineY: border + codeSide + bandHeight * 0.62,
                            fontSize: min(bandHeight * 0.55, fitting))
        }
        return QRCodeLayout(width: width, height: height, shapes: shapes, logoRect: logoRect,
                            callToAction: line, symbolSize: n)
    }
}
