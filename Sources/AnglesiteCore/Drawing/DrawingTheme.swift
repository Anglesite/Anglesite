import Foundation

/// A color of a part of a drawing.
public enum DrawingColor: Hashable, Sendable {
    /// A color of the site's theme. It changes with the theme, and in dark mode.
    public enum Role: String, CaseIterable, Sendable {
        case text, primary, accent, surface, background
    }

    /// What a color is for.
    public enum Use: String, Sendable, CaseIterable {
        case fill, stroke

        fileprivate var prefix: String { self == .fill ? "f-" : "s-" }
    }

    case none
    case theme(Role)
    /// A color that is always the same, as `#rrggbb`.
    case fixed(String)

    /// The color that an element has, or `nil` when the file says it in a way that the editor doesn't know.
    /// An element without one has the color of `root`, the `<svg>` that it is in.
    init?(_ element: SVGElement, for use: Use, in root: SVGElement) {
        if let role = Self.role(of: element, for: use) {
            self = .theme(role)
            return
        }
        if element[use.rawValue] == nil, root["class"] != nil || root["style"]?.contains(use.rawValue) == true { return nil }
        switch (element[use.rawValue] ?? root[use.rawValue])?.trimmingCharacters(in: .whitespaces).lowercased() {
        case nil: self = use == .fill ? .fixed("#000000") : .none // SVG's own
        case "none"?: self = .none
        case let color?:
            guard color.contains(#/^#(?:[0-9a-f]{3}){1,2}$/#) else { return nil }
            self = .fixed(color.count == 7 ? color : "#" + color.dropFirst().map { "\($0)\($0)" }.joined())
        }
    }

    static func role(of element: SVGElement, for use: Use) -> Role? {
        classes(element).lazy.filter { $0.hasPrefix(use.prefix) }.compactMap { Role(rawValue: String($0.dropFirst(use.prefix.count))) }.first
    }

    fileprivate static func classes(_ element: SVGElement) -> [String] { (element["class"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init) }
}

/// The colors of a site, for its drawings.
///
/// A part with a theme color has a class for it, such as `f-primary`, and the site's own style sheet colors
/// that class. It also has the plain color, so that every other program shows the drawing correctly, and the
/// file has one style with the dark colors.
public struct DrawingTheme: Sendable, Equatable {
    /// The colors in light mode, as `#rrggbb`.
    public let light: [DrawingColor.Role: String]
    /// The colors in dark mode, as `#rrggbb`.
    public let dark: [DrawingColor.Role: String]

    /// The template's colors, for a site that doesn't say its own.
    public static let standard = DrawingTheme(
        light: [.text: "#1e293b", .primary: "#2563eb", .accent: "#f59e0b", .surface: "#f8fafc", .background: "#ffffff"],
        dark: [.text: "#e2e8f0", .primary: "#60a5fa", .accent: "#fbbf24", .surface: "#1e293b", .background: "#0f172a"],
        isComplete: true)

    private init(light: [DrawingColor.Role: String], dark: [DrawingColor.Role: String], isComplete: Bool) { (self.light, self.dark) = (light, dark) }

    /// Makes a theme.
    ///
    /// - Parameters:
    ///   - light: The colors in light mode. A missing one, or one that isn't a hex color, is the template's.
    ///   - dark: The colors in dark mode, in the same way.
    public init(light: [DrawingColor.Role: String], dark: [DrawingColor.Role: String]) {
        func hex(_ colors: [DrawingColor.Role: String], _ standard: [DrawingColor.Role: String]) -> [DrawingColor.Role: String] {
            standard.merging(colors.compactMapValues { color in
                WCAGContrast.hexToRGB(color).map { String(format: "#%02x%02x%02x", $0.r, $0.g, $0.b) }
            }) { $1 }
        }
        self.init(light: hex(light, Self.standard.light), dark: hex(dark, Self.standard.dark), isComplete: true)
    }

    /// The theme of a site.
    ///
    /// - Parameter css: The site's `global.css`. A color that isn't a hex value in it is the template's.
    public init(css: String) {
        func roles(_ values: [String: String]) -> [DrawingColor.Role: String] {
            Dictionary(uniqueKeysWithValues: DrawingColor.Role.allCases.compactMap { role in values["color-\(role.rawValue)"].map { (role, $0) } })
        }
        let light = DesignApplyService.rootVars(in: css)
        // A color that dark mode doesn't change is the light one there too.
        self.init(light: roles(light), dark: roles(light.merging(DesignApplyService.darkRootVars(in: css)) { $1 }))
    }

    /// The color on a page.
    ///
    /// - Parameters:
    ///   - color: The color of a part.
    ///   - isDark: Whether the page is in dark mode.
    /// - Returns: The color as `#rrggbb`, and `nil` for ``DrawingColor/none``.
    public func hex(_ color: DrawingColor, isDark: Bool) -> String? {
        switch color {
        case .none: nil
        case .theme(let role): (isDark ? dark : light)[role]
        case .fixed(let hex): hex
        }
    }

    func set(_ color: DrawingColor, for use: DrawingColor.Use, of element: inout SVGElement) {
        var classes = DrawingColor.classes(element).filter { !($0.hasPrefix(use.prefix) && DrawingColor.Role(rawValue: String($0.dropFirst(use.prefix.count))) != nil) }
        if case .theme(let role) = color { classes.append(use.prefix + role.rawValue) }
        element["class"] = classes.isEmpty ? nil : classes.joined(separator: " ")
        element[use.rawValue] = hex(color, isDark: false) ?? "none"
    }

    /// Writes the plain colors again, and collects the classes that the drawing uses.
    func update(_ element: inout SVGElement, used: inout Set<String>) {
        for use in DrawingColor.Use.allCases {
            guard let role = DrawingColor.role(of: element, for: use) else { continue }
            used.insert(use.prefix + role.rawValue)
            element[use.rawValue] = light[role]
        }
        for index in element.children.indices {
            guard case .element(var child) = element.children[index] else { continue }
            update(&child, used: &used)
            element.children[index] = .element(child)
        }
    }

    /// The dark colors of the classes that a drawing uses, always in the same order.
    func darkStyle(for used: Set<String>) -> String? {
        let rules = DrawingColor.Use.allCases.flatMap { use in
            DrawingColor.Role.allCases.filter { used.contains(use.prefix + $0.rawValue) }.map { ".\(use.prefix)\($0.rawValue){\(use.rawValue):\(dark[$0] ?? "")}" }
        }
        return rules.isEmpty ? nil : "@media (prefers-color-scheme:dark){\(rules.joined())}"
    }

    /// Whether an element is the style that ``SVGDrawing/useTheme(_:)`` writes.
    static func isOurs(_ element: SVGElement) -> Bool {
        element.name == "style" && element.attributes.isEmpty
            && element.text.wholeMatch(of: #/@media \(prefers-color-scheme:dark\)\{(?:\.[fs]-(?:text|primary|accent|surface|background)\{(?:fill|stroke):#[0-9a-f]{6}\})*\}/#) != nil
    }
}
