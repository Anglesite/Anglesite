import Foundation

/// The design tokens of a site in the [Design Tokens format](https://www.designtokens.org/tr/2025.10/format/),
/// which Figma, Penpot and other design tools read.
///
/// A token's place in the file is its name in CSS: `--color-primary` is `primary` in the group `color`. So a
/// file can come back with no list of names. The format has only some kinds of values: no `clamp()`, and no
/// unit but `px` and `rem`. The file keeps the CSS text of all others where the format lets each tool put its own data.
public struct DesignTokensExport: Equatable, Sendable {
    /// The contents of the file.
    public let data: Data
    /// `tokens.json`, or `resolver.json` for a site with a dark mode: one file with the two modes
    /// ([resolver](https://www.designtokens.org/tr/2025.10/resolver/)).
    public let fileExtension: String
    /// The custom properties whose values no other tool can read, with no `--` and by name. One that is
    /// `none`, such as a shadow that the site does not have, is not in the list.
    public let cssOnly: [String]

    /// Where the file keeps the CSS text that is not a token.
    static let extensionKey = "io.dwk.anglesite"
    static let version = "2025.10"

    /// - Parameters:
    ///   - name: The name of the site, or of its design.
    ///   - css: The site's `global.css`.
    public init(name: String, css: String) throws {
        let light = DesignTokenGroup(DesignApplyService.rootVars(in: css).merging(DesignSizeRules.blockVars(in: css)) { site, _ in site })
        let dark = DesignTokenGroup(DesignApplyService.darkRootVars(in: css), over: light)
        var root = light.json
        if !dark.isEmpty {
            root = [
                "version": .string(Self.version),
                "name": .string(name),
                "sets": .object(["site": .object(["sources": .array([.object(light.json)])])]),
                "modifiers": .object(["mode": .object([
                    "contexts": .object(["light": .array([]), "dark": .array([.object(dark.json)])]),
                    "default": .string("light"),
                ])]),
                "resolutionOrder": .array(["#/sets/site", "#/modifiers/mode"].map { .object(["$ref": .string($0)]) }),
            ]
        }
        data = try JSONSerialization.data(
            withJSONObject: JSONValue.object(root).rawValue, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        fileExtension = dark.isEmpty ? "tokens.json" : "resolver.json"
        cssOnly = Set([light, dark].flatMap { $0.cssOnly.filter { $0.value != "none" }.keys }).sorted()
    }
}

/// The custom properties of one mode, sorted into tokens and CSS text.
struct DesignTokenGroup {
    /// The starts of the names of Anglesite's own properties. A name with another start is in `other`.
    static let groups = ["font-size", "line-height", "color", "font", "radius", "shadow", "spacing", "content"]
    static let otherGroup = "other"

    /// The tokens, by their names in CSS.
    private(set) var tokens: [String: (type: String, value: JSONValue)] = [:]
    /// The properties that are no token.
    private(set) var cssOnly: [String: String] = [:]

    var isEmpty: Bool { tokens.isEmpty && cssOnly.isEmpty }

    /// - Parameter base: The mode that this one changes, whose tokens a value can name.
    init(_ properties: [String: String], over base: DesignTokenGroup? = nil) {
        var aliases: [String: String] = [:]
        // A name in the format has no dot and no brace.
        for (name, css) in properties {
            if name.contains(where: { ".{}$".contains($0) }) {
                cssOnly[name] = css
            } else if let target = CSSTokenValue.alias(css) {
                aliases[name] = target
            } else if let token = CSSTokenValue.token(css, inGroup: Self.path(of: name).group) {
                tokens[name] = token
            } else {
                cssOnly[name] = css
            }
        }
        // A name for a name needs its target first. A circle has none.
        while let next = aliases.first(where: { tokens[$0.value] != nil || (aliases[$0.value] == nil && base?.tokens[$0.value] != nil) }) {
            aliases[next.key] = nil
            tokens[next.key] = ((tokens[next.value] ?? base?.tokens[next.value])!.type, .string(Self.reference(to: next.value)))
        }
        for name in aliases.keys { cssOnly[name] = properties[name] }
    }

