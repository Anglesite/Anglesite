import Foundation

/// The copies of a site's drawings as PNG pictures, for the places that take no SVG: link previews, the
/// Fediverse, and some feed readers.
///
/// The copy of `/images/stand.svg` is `/images/stand.svg.png`, so whoever needs it finds it by its name. It has
/// the site's colors in light mode. A browser has to make it, because only a browser knows the fonts, so this
/// says which copies a site needs, and the app makes them before each publish.
public enum DrawingCopies {
    /// A copy that has to be made.
    public struct Copy: Sendable, Equatable {
        /// Where the file goes, relative to the site's `Source/` directory.
        public let path: String
        /// The drawing, with the site's colors.
        public let svg: String
        /// The color behind it, which is the page's.
        public let background: String
        /// The size in pixels.
        public let size: CGSize

        /// Says what the picture was made from.
        var stamp: String {
            PinnedManifestFetch.sha256Hex(Data("\(Int(size.width))x\(Int(size.height)) \(background) \(svg)".utf8))
        }

        /// The file to write: the picture, with a note of what it was made from.
        ///
        /// - Parameter png: The picture as the browser drew it.
        /// - Returns: The file, or `nil` when `png` isn't a PNG.
        public func file(from png: Data) -> Data? {
            // The signature and the first chunk, which is always the picture's size.
            let start = 33
            guard png.starts(with: DrawingCopies.signature), png.count > start else { return nil }
            return png.prefix(start) + DrawingCopies.chunk(Data("tEXt\(DrawingCopies.keyword)\0\(stamp)".utf8)) + png.dropFirst(start)
        }
    }

    /// The folder in which ``SiteDrawing`` puts the drawings. A theme's own pictures are in one below it.
    private static let folder = "public/images"
    private static let ending = ".png"

    /// The copies that the site needs and doesn't have: a new or changed drawing, or a site with new colors.
    ///
    /// - Parameter siteDirectory: The site's `Source/` directory.
    public static func needed(siteDirectory: URL) -> [Copy] {
        let drawings = files(siteDirectory).filter { $0.lowercased().hasSuffix(".svg") }
        guard !drawings.isEmpty else { return [] }
        let css = try? String(contentsOf: siteDirectory.appendingPathComponent(DesignApplyService.globalCSSRelativePath), encoding: .utf8)
        let theme = css.map(DrawingTheme.init(css:)) ?? .standard
        return drawings.compactMap { name in
            let path = "\(folder)/\(name)"
            guard let bytes = try? Data(contentsOf: siteDirectory.appendingPathComponent(path)), let safe = try? SVGCleaner.clean(bytes) else { return nil }
            let drawing = SVGDrawing(safe.document)
            guard !drawing.parts.isEmpty else { return nil }
            let copy = Copy(
                path: path + ending, svg: drawing.canvas(theme: theme, isDark: false),
                background: theme.hex(.theme(.background), isDark: false) ?? "#ffffff", size: size(for: drawing.viewBox.size))
            // A file with this name that has no note is the owner's own.
            guard let old = try? Data(contentsOf: siteDirectory.appendingPathComponent(copy.path)) else { return copy }
            return stamp(of: old).map { $0 != copy.stamp } == true ? copy : nil
        }
    }

    /// The copies whose drawing is gone, relative to the site's `Source/` directory.
    ///
    /// - Parameter siteDirectory: The site's `Source/` directory.
    public static func unused(siteDirectory: URL) -> [String] {
        let names = files(siteDirectory), drawings = Set(names)
        return names.filter { $0.lowercased().hasSuffix(".svg" + ending) && !drawings.contains(String($0.dropLast(ending.count))) }
            .map { "\(folder)/\($0)" }
            .filter { (try? Data(contentsOf: siteDirectory.appendingPathComponent($0))).flatMap(stamp) != nil }
    }

    /// The picture to give to a service that takes no SVG.
    ///
    /// - Parameters:
    ///   - assetPath: A picture's address on the site.
    ///   - siteDirectory: The site's `Source/` directory.
    /// - Returns: The address of the drawing's copy, and `assetPath` itself for every other picture, or when
    ///   there is no copy.
    public static func picture(for assetPath: String, siteDirectory: URL) -> String {
        guard assetPath.lowercased().hasSuffix(".svg"),
              let file = WYSIWYGAssetLocator.sourceRelativePath(src: assetPath, siteDirectory: siteDirectory),
              FileManager.default.fileExists(atPath: siteDirectory.appendingPathComponent(file + ending).path) else { return assetPath }
        return assetPath + ending
    }

    /// Whether a picture is the copy of a drawing next to it, which the owner doesn't need to see in a list.
    static func isCopy(_ file: URL) -> Bool {
        file.lastPathComponent.lowercased().hasSuffix(".svg" + ending)
            && FileManager.default.fileExists(atPath: file.deletingPathExtension().path)
    }

    private static func files(_ siteDirectory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: siteDirectory.appendingPathComponent(folder).path)) ?? []).sorted()
    }

    /// Large enough for a large link preview (1200 by 630), when the drawing isn't very long or very high.
    static func size(for drawing: CGSize) -> CGSize {
        let scale = min(max(1600 / drawing.width, 840 / drawing.height), 2400 / max(drawing.width, drawing.height))
        return CGSize(width: max((drawing.width * scale).rounded(), 1), height: max((drawing.height * scale).rounded(), 1))
    }

    // MARK: - The note in the file

    fileprivate static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    fileprivate static let keyword = "Anglesite drawing"

    /// The note that ``Copy/file(from:)`` wrote, and `nil` for another file.
    static func stamp(of png: Data) -> String? {
        guard png.starts(with: signature), let note = png.prefix(300).range(of: Data("tEXt\(keyword)\0".utf8)) else { return nil }
        let text = png[note.upperBound...].prefix(64)
        return text.count == 64 ? String(decoding: text, as: UTF8.self) : nil
    }

    /// A PNG chunk: its length, its type and content, and their checksum.
    static func chunk(_ content: Data) -> Data {
        func bytes(_ number: UInt32) -> Data { withUnsafeBytes(of: number.bigEndian) { Data($0) } }
        let checksum = content.reduce(UInt32.max) { sum, byte in
            (0..<8).reduce(sum ^ UInt32(byte)) { sum, _ in sum & 1 == 1 ? (sum >> 1) ^ 0xEDB8_8320 : sum >> 1 }
        }
        return bytes(UInt32(content.count - 4)) + content + bytes(~checksum)
    }
}
