import Foundation

/// The canvas module reporting each style rule that matches the selected element or one of its
/// ancestors, with what the cascade compares. ``StyleCascade`` finds from it where a value comes from.
///
/// The wire shape is `StyleReport` in JS/wysiwyg-engine/src/host/style-report.ts.
public struct MatchedStylesReport: Sendable, Equatable, Decodable {
    /// The wire `type` discriminator `WYSIWYGOpsDispatcher` routes on.
    public static let messageType = "anglesite:matched-styles"

    /// The rules in the order of the page: a later one is stronger when all else is equal.
    public let rules: [Rule]
    /// The selected element, then its ancestors up to the root.
    public let elements: [Element]
    /// The block that the elements start with, on a page. `nil` in the component canvas.
    public let block: String?

    /// One rule of the page.
    public struct Rule: Sendable, Equatable, Decodable {
        /// As the browser writes it, with Astro's scope attribute. A nested rule has its own part only.
        public let selector: String
        /// The at-rules around it, outermost first.
        public let atRules: [AtRule]
        /// The source file as Vite gives it. Match it via ``ComponentOutline/fileMatches(_:relativePath:)``.
        public let file: String?
        /// The position among the ``of`` rules that the page has from this file.
        public let index: Int
        /// How many rules the page has from this file.
        public let of: Int
        /// The order of its cascade layer: a higher number is stronger. `nil` in no layer.
        public let layer: Int?
        /// The full name of its layer, such as `theme`. Empty for a layer with no name, `nil` in no layer.
        public let layerName: String?
        /// The browser splits a shorthand into its longhands, unless the value has a variable.
        public let declarations: [Declaration]

        /// The selector as the source has it, for a person to read: with no scope attribute of Astro.
        public var readableSelector: String {
            selector.replacingOccurrences(of: #"\[data-astro-cid-[\w-]+\]"#, with: "", options: .regularExpression)
        }
    }

    /// A condition or a layer around a ``Rule``.
    public struct AtRule: Sendable, Equatable, Decodable {
        /// The name with no `@`, such as `media`.
        public let name: String
        /// What comes after the name.
        public let prelude: String
        /// Whether the condition is true now. `nil` when it depends on the element, or is not known.
        public let applies: Bool?
    }

    /// One `property: value` of a ``Rule`` or of a `style` attribute.
    public struct Declaration: Sendable, Equatable, Decodable {
        /// The CSS property name.
        public let property: String
        /// The value as the browser writes it: `#ff0000` can be `rgb(255, 0, 0)`.
        public let value: String
        /// `true` with `!important`, else `nil`.
        public let important: Bool?
    }

    /// An element, with the rules that match it.
    public struct Element: Sendable, Equatable, Decodable {
        /// The tag name in lowercase.
        public let tag: String
        /// Its `id` attribute.
        public let id: String?
        /// Its classes, in the order of the attribute.
        public let classes: [String]
        /// The source position, as in ``CanvasSelectionMessage``.
        public let file: String?
        /// See ``file``.
        public let line: Int?
        /// See ``file``.
        public let column: Int?
        /// The declarations of its `style` attribute.
        public let inline: [Declaration]
        /// The rules that match it, in the order of ``MatchedStylesReport/rules``.
        public let matches: [Match]
    }

    /// How one rule matches one element.
    public struct Match: Sendable, Equatable, Decodable {
        /// What a container query around the rule gives, when it is not true.
        public enum Container: String, Sendable, Decodable {
            /// The element's container does not have that size or style.
            case no = "false"
            /// The browser can't test it.
            case unknown
        }

        /// The position in ``MatchedStylesReport/rules``.
        public let rule: Int
        /// Ids, then classes and attributes, then types.
        public let specificity: [Int]
        /// The states that the selector asks for, such as `hover`. The rule applies only in these.
        public let states: [String]?
        /// The part of the element that the rule is for, such as `::before`.
        public let pseudoElement: String?
        /// Only when a container query around the rule is not true.
        public let container: Container?
    }

    /// Decodes a `WKScriptMessage` body. Returns `.failure(.wrongType)` for another message's body.
    public static func decode(from body: Any) -> Result<MatchedStylesReport, ComponentCanvasDecodeError> {
        guard let dict = body as? [String: Any], dict["type"] as? String == messageType else {
            return .failure(.wrongType)
        }
        guard JSONSerialization.isValidJSONObject(dict),
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let report = try? JSONDecoder().decode(MatchedStylesReport.self, from: data),
              report.elements.allSatisfy({ $0.matches.allSatisfy { report.rules.indices.contains($0.rule) && $0.specificity.count == 3 } })
        else { return .failure(.malformed) }
        return .success(report)
    }
}

extension ComponentModel {
    /// The position in ``styles`` of a rule that the browser reports, or `nil` when the component does
    /// not have it, or when two rules could be the one. Then an edit could change the wrong rule.
    ///
    /// Astro keeps the number and the order of the rules, and changes only how they are written. So the
    /// rule with the same number is the one, and the selector proves it. The site's build can put a layer
    /// around a rule (`scripts/css-layers.ts`), so a layer says nothing. When the numbers differ (the
    /// browser dropped a rule that it does not know), the only rule with that selector is the one.
    public func styleIndex(of rule: MatchedStylesReport.Rule) -> Int? {
        guard ComponentOutline.fileMatches(rule.file, relativePath: path) else { return nil }
        let selector = Self.comparableSelector(rule.selector)
        let atRules = rule.atRules.map(\.name).filter { $0 != "layer" }
        func isSame(_ index: Int) -> Bool {
            let source = styles[index]
            return Self.comparableSelector(source.selector) == selector
                && source.conditions.map(\.name).filter { $0 != "layer" } == atRules
        }
        if rule.of == styles.count, styles.indices.contains(rule.index) {
            return isSame(rule.index) ? rule.index : nil
        }
        let same = styles.indices.filter(isSame)
        return same.count == 1 ? same[0] : nil
    }

    /// A selector with no mark of how it is written: no scope attribute of Astro, `:global()`, quotes,
    /// spaces that say nothing, or second colon of `::before`.
    static func comparableSelector(_ selector: String) -> String {
        var text = selector
        func replace(_ pattern: String, _ with: String) {
            text = text.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        replace(#"\[data-astro-cid-[\w-]+\]"#, "\u{1}")
        replace(#":global\(([^()]*(?:\([^()]*\)[^()]*)*)\)"#, "$1")
        replace(#"["']"#, "")
        replace(#"\s*([>+~,(])\s*"#, "$1")
        replace(#"\s+\)"#, ")")
        replace(#"\s+"#, " ")
        replace("::(before|after|first-line|first-letter)", ":$1")
        // `*` with a scope is only the scope: `[data-astro-cid-x]`, `[data-astro-cid-x]:hover`.
        replace("(^|[ >+~,(])\\*?\u{1}(?=$|[ >+~,)])", "$1*")
        replace("\u{1}", "")
        replace(#"(^|[ >+~,(])\*(?=[.#:\[])"#, "$1")
        // The browser writes `&` in front of a nested selector that has none.
        replace(#"(^|,)& ?(?=[^,:.#\[&])"#, "$1")
        return text.trimmingCharacters(in: .whitespaces)
    }
}