    static func path(of name: String) -> (group: String, token: String) {
        for group in groups where name.hasPrefix(group + "-") { return (group, String(name.dropFirst(group.count + 1))) }
        return (otherGroup, name)
    }

    static func reference(to name: String) -> String {
        let path = path(of: name)
        return "{\(path.group).\(path.token)}"
    }

    var json: [String: JSONValue] {
        var groups: [String: [String: JSONValue]] = [:]
        for (name, token) in tokens {
            let path = Self.path(of: name)
            groups[path.group, default: [:]][path.token] = .object(["$type": .string(token.type), "$value": token.value])
        }
        var json = groups.mapValues(JSONValue.object)
        if !cssOnly.isEmpty {
            json["$extensions"] = .object([DesignTokensExport.extensionKey: .object(["css": .object(cssOnly.mapValues(JSONValue.string))])])
        }
        return json
    }
}

/// Reads a CSS value as a value of the Design Tokens format.
enum CSSTokenValue {
    /// The property that a value names: `color-primary` for `var(--color-primary)`. `nil` for any other value.
    static func alias(_ css: String) -> String? {
        css.wholeMatch(of: /var\(\s*--([\w-]+)\s*\)/).map { String($0.1) }
    }

    /// `nil` when the format has no such value.
    static func token(_ css: String, inGroup group: String) -> (type: String, value: JSONValue)? {
        if let color = color(css) { return ("color", color) }
        // A line height with no unit is a factor. For a size it can only be zero.
        if let number = Double(css), number.isFinite, number != 0 || ["line-height", DesignTokenGroup.otherGroup].contains(group) {
            return ("number", json(number))
        }
        if let dimension = dimension(css) { return ("dimension", dimension) }
        if group == "shadow" { return shadow(css).map { ("shadow", $0) } }
        if group == "font" { return fontFamily(css).map { ("fontFamily", $0) } }
        return nil
    }

    static func dimension(_ css: String) -> JSONValue? {
        if Double(css) == 0 { return .object(["value": .int(0), "unit": .string("px")]) }
        guard let match = css.wholeMatch(of: /([+-]?(?:\d+\.?\d*|\.\d+))(px|rem)/), let number = Double(match.1) else { return nil }
        return .object(["value": json(number), "unit": .string(String(match.2))])
    }

    static func fontFamily(_ css: String) -> JSONValue? {
        let names = css.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'").union(.whitespacesAndNewlines)) }
        guard !names.contains(""), !css.contains("(") else { return nil }
        return .array(names.map(JSONValue.string))
    }

    static func shadow(_ css: String) -> JSONValue? {
        guard let layers = DesignDocumentTokenMapping.splitTopLevel(css, on: ",") else { return nil }
        var shadows: [JSONValue] = []
        for layer in layers {
            var parts = (DesignDocumentTokenMapping.splitTopLevel(layer, on: " ") ?? []).filter { !$0.isEmpty }
            let isInset = parts.contains("inset")
            parts.removeAll { $0 == "inset" }
            let lengths = parts.compactMap(dimension)
            // The color is the only other part. With none, CSS takes the color of the text, which the format can't say.
            guard (2...4).contains(lengths.count), lengths.count == parts.count - 1,
                  let last = parts.first(where: { dimension($0) == nil }),
                  let color = alias(last).map({ JSONValue.string(DesignTokenGroup.reference(to: $0)) }) ?? color(last) else { return nil }
            let zero = JSONValue.object(["value": .int(0), "unit": .string("px")])
            var shadow: [String: JSONValue] = [
                "color": color, "offsetX": lengths[0], "offsetY": lengths[1],
                "blur": lengths.count > 2 ? lengths[2] : zero, "spread": lengths.count > 3 ? lengths[3] : zero,
            ]
            if isInset { shadow["inset"] = .bool(true) }
            shadows.append(.object(shadow))
        }
        return shadows.count == 1 ? shadows[0] : .array(shadows)
    }

