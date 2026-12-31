import Foundation

/// What can be measured in a logo without a model: its colors, and whether its forms are round or
/// straight, thin or heavy.
public struct LogoLook: Sendable, Equatable {
    /// Whether the forms of a logo, or of a theme, are round or straight.
    public enum Shape: String, Sendable, Codable { case round, straight, mixed }
    /// How much ink the forms have.
    public enum Weight: String, Sendable, Codable { case thin, heavy }
    /// The kind of colors.
    public enum Palette: String, Sendable, Codable, CaseIterable { case bright, neon, pastel, earth, deep, mono }

    /// Up to four colors as `#rrggbb`, the strongest first. Never empty.
    public let colors: [String]
    /// The shape of the forms.
    public let shape: Shape
    /// The weight of the forms.
    public let weight: Weight
    /// The kinds of colors that the logo has.
    public let palettes: Set<Palette>

    /// Creates a look, for tests and previews.
    public init(colors: [String], shape: Shape, weight: Weight, palettes: Set<Palette>) {
        self.colors = colors
        self.shape = shape
        self.weight = weight
        self.palettes = palettes
    }

    /// Measures a picture.
    ///
    /// - Parameters:
    ///   - rgba: The pixels, four bytes each, not premultiplied, from the top left.
    ///   - width: The width in pixels.
    ///   - height: The height in pixels.
    /// - Returns: `nil` for an empty picture, or for one that is smaller than 3 by 3.
    public static func measure(rgba: [UInt8], width: Int, height: Int) -> LogoLook? {
        guard width >= 3, height >= 3, rgba.count == width * height * 4 else { return nil }
        let picture = Picture(rgba: rgba, width: width, height: height)
        let (colors, lightness) = picture.colors()
        guard !colors.isEmpty else { return nil }
        let forms = picture.forms()

        let hues = colors.map(HSL.init).filter { $0.chroma > 0.12 }
        var palettes = Set<Palette>()
        if hues.count > 1, hues.contains(where: { $0.saturation > 0.6 && (0.35...0.72).contains($0.lightness) }) {
            palettes.insert(.bright)
        }
        if let ground = picture.ground, WCAGContrast.relativeLuminance(ground) < 0.06, lightness > 0.2,
           let first = colors.first, WCAGContrast.relativeLuminance(first) > 0.25 {
            palettes.insert(.neon)
        }
        if hues.isEmpty || hues.count == 1 { palettes.insert(.mono) }
        if !hues.isEmpty {
            if hues.allSatisfy({ $0.lightness > 0.72 }) { palettes.insert(.pastel) }
            if hues.allSatisfy({ ($0.hue < 60 || $0.hue > 340) && $0.lightness < 0.62 }) { palettes.insert(.earth) }
            if hues.contains(where: { $0.lightness < 0.33 }) { palettes.insert(.deep) }
        }
        return LogoLook(colors: colors.map(\.hex), shape: forms.shape, weight: forms.weight, palettes: palettes)
    }
}

/// Hue 0 to 360; the others 0 to 1.
private struct HSL {
    let hue, saturation, lightness, chroma: Double

    init(_ color: RGBColor) {
        let r = Double(color.r) / 255, g = Double(color.g) / 255, b = Double(color.b) / 255
        let high = max(r, g, b), low = min(r, g, b)
        chroma = high - low
        lightness = (high + low) / 2
        saturation = chroma == 0 ? 0 : chroma / (1 - abs(2 * lightness - 1))
        if chroma == 0 {
            hue = 0
        } else if high == r {
            hue = ((g - b) / chroma + (g < b ? 6 : 0)) * 60
        } else {
            hue = (high == g ? (b - r) / chroma + 2 : (r - g) / chroma + 4) * 60
        }
    }
}

private struct Picture {
    let rgba: [UInt8]
    let width: Int
    let height: Int
    /// The one color behind the logo, when all four corners have it.
    let ground: RGBColor?

    init(rgba: [UInt8], width: Int, height: Int) {
        self.rgba = rgba
        self.width = width
        self.height = height
        let corners = [0, width - 1, (height - 1) * width, height * width - 1].map { Self.pixel(rgba, $0) }
        let first = corners[0].color
        ground = corners.allSatisfy { $0.alpha > 200 && Self.distance($0.color, first) < 40 } ? first : nil
    }

    private static func pixel(_ rgba: [UInt8], _ index: Int) -> (color: RGBColor, alpha: UInt8) {
        let start = index * 4
        return (RGBColor(r: Int(rgba[start]), g: Int(rgba[start + 1]), b: Int(rgba[start + 2])), rgba[start + 3])
    }

