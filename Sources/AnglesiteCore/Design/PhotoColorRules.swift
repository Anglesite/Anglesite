// Sources/AnglesiteCore/Design/PhotoColorRules.swift
import Foundation

/// The owner's choice to keep the true colors of photos. A theme's style file (`look.css`) gives the
/// main photo of a page the colors of the theme, with a filter on the picture and a color layer
/// over it (`::before` and `::after` of `.hero-image`).
///
/// The choice is one marked block at the end of the site's `global.css`, which takes both away. It is
/// there, and not in the style file, because a change of theme replaces the style file and must
/// not change the owner's choice.
enum PhotoColorRules {
    private static let start = "/* anglesite:photo-colors-start. Photos keep their own colors (Design Settings, Photos). */"
    private static let end = "/* anglesite:photo-colors-end */"

    /// `:root:root:root body` wins over each rule of a style file, whose rules are in `:root:root body`.
    private static let rules = [
        """
        :root:root:root body .hero-image img {
          filter: none;
        }

        """,
        """
        :root:root:root body .hero-image::before,
        :root:root:root body .hero-image::after {
          content: none;
        }

        """,
    ]
    static let block = start + "\n" + rules.joined(separator: "\n") + end

    /// Whether the site's style file changes the colors of photos, and a page has a photo that it
    /// changes, so that there is something to turn off.
    static func applies(to sourceDirectory: URL) -> Bool {
        let look = try? String(
            contentsOf: sourceDirectory.appendingPathComponent(ThemeFiles.lookRelativePath), encoding: .utf8)
        guard look?.contains(".true-colors") == true else { return false }
        return ["src/pages", "src/components", "src/layouts"].contains { folder in
            let files = FileManager.default.enumerator(
                at: sourceDirectory.appendingPathComponent(folder, isDirectory: true), includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                guard ["astro", "html", "mdx", "md"].contains(file.pathExtension),
                      let page = try? String(contentsOf: file, encoding: .utf8) else { continue }
                if hasThemedPhoto(page) { return true }
            }
            return false
        }
    }

    /// Whether `page` has an element of the class `hero-image` with the photo in it. A style file
    /// leaves an `<img>` that has the class itself as it is.
    static func hasThemedPhoto(_ page: String) -> Bool {
        page.range(of: #"<(?!img\b)[a-zA-Z][^<>]*\bclass="[^"]*\bhero-image\b"#, options: .regularExpression) != nil
    }

    /// Whether `css`, a site's `global.css`, keeps the true colors of photos.
    static func keepsTrueColors(_ css: String) -> Bool { css.range(of: start) != nil }

    /// `css` with the block at its end, or without it. All else in the file stays as it is.
    ///
    /// When somebody took the end comment away, nothing says where the block ends. Then only the
    /// start comment and the block's own rules go.
    static func stylesheet(_ css: String, keepingTrueColors keeps: Bool) -> String {
        guard keeps != keepsTrueColors(css) else { return css }
        if keeps { return css + (css.hasSuffix("\n") ? "" : "\n") + "\n" + block + "\n" }
        guard let first = css.range(of: start) else { return css }
        guard let last = css.range(of: end, range: first.upperBound..<css.endIndex) else {
            let own = rules.reduce(String(css[first.upperBound...])) { rest, rule in
                rest.range(of: rule).map { rest.replacingCharacters(in: $0, with: "") } ?? rest
            }
            return css[..<first.lowerBound] + String(own.drop { $0 == "\n" })
        }
        var before = css[..<first.lowerBound]
        var after = css[last.upperBound...]
        if after.first == "\n" { after.removeFirst() }
        if before.hasSuffix("\n\n") { before.removeLast() }
        return String(before + after)
    }
}
