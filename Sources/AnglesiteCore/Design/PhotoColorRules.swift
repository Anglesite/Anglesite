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
    static let block = """
    \(start)
    :root:root:root body .hero-image img {
      filter: none;
    }

    :root:root:root body .hero-image::before,
    :root:root:root body .hero-image::after {
      content: none;
    }
    \(end)
    """

    /// Whether the site's style file changes the colors of photos, so that there is something to turn off.
    static func applies(to sourceDirectory: URL) -> Bool {
        let look = try? String(
            contentsOf: sourceDirectory.appendingPathComponent(ThemeFiles.lookRelativePath), encoding: .utf8)
        return look?.contains(".true-colors") ?? false
    }

    /// Whether `css`, a site's `global.css`, keeps the true colors of photos.
    static func keepsTrueColors(_ css: String) -> Bool { css.range(of: start) != nil }

    /// `css` with the block at its end, or without it. All else in the file stays as it is.
    static func stylesheet(_ css: String, keepingTrueColors keeps: Bool) -> String {
        guard keeps != keepsTrueColors(css) else { return css }
        if keeps { return css + (css.hasSuffix("\n") ? "" : "\n") + "\n" + block + "\n" }
        guard let first = css.range(of: start),
              let last = css.range(of: end, range: first.upperBound..<css.endIndex) else { return css }
        var before = css[..<first.lowerBound]
        var after = css[last.upperBound...]
        if after.first == "\n" { after.removeFirst() }
        if before.hasSuffix("\n\n") { before.removeLast() }
        return String(before + after)
    }
}