    private static func distance(_ a: RGBColor, _ b: RGBColor) -> Int {
        abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b)
    }

    /// The color of a pixel that belongs to the logo, and `nil` for the ground and for clear pixels.
    private func ink(_ index: Int) -> RGBColor? {
        let pixel = Self.pixel(rgba, index)
        guard pixel.alpha >= 128 else { return nil }
        if let ground, Self.distance(pixel.color, ground) < 60 { return nil }
        return pixel.color
    }

    private struct Bin {
        var count = 0, r = 0, g = 0, b = 0
        var isGray = false
        var color: RGBColor { RGBColor(r: r / count, g: g / count, b: b / count) }
    }

    /// The strongest colors, and the average luminance of the logo.
    func colors() -> (colors: [RGBColor], lightness: Double) {
        var bins: [Int: Bin] = [:]
        var count = 0
        var light = 0.0
        for index in 0..<(width * height) {
            guard let color = ink(index) else { continue }
            count += 1
            light += WCAGContrast.relativeLuminance(color)
            let hsl = HSL(color), isGray = hsl.chroma < 0.1
            let key = isGray ? 1000 + Int(hsl.lightness * 4) : Int(hsl.hue / 18) * 4 + Int(hsl.lightness * 3)
            var bin = bins[key] ?? Bin()
            bin.count += 1
            bin.r += color.r
            bin.g += color.g
            bin.b += color.b
            bin.isGray = isGray
            bins[key] = bin
        }
        guard count > 0 else { return (ground.map { [$0] } ?? [], 0) }

        var candidates: [(color: RGBColor, weight: Double, isGray: Bool, key: Int)] = bins.map { key, bin in
            let share = Double(bin.count) / Double(count)
            return (bin.color, share * (bin.isGray ? 0.05 : 0.25 + HSL(bin.color).chroma), bin.isGray, key)
        }
        if let ground, HSL(ground).chroma > 0.12 {
            candidates.append((ground, 0.5 * (0.25 + HSL(ground).chroma), false, -1))
        }
        // The key decides between equal weights, because a dictionary has no fixed order.
        candidates.sort { $0.weight != $1.weight ? $0.weight > $1.weight : $0.key < $1.key }
        var chosen: [(color: RGBColor, isGray: Bool)] = []
        for candidate in candidates where candidate.weight >= 0.004 && chosen.count < 4 {
            let isNew = chosen.allSatisfy { other in
                if candidate.isGray || other.isGray {
                    return candidate.isGray != other.isGray && Self.distance(candidate.color, other.color) > 110
                }
                let turn = abs(HSL(candidate.color).hue - HSL(other.color).hue)
                return min(turn, 360 - turn) > 28
            }
            if isNew { chosen.append((candidate.color, candidate.isGray)) }
        }
        return (chosen.map(\.color), light / Double(count))
    }

    /// Counts the edges that go straight up or across, and the ink in the box around the logo.
    func forms() -> (shape: LogoLook.Shape, weight: LogoLook.Weight) {
        let isInk = (0..<(width * height)).map { ink($0) != nil }
        var count = 0, edges = 0, straight = 0
        var left = width, right = 0, top = height, bottom = 0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                if isInk[y * width + x] {
                    count += 1
                    left = min(left, x)
                    right = max(right, x)
                    top = min(top, y)
                    bottom = max(bottom, y)
                }
                func at(_ dx: Int, _ dy: Int) -> Int { isInk[(y + dy) * width + x + dx] ? 1 : 0 }
                let across = at(1, -1) + 2 * at(1, 0) + at(1, 1) - at(-1, -1) - 2 * at(-1, 0) - at(-1, 1)
                let down = at(-1, 1) + 2 * at(0, 1) + at(1, 1) - at(-1, -1) - 2 * at(0, -1) - at(1, -1)
                guard abs(across) + abs(down) > 2 else { continue }
                edges += 1
                if across == 0 || down == 0 { straight += 1 }
            }
        }
        guard count > 0, edges > 0 else { return (.mixed, .heavy) }
        let share = Double(straight) / Double(edges)
        let fill = Double(count) / Double((right - left + 1) * (bottom - top + 1))
        return (share > 0.72 ? .straight : share < 0.52 ? .round : .mixed, fill > 0.36 ? .heavy : .thin)
    }
}

extension LogoLook {
    /// The logo's strongest colors, for a theme's links and accents.
    public var themeColors: ThemeColors { ThemeColors(main: colors.first, accent: colors.dropFirst().first) }
}

// Gated on canImport: ImageIO and CoreGraphics exist only on Apple platforms (cross-platform port
// design §5).
#if canImport(ImageIO)
import CoreGraphics
import ImageIO

extension LogoLook {
    /// The longest side of the picture that is measured. More pixels don't change the answer.
    private static let measuredSide = 240

    /// Measures a picture file on this Mac.
    ///
    /// - Returns: `nil` for a file that ImageIO can't read, such as an SVG. Draw that one first, and
    ///   use ``measure(_:)``.
    public static func measure(contentsOf url: URL) -> LogoLook? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: measuredSide,
        ] as [CFString: Any]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return measure(image)
    }

    /// Measures a picture.
    public static func measure(_ image: CGImage) -> LogoLook? {
        let scale = min(1, Double(measuredSide) / Double(max(image.width, image.height, 1)))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        // Core Graphics draws premultiplied colors only.
        for start in stride(from: 0, to: pixels.count, by: 4) where pixels[start + 3] > 0 && pixels[start + 3] < 255 {
            for channel in start..<(start + 3) {
                pixels[channel] = UInt8(min(255, Int(pixels[channel]) * 255 / Int(pixels[start + 3])))
            }
        }
        return measure(rgba: pixels, width: width, height: height)
    }
}
#endif
