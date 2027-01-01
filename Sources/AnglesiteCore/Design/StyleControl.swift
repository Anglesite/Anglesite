import Foundation

/// What the Style tab shows for a CSS value: the control that can show all of it. A value that no
/// control can show stays text, so an edit never loses a part of it.
public enum StyleControl: Equatable, Sendable {
    /// A word that is a complete value, such as `auto`. `nil` when the rule does not set the property.
    case keyword(String?)
    /// A number with its unit. The unit is empty for a plain number.
    case measure(number: Double, unit: String)
    /// A color that is written out.
    case color(String)
    /// One of the site's own values: `var(--color-text)`, or a multiple of the spacing unit.
    case siteValue(String)
    /// All the rest, such as a function or more than one value.
    case text(String)

    /// The control for a value of `property`, or for a property that is not set (`nil`).
    public init(value: String?, for property: CSSProperty) {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            self = .keyword(nil)
            return
        }
        let word = value.lowercased()
        if property.keywords.contains(word) || Self.cssWideKeywords.contains(word) {
            self = .keyword(word)
        } else if value.wholeMatch(of: /var\(\s*--[\w-]+\s*\)/) != nil || StyleSiteValue.spacingStep(in: value) != nil {
            self = .siteValue(value)
        } else if property.kinds.contains(.color), Self.isColor(value) {
            self = .color(value)
        } else if let measure = Self.measure(value), property.units.contains(measure.unit) {
            self = .measure(number: measure.number, unit: measure.unit)
        } else {
            self = .text(value)
        }
    }

    /// The words that each property takes.
    public static let cssWideKeywords = ["inherit", "initial", "unset", "revert", "revert-layer"]

    /// The value in CSS. `nil` when the property is not set.
    public var css: String? {
        switch self {
        case .keyword(let word): word
        case .measure(let number, let unit): Self.format(number) + unit
        case .color(let value), .siteValue(let value), .text(let value): value
        }
    }

    /// A number as a person writes it in CSS: at most four decimals, and none when it is whole.
    public static func format(_ number: Double) -> String {
        let rounded = (number * 10_000).rounded() / 10_000
        return rounded == rounded.rounded() && abs(rounded) < 1e15 ? String(Int(rounded)) : String(rounded)
    }

    /// Splits `1.5rem`. `nil` for a value that is not one number.
    static func measure(_ value: String) -> (number: Double, unit: String)? {
        guard let match = value.wholeMatch(of: /([+-]?(?:\d+\.?\d*|\.\d+))([A-Za-z]*|%)/), let number = Double(match.1) else { return nil }
        return (number, match.2.lowercased())
    }

    /// Whether a value is a color and nothing else.
    static func isColor(_ value: String) -> Bool {
        let text = value.lowercased()
        if text.wholeMatch(of: /#(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})/) != nil { return true }
        if text.wholeMatch(of: /(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color|color-mix|light-dark)\((?:[^()]|\([^()]*\))*\)/) != nil { return true }
        return ["transparent", "currentcolor", "black", "white"].contains(text)
    }
}

extension CSSProperty {
    /// The units that a number of this property can have, the usual one first. An empty one is a plain
    /// number. Empty when it takes no numbers.
    ///
    /// From [CSS Values 4](https://www.w3.org/TR/css-values-4/), the ones that people use on a web page.
    public var units: [String] {
        var units: [String] = []
        for kind in kinds {
            switch kind {
            case .length: units += ["rem", "px", "em", "ch", "lh", "vw", "vh", "dvh", "cqi"]
            case .percentage: units.append("%")
            case .number, .integer: units.append("")
            case .angle: units += ["deg", "turn", "rad"]
            case .time: units += ["ms", "s"]
            case .color, .image, .string: break
            }
        }
        return units
    }

