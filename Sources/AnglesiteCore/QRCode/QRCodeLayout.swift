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
    /// The shapes drawn before the logo, in drawing order.
    public let shapes: [Shape]
    /// Where the logo image goes, or `nil` for no logo.
    public let logoRect: Rect?
    /// The shapes drawn after the logo: alignment patterns that fall inside the logo area. They
    /// are function patterns, not data, so error correction cannot recover them if the logo
    /// covers them; drawing them on top keeps a tilted or curved code readable.
    public let overlayShapes: [Shape]
    /// The call to action, or `nil` for none.
    public let callToAction: TextLine?
    /// The symbol's size in modules, without the quiet zone.
    public let symbolSize: Int

    /// The width of the frame's border, when there is a call to action.
    public static let frameBorder = 1.0
    /// The height of the band under the code that holds the call to action.
    public static let callToActionBand = 5.0

    /// The rows and columns from each edge that the logo area never covers: the finder patterns
    /// (0–6), their separators (7) and the format information (8). The timing patterns (row and
    /// column 6) and the version information blocks are inside this margin too.
    public static let reservedEdgeModules = 9

    /// The rows and columns of the symbol the logo area covers, the same range in both
    /// directions.
    ///
    /// The side is `sideFraction` of the symbol (capped at `QRCodeStyle.maximumLogoSideFraction`),
    /// rounded up and then adjusted so the margins on both sides are equal. It is then shrunk if
    /// needed so it stays clear of ``QRCodeLayout/reservedEdgeModules`` on every edge. Lint uses the same cap,
    /// so the size it checks is the size that is drawn.
    ///
    /// - Parameters:
    ///   - symbolSize: The symbol's size in modules.
    ///   - sideFraction: The requested logo side as a share of the symbol's side.
    /// - Returns: The covered range, or `nil` when no logo area fits.
    public static func logoHole(symbolSize: Int, sideFraction: Double) -> Range<Int>? {
        let n = symbolSize
        let fraction = min(max(sideFraction, 0), QRCodeStyle.maximumLogoSideFraction)
        var side = Int((Double(n) * fraction).rounded(.up))
        if (n - side) % 2 != 0 { side += 1 }
        side = min(side, n - 2 * reservedEdgeModules)
        if (n - side) % 2 != 0 { side -= 1 }
        guard side > 0 else { return nil }
        let start = (n - side) / 2
        return start..<(start + side)
    }

    /// Lays out a matrix in a style.
    ///
    /// The quiet zone always stays the background color; the frame and its call to action sit
    /// outside it. The modules under the logo are left out; the logo area is centered and stays
    /// clear of the finder, separator, timing and format modules (see ``QRCodeLayout/logoHole(symbolSize:sideFraction:)``).
    /// Finder and alignment patterns are drawn as whole shapes, and an alignment pattern inside
    /// the logo area is drawn on top of the logo.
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

        var hole: Range<Int>?
        var logoRect: Rect?
        if style.showsLogo && hasLogoImage, let range = logoHole(symbolSize: n, sideFraction: style.logoSideFraction) {
            hole = range
            let inset = 0.5
            let side = Double(range.count)
            logoRect = Rect(x: originX + Double(range.lowerBound) + inset, y: originY + Double(range.lowerBound) + inset,
                            width: side - 2 * inset, height: side - 2 * inset)
        }

        let alignments = matrix.alignmentCenters
        func isAlignmentModule(_ x: Int, _ y: Int) -> Bool {
            alignments.contains { abs(x - $0.x) <= 2 && abs(y - $0.y) <= 2 }
        }

        for y in 0..<n {
            for x in 0..<n where matrix[x, y] && !matrix.isFinderModule(x: x, y: y) && !isAlignmentModule(x, y) {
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
        var overlayShapes: [Shape] = []
        for center in alignments {
            let ax = originX + Double(center.x)
            let ay = originY + Double(center.y)
            let r = style.roundedFinders
            let pattern: [Shape] = [
                .rect(x: ax - 2, y: ay - 2, width: 5, height: 5, cornerRadius: r ? 1.4 : 0, paint: .foreground),
                .rect(x: ax - 1, y: ay - 1, width: 3, height: 3, cornerRadius: r ? 0.8 : 0, paint: .background),
                .rect(x: ax, y: ay, width: 1, height: 1, cornerRadius: r ? 0.3 : 0, paint: .foreground),
            ]
            let overlapsHole = hole.map { range in
                range.overlaps((center.x - 2)..<(center.x + 3)) && range.overlaps((center.y - 2)..<(center.y + 3))
            } ?? false
            if overlapsHole {
                overlayShapes += pattern
            } else {
                shapes += pattern
            }
        }

        let line = callToAction.map { text in
            let bandHeight = callToActionBand - border
            let fitting = (width - 2 * border - 2) / (Double(max(text.count, 1)) * 0.56)
            return TextLine(text: text, centerX: width / 2,
                            baselineY: border + codeSide + bandHeight * 0.62,
                            fontSize: min(bandHeight * 0.55, fitting))
        }
        return QRCodeLayout(width: width, height: height, shapes: shapes, logoRect: logoRect,
                            overlayShapes: overlayShapes, callToAction: line, symbolSize: n)
    }
}
