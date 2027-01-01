// Sources/AnglesiteCore/Design/ThemeFiles.swift
import Foundation

/// What a theme brings to a site besides the values in `global.css`: its fonts, and its style file
/// (``Theme/look``) with the pictures that it uses. A new site gets them from ``ThemeApplier``, and a site that takes the theme
/// later from ``DesignApplyService``.
enum ThemeFiles {
    /// The site's copy of its theme's style file. The template's own one has no rules.
    static let lookRelativePath = "src/styles/look.css"

    /// The line with the cascade layers in the `global.css` of a new site, the same as in
    /// `scripts/css-layers.ts`. A site from before it, and one from a theme pack, has no layers.
    static let layerOrder = "@layer base, composition, utility, block, exception, theme;"

    /// `css`, a site's `global.css`, with the `@font-face` rules of `theme`'s fonts, and with the
    /// import of the style file when the site was made before the template had it.
    static func stylesheet(_ css: String, taking theme: Theme) -> String {
        var result = css
        if theme.look != nil, takesLook(css), !importsLook(css) {
            if let layers = css.range(of: layerOrder) {
                // After the line, because the first name of a layer on the page gives it its place.
                result.insert(contentsOf: "\n" + #"@import "./look.css" layer(theme);"#, at: layers.upperBound)
                return theme.fonts.reduce(result) { addingFontFace($1, to: $0) }
            }
            // An `@import` counts only ahead of every other rule, and `@charset` only as the first bytes.
            let start = css.hasPrefix("@charset") ? css.firstIndex(of: ";").map(css.index(after:)) ?? css.startIndex : css.startIndex
            result.insert(contentsOf: (start == css.startIndex ? "" : "\n") + #"@import "./look.css";"# + "\n", at: start)
        }
        return theme.fonts.reduce(result) { addingFontFace($1, to: $0) }
    }

    /// Copies the files of `theme` from the template to the site: each font and picture that
    /// the site doesn't have, and the style file. A theme without a style file takes away the one of the theme before.
    ///
    /// - Parameter css: The site's `global.css`, as ``stylesheet(_:taking:)`` returned it.
    /// - Returns: The files that this wrote, relative to `Source/`.
    static func install(
        _ theme: Theme, css: String, in sourceDirectory: URL, fileManager: FileManager
    ) throws -> [String] {
        guard let templateURL = theme.templateURL else { return [] }
        let takesLook = importsLook(css)
        var written: [String] = []
        let files = theme.fonts.flatMap { [$0.file, $0.license] } + (takesLook ? theme.images : [])
        for path in files where !written.contains(path) {
            let destination = sourceDirectory.appendingPathComponent(path)
            guard !fileManager.fileExists(atPath: destination.path) else { continue }
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: templateURL.appendingPathComponent(path), to: destination)
            written.append(path)
        }
        guard takesLook else { return written }
        let look = try String(
            contentsOf: templateURL.appendingPathComponent(theme.look ?? lookRelativePath), encoding: .utf8)
        let destination = sourceDirectory.appendingPathComponent(lookRelativePath)
        if (try? String(contentsOf: destination, encoding: .utf8)) != look {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try look.write(to: destination, atomically: true, encoding: .utf8)
            written.append(lookRelativePath)
        }
        return written
    }

    /// Whether a style file fits the site of this `global.css`: one made from the template's own
    /// pages, whose dark block has `--color-link: var(--color-link-dark)`. A theme pack has other
    /// pages, so such a site takes a theme's colors and fonts only.
    static func takesLook(_ css: String) -> Bool {
        DesignApplyService.darkRootVars(in: css)["color-link"]?.replacingOccurrences(of: " ", with: "") == "var(--color-link-dark)"
    }

    /// Whether the site shows a style file with rules in it.
    static func hasLook(sourceDirectory: URL) -> Bool {
        let look = try? String(contentsOf: sourceDirectory.appendingPathComponent(lookRelativePath), encoding: .utf8)
        return look.map { withoutComments($0).contains("{") } ?? false
    }

    /// The theme that the site's style file belongs to. Each one starts with its theme's name, and that
    /// line stays the same when an update changes the rules under it.
    ///
    /// - Returns: `nil` when the site's pages take no style file, or when the file is not a theme's.
    static func theme(ofSiteAt sourceDirectory: URL, css: String, in catalog: ThemeCatalog) -> Theme? {
        guard takesLook(css), let look = try? String(
            contentsOf: sourceDirectory.appendingPathComponent(lookRelativePath), encoding: .utf8) else { return nil }
        return catalog.themes.first { $0.look != nil && look.hasPrefix("/* \($0.name):") }
    }

    private static func importsLook(_ css: String) -> Bool {
        withoutComments(css).range(of: #"@import\s+(url\(\s*)?["']\./look\.css["']"#, options: .regularExpression) != nil
    }

    private static func withoutComments(_ css: String) -> String {
        css.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
    }

    /// `css` with the `@font-face` rule of `font` at its end, or unchanged when it has one for that
    /// family and weight. At the end, because an `@import` must stay ahead of every other rule.
    static func addingFontFace(_ font: Theme.WebFont, to css: String) -> String {
        let family = NSRegularExpression.escapedPattern(for: font.family)
        let has = { (body: Substring, rule: String) in
            body.range(of: rule + #"\s*[;}]"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
        let exists = withoutComments(css).components(separatedBy: "@font-face").dropFirst().contains { rest in
            let body = rest.prefix { $0 != "}" } + "}"
            return has(body, #"font-family\s*:\s*["']?\#(family)["']?"#) && has(body, #"font-weight\s*:\s*\#(font.weight)"#)
        }
        guard !exists else { return css }
        return css + (css.hasSuffix("\n") ? "" : "\n") + """

        /* A font of the theme. */
        @font-face {
          font-family: "\(font.family)";
          src: url("\(font.file.replacingOccurrences(of: "public/", with: "/"))") format("woff2");
          font-weight: \(font.weight);
          font-display: swap;
        }

        """
    }
}