    /// The units that a menu offers. A length is in `rem` and not in `px`, so that it follows the text
    /// size that a visitor sets. Only the lines around and between boxes have `px`, and there it is first.
    /// A value that is in `px` already keeps its number control, because ``units`` has it.
    public var offeredUnits: [String] {
        let isLine = module == "css-borders" || name.hasPrefix("outline") || name.hasPrefix("column-rule")
        let others = units.filter { $0 != "px" }
        return isLine && units.contains("px") ? ["px"] + others : others
    }

    /// How much one click of a stepper changes a number with `unit`.
    public func step(unit: String) -> Double {
        switch unit {
        case "rem", "em", "lh": 0.25
        case "turn", "rad", "s": 0.1
        case "ms": 50
        case "deg": 15
        case "": kinds.contains(.integer) ? 1 : (name == "font-weight" ? 100 : 0.1)
        default: 1
        }
    }
}

/// One of the site's own values that a property can take: a color, a font or a size that Design
/// Settings has. A control offers these before all others, so that a site keeps one look.
public struct StyleSiteValue: Equatable, Hashable, Sendable, Identifiable {
    /// The name in CSS, such as `--color-text-muted`.
    public let variable: String
    /// What it gives now, such as `#64748b`.
    public let current: String
    /// The multiple of the spacing unit, or `nil` for the value itself.
    public let step: Int?

    public var id: String { css }

    /// What goes in the file.
    public var css: String {
        step.map { "calc(var(\(variable)) * \($0))" } ?? "var(\(variable))"
    }

    /// The name without the group in front of it: "text muted" for `--color-text-muted`.
    public var title: String {
        let words = variable.drop { $0 == "-" }.split(separator: "-").map(String.init)
        let group = ["color", "radius", "shadow"].contains(words.first) ? 1 : words.starts(with: ["font", "size"]) || words.starts(with: ["line", "height"]) ? 2
            : words.first == "font" ? 1 : 0
        return (words.count > group ? words.dropFirst(group) : words[...]).joined(separator: " ")
    }

    private static let spacingUnit = "--spacing-unit"
    private static let steps = [1, 2, 3, 4, 6, 8, 12, 16]

    /// The number of steps in `calc(var(--spacing-unit) * 4)`.
    static func spacingStep(in value: String) -> Int? {
        value.wholeMatch(of: /calc\(\s*var\(\s*--spacing-unit\s*\)\s*\*\s*(\d+)\s*\)/).flatMap { Int($0.1) }
    }

    /// The values of the site that fit `property`.
    ///
    /// - Parameters:
    ///   - property: The property that takes the value.
    ///   - variables: The custom properties that the element has, with what they give now.
    public static func values(for property: CSSProperty, among variables: [(name: String, value: String)]) -> [StyleSiteValue] {
        func all(where fits: (String, String) -> Bool) -> [StyleSiteValue] {
            variables.filter { fits($0.name, $0.value) }.map { StyleSiteValue(variable: $0.name, current: $0.value, step: nil) }
        }
        // The names are the ones of the template. A site with other names gets its colors only.
        let name = property.name
        if name == "font-family" { return all { variable, value in variable.hasPrefix("--font-") && StyleControl.measure(value) == nil && !value.contains("(") } }
        if name == "font-size" { return all { variable, _ in variable.hasPrefix("--font-size-") } }
        if name == "line-height" { return all { variable, _ in variable.hasPrefix("--line-height-") } }
        if name.hasSuffix("-shadow") { return all { variable, _ in variable.hasPrefix("--shadow-") } }
        if name.contains("radius") { return all { variable, _ in variable.hasPrefix("--radius-") } }
        if property.kinds.contains(.color) { return all { _, value in StyleControl.isColor(value) } }
        if property.module == "css-sizing" { return all { variable, _ in variable.hasSuffix("-width") } }
        if name.hasPrefix("margin") || name.hasPrefix("padding") || name.hasSuffix("gap"),
           let unit = variables.last(where: { $0.name == spacingUnit }) {
            return steps.map { StyleSiteValue(variable: spacingUnit, current: unit.value, step: $0) }
        }
        return []
    }
}
