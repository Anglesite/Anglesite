import Foundation

/// An SVG file that came into the site, and the block that shows it on a page.
///
/// The file goes in as a drawing and not as a pixel copy, so it stays sharp and can be changed later.
/// ``SVGCleaner`` makes it safe first.
public struct SiteDrawing: Sendable, Equatable {
    /// The component of the template's Drawing block.
    public static let componentName = "Drawing"

    /// The file's address on the site, such as `/images/wysiwyg-1a2b3c4d.svg`.
    public let assetPath: String
    /// What the file says that it shows, and empty when it says nothing.
    public let description: String
    /// What was taken out of the file because it isn't safe in a website.
    public let removed: [SVGCleaner.Removal]

    /// Whether a file of the site is a drawing, by its address.
    ///
    /// - Parameter assetPath: The address on the site.
    public static func isDrawing(_ assetPath: String) -> Bool { assetPath.lowercased().hasSuffix(".svg") }

    /// Writes an SVG file into the site's `public/images/`.
    ///
    /// - Parameters:
    ///   - bytes: The file.
    ///   - siteDirectory: The site's `Source/` directory.
    ///   - fileManager: Makes the directory.
    /// - Returns: The drawing, or `nil` when the bytes aren't an SVG file that can be read.
    /// - Throws: The error of a file that can't be written.
    public static func add(_ bytes: Data, siteDirectory: URL, fileManager: FileManager = .default) throws -> SiteDrawing? {
        guard let safe = try? SVGCleaner.clean(bytes) else { return nil }
        let directory = siteDirectory.appendingPathComponent("public/images", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = "wysiwyg-\(UUID().uuidString.prefix(8)).svg"
        try Data(safe.document.source.utf8).write(to: directory.appendingPathComponent(name), options: .atomic)
        return SiteDrawing(assetPath: "/images/\(name)", description: description(of: safe.document), removed: safe.removed)
    }

    /// Opens a drawing of the site, to change it.
    ///
    /// - Parameters:
    ///   - assetPath: The file's address on the site.
    ///   - siteDirectory: The site's `Source/` directory.
    /// - Returns: The drawing without what isn't safe, or `nil` when the site has no such file or it isn't an SVG
    ///   that can be read.
    public static func open(_ assetPath: String, siteDirectory: URL) -> SVGDrawing? {
        guard let path = WYSIWYGAssetLocator.sourceRelativePath(src: assetPath, siteDirectory: siteDirectory),
              let bytes = try? Data(contentsOf: siteDirectory.appendingPathComponent(path)),
              let safe = try? SVGCleaner.clean(bytes) else { return nil }
        return SVGDrawing(safe.document)
    }

    /// The block that shows the drawing: the template's Drawing block, or a plain picture on a site that
    /// doesn't have it.
    ///
    /// - Parameter palette: The blocks that the site has.
    public func block(in palette: [WYSIWYGBlockPaletteEntry]) -> WYSIWYGSlashMenuItem.Block {
        if var block = palette.first(where: { $0.componentName == Self.componentName })?.item.block {
            block.props = ["src": .string(assetPath)]
            if !description.isEmpty { block.props["description"] = .string(description) }
            return block
        }
        // With no `alt`, the picture has a note until the owner describes it or says that it is decoration.
        var props: [String: PropValue] = ["src": .string(assetPath)]
        if !description.isEmpty { props["alt"] = .string(description) }
        return .init(kind: .astro, componentName: "img", props: props)
    }

    /// The description, or else the title: a program that asks for only one of them writes the title.
    private static func description(of document: SVGDocument) -> String {
        for name in ["desc", "title"] {
            let text = document.root.elements.first { $0.name == name }?.text ?? ""
            let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            // Illustrator writes this one in each file, and Sketch its own name.
            if !words.isEmpty, !words.hasPrefix("Created with ") { return words }
        }
        return ""
    }
}