    /// The color spaces of the format that CSS has a function for, each with what 100% is in each part.
    private static let functions: [String: (space: String, full: [Double])] = [
        "rgb": ("srgb", [255, 255, 255]), "rgba": ("srgb", [255, 255, 255]),
        "hsl": ("hsl", [360, 100, 100]), "hsla": ("hsl", [360, 100, 100]), "hwb": ("hwb", [360, 100, 100]),
        "lab": ("lab", [100, 125, 125]), "lch": ("lch", [100, 150, 360]),
        "oklab": ("oklab", [1, 0.4, 0.4]), "oklch": ("oklch", [1, 0.4, 360]),
    ]
    private static let spaces: Set<String> = [
        "srgb", "srgb-linear", "display-p3", "a98-rgb", "prophoto-rgb", "rec2020", "xyz-d65", "xyz-d50",
    ]
    private static let named = ["black": "#000000", "white": "#ffffff", "transparent": "#00000000"]

    static func color(_ css: String) -> JSONValue? {
        let css = named[css.lowercased()] ?? css.lowercased()
        if css.hasPrefix("#") { return hexColor(css) }
        guard let match = css.wholeMatch(of: /([a-z]+)\(([^()]*)\)/) else { return nil }
        let halves = match.2.split(separator: "/", omittingEmptySubsequences: false)
        var parts = halves[0].split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        var alpha = halves.count == 2 ? halves[1].trimmingCharacters(in: .whitespaces) : nil
        if parts.count == 4, match.1 != "color", alpha == nil { alpha = parts.removeLast() }
        var space = ""
        var full = [1.0, 1, 1]
        if match.1 == "color", let name = parts.first, spaces.contains(name) {
            space = name
            parts.removeFirst()
        } else if let function = functions[String(match.1)] {
            (space, full) = function
        }
        guard !space.isEmpty, parts.count == 3, halves.count <= 2 else { return nil }
        var components: [JSONValue] = []
        for (part, full) in zip(parts, full) {
            guard let value = component(part, full: full) else { return nil }
            if case .double(let number) = value, space == "srgb", match.1 != "color" {
                components.append(json(number / 255))
            } else if case .int(let number) = value, space == "srgb", match.1 != "color" {
                components.append(json(Double(number) / 255))
            } else {
                components.append(value)
            }
        }
        return color(space, components, alpha: alpha.map { component($0, full: 1) } ?? .int(1))
    }

    private static func hexColor(_ css: String) -> JSONValue? {
        var digits = css.dropFirst().map(String.init)
        if digits.count < 6 { digits = digits.flatMap { [$0, $0] } }
        guard [6, 8].contains(digits.count), [4, 5, 7, 9].contains(css.count) else { return nil }
        let bytes = stride(from: 0, to: digits.count, by: 2).compactMap { Int(digits[$0] + digits[$0 + 1], radix: 16) }
        guard bytes.count == digits.count / 2 else { return nil }
        let parts = bytes.map { json(Double($0) / 255) }
        return color("srgb", Array(parts.prefix(3)), alpha: bytes.count == 4 ? parts[3] : .int(1), hex: "#" + digits.prefix(6).joined())
    }

    private static func color(_ space: String, _ components: [JSONValue], alpha: JSONValue?, hex: String? = nil) -> JSONValue? {
        guard let alpha else { return nil }
        var color: [String: JSONValue] = ["colorSpace": .string(space), "components": .array(components)]
        if alpha != .int(1) { color["alpha"] = alpha }
        if let hex { color["hex"] = .string(hex) }
        return .object(color)
    }

    private static func component(_ text: String, full: Double) -> JSONValue? {
        if text == "none" { return .string("none") }
        if text.hasSuffix("%") { return Double(text.dropLast()).map { json($0 / 100 * full) } }
        return Double(text.hasSuffix("deg") ? String(text.dropLast(3)) : text).map(json)
    }

    /// Four decimals say more than an eye can see.
    private static func json(_ number: Double) -> JSONValue {
        let rounded = (number * 10_000).rounded() / 10_000
        return Int(exactly: rounded).map(JSONValue.int) ?? .double(rounded)
    }
}
