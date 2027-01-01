import Foundation

/// The CSS rules behind Format ▸ Text ▸ Align. The block editor puts one of these classes on a text
/// (`JS/wysiwyg-engine/src/text-layout.ts`), and the site's `global.css` says what it does. A theme never
/// replaces that file, so a text stays as it is when the theme changes.
public enum TextAlignmentRules {
    /// The rules, as the template's `global.css` has them too. `!important`, because a theme's own rules are
    /// stronger than any class, and the owner's choice for one text goes before the theme's.
    ///
    /// A justified text has hyphens, and only on a wide page: in a narrow column the spaces between the words
    /// become too wide to read.
    static let css = """
        /* Text alignment: Format ▸ Text in Anglesite. Start is the left in a text that goes from left to
           right. Justified text has wide spaces in a narrow column, so a small screen doesn't get it. */
        .text-start,
        .text-justify {
          text-align: start !important;
        }

        .text-center {
          text-align: center !important;
        }

        .text-end {
          text-align: end !important;
        }

        @media (min-width: 48rem) {
          .text-justify {
            text-align: justify !important;
            hyphens: auto;
          }
        }

        """

    private static let classes = ["text-start", "text-center", "text-end", "text-justify"]

    /// Whether an element with `classes`, the value of its `class`, is aligned by one of the rules.
    public static func isNeeded(by classes: String) -> Bool {
        classes.split(whereSeparator: \.isWhitespace).contains { Self.classes.contains(String($0)) }
    }

    /// `stylesheet` with the rules at its end, or `nil` when it has them.
    static func adding(to stylesheet: String) -> String? {
        let rules = stylesheet.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        let hasAll = classes.allSatisfy {
            rules.range(of: #"(^|[\s,}])\.\#($0)\s*[,{]"#, options: .regularExpression) != nil
        }
        guard !hasAll else { return nil }
        return stylesheet + (stylesheet.isEmpty || stylesheet.hasSuffix("\n") ? "" : "\n") + "\n" + css
    }

    /// Gives a site from before the template had the rules its own copy of them.
    ///
    /// - Parameter sourceDirectory: The site's `Source/` directory.
    /// - Returns: The file that this changed, relative to `sourceDirectory`, or `nil` when it has them already.
    public static func install(in sourceDirectory: URL) throws -> String? {
        let path = DesignApplyService.globalCSSRelativePath
        let file = sourceDirectory.appending(path: path)
        guard let changed = adding(to: try String(contentsOf: file, encoding: .utf8)) else { return nil }
        try changed.write(to: file, atomically: true, encoding: .utf8)
        return path
    }
}
