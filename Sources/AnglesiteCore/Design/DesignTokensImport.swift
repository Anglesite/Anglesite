import Foundation

/// The values of a file in the [Design Tokens format](https://www.designtokens.org/tr/2025.10/format/), as CSS.
///
/// The file can be one from ``DesignTokensExport``, from a design tool, or from an older version of the
/// format, where a color and a size are text.
public struct DesignTokensImport: Equatable, Sendable {
    /// Why a file gives no values.
    public enum Failure: Error, Equatable {
        /// The file has no tokens in the format, or is too large to be one.
        case notTokens
        /// The file only points to other files, which a file by itself can't bring.
        case needsOtherFiles
    }

    /// The value of one token.
    struct Value: Equatable, Sendable {
        /// The value, also when the token names another one.
        let css: String
        /// The token that it names, by its path.
        let alias: [String]?
    }

    /// The tokens by their paths: `["color", "primary"]`.
    let light: [[String]: Value]
    /// The tokens that dark mode changes.
    let dark: [[String]: Value]

    /// - Parameter data: The contents of the file.
    /// - Throws: ``Failure``.
    public init(data: Data) throws {
        guard data.count < 5_000_000, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.notTokens }
        guard let order = json["resolutionOrder"] as? [Any] else {
            light = Self.values(of: json, over: [:])
            dark = [:]
            if light.isEmpty { throw Failure.notTokens }
            return
        }
        var base: [String: Any] = [:]
        var changes: [String: Any] = [:]
        var hasOtherFiles = false
        func add(_ sources: Any?, to tokens: inout [String: Any]) {
            for case let source as [String: Any] in sources as? [Any] ?? [] {
                if let reference = source["$ref"] as? String {
                    if let set = Self.item(reference, in: json) { add(set["sources"], to: &tokens) } else { hasOtherFiles = true }
                } else {
                    Self.merge(source, into: &tokens)
                }
            }
        }
        for case let entry as [String: Any] in order {
            let item = (entry["$ref"] as? String).map { Self.item($0, in: json) ?? [:] } ?? entry
            add(item["sources"], to: &base)
            guard let contexts = item["contexts"] as? [String: Any] else { continue }
            let darkName = contexts.keys.sorted().first { $0.lowercased().contains("dark") }
            let usual = item["default"] as? String ?? contexts.keys.sorted().first { $0 != darkName }
            if let usual, usual != darkName { add(contexts[usual], to: &base) }
            if let darkName { add(contexts[darkName], to: &changes) }
        }
        light = Self.values(of: base, over: [:])
        dark = Self.values(of: changes, over: base)
        if light.isEmpty, dark.isEmpty { throw hasOtherFiles ? Failure.needsOtherFiles : .notTokens }
    }

    /// A set or a modifier that the file itself has: `#/sets/site`.
    private static func item(_ reference: String, in json: [String: Any]) -> [String: Any]? {
        let steps = reference.split(separator: "/", omittingEmptySubsequences: false).map(unescaped)
        guard steps.count == 3, steps[0] == "#", steps[1] == "sets" || steps[1] == "modifiers" else { return nil }
        return (json[steps[1]] as? [String: Any])?[steps[2]] as? [String: Any]
    }

    private static func unescaped(_ step: Substring) -> String {
        String(step).replacing("~1", with: "/").replacing("~0", with: "~")
    }

    private static func merge(_ source: [String: Any], into tokens: inout [String: Any]) {
        for (key, value) in source {
            if let value = value as? [String: Any], value["$value"] == nil, var group = tokens[key] as? [String: Any], group["$value"] == nil {
                merge(value, into: &group)
                tokens[key] = group
            } else {
                tokens[key] = value
            }
        }
    }

    /// - Parameter base: The tokens that the ones of `json` can name too.
    private static func values(of json: [String: Any], over base: [String: Any]) -> [[String]: Value] {
        var all = base
        merge(json, into: &all)
        let known = tokens(in: all)
        var values: [[String]: Value] = [:]
        for path in tokens(in: json).keys {
            guard let token = resolved(path, in: known) else { continue }
            guard let css = css(token.value, type: token.type, in: known) else { continue }
            values[path] = Value(css: css, alias: known[path].flatMap { target($0.value) })
        }
        // What the export could not say as a token.
        let own = (json["$extensions"] as? [String: Any])?[DesignTokensExport.extensionKey] as? [String: Any]
        for (name, css) in own?["css"] as? [String: String] ?? [:] {
            let path = DesignTokenGroup.path(of: name)
            values[[path.group, path.token]] = Value(css: css, alias: nil)
        }
        return values
    }

    private typealias Token = (type: String?, value: Any)

    private static func tokens(in group: [String: Any], at path: [String] = [], type: String? = nil) -> [[String]: Token] {
        guard path.count < 20 else { return [:] }
        let type = group["$type"] as? String ?? type
        if let value = group["$value"] { return [path: (type, value)] }
        var found: [[String]: Token] = [:]
        for (key, value) in group where !key.hasPrefix("$") || key == "$root" {
            guard let value = value as? [String: Any] else { continue }
            found.merge(tokens(in: value, at: key == "$root" ? path : path + [key], type: type)) { first, _ in first }
        }
        return found
    }

    /// The path of the token that a value names: `{color.primary}`, or `{"$ref": "#/color/primary/$value"}`.
    private static func target(_ value: Any) -> [String]? {
        if let text = value as? String, text.hasPrefix("{"), text.hasSuffix("}") {
            return text.dropFirst().dropLast().split(separator: ".").map(String.init).filter { $0 != "$root" }
        }
        guard let pointer = (value as? [String: Any])?["$ref"] as? String, pointer.hasPrefix("#/"), pointer.hasSuffix("/$value") else { return nil }
        return pointer.dropFirst(2).dropLast("/$value".count).split(separator: "/").map(unescaped).filter { $0 != "$root" }
    }

    private static func resolved(_ path: [String], in tokens: [[String]: Token]) -> Token? {
        guard var token = tokens[path] else { return nil }
        for _ in 0..<20 {
            guard let target = target(token.value) else { return token }
            guard let next = tokens[target] else { return nil }
            token = (next.type ?? token.type, next.value)
        }
        return nil
    }

    // MARK: - CSS

    private static func css(_ value: Any, type: String?, in tokens: [[String]: Token]) -> String? {
        func part(_ value: Any?, _ type: String) -> String? {
            guard let value else { return nil }
            guard let target = target(value) else { return css(value, type: type, in: tokens) }
            return resolved(target, in: tokens).flatMap { css($0.value, type: type, in: [:]) }
        }
        // Text is from an older version of the format, and is CSS.
        switch type {
        case "color": return value as? String ?? color(value)
        case "dimension": return value as? String ?? dimension(value)
        case "number": return (value as? String).flatMap(Double.init).map(number) ?? (value as? Double).map(number)
        case "fontFamily":
            let names = value as? [String] ?? (value as? String).map { $0.components(separatedBy: ",") } ?? []
            let list = names.map { name in
                let name = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                return name.contains(" ") ? "\"\(name)\"" : name
            }
            return list.isEmpty ? nil : list.joined(separator: ", ")
        case "shadow":
            let layers = (value as? [Any] ?? [value]).map { layer -> String? in
                if let target = target(layer) { return resolved(target, in: tokens).flatMap { css($0.value, type: type, in: [:]) } }
                guard let layer = layer as? [String: Any], let color = part(layer["color"], "color"),
                      let x = part(layer["offsetX"], "dimension"), let y = part(layer["offsetY"], "dimension") else { return nil }
                let blur = part(layer["blur"], "dimension") ?? "0"
                let spread = part(layer["spread"], "dimension") ?? "0"
                let isInset = layer["inset"] as? Bool == true
                return ((isInset ? ["inset"] : []) + [x, y] + (spread == "0" ? [blur] : [blur, spread]) + [color]).joined(separator: " ")
            }
            return layers.contains(nil) ? nil : layers.compactMap { $0 }.joined(separator: ", ")
        default: return nil
        }
    }

    private static func dimension(_ value: Any) -> String? {
        guard let value = value as? [String: Any], let size = value["value"] as? Double, let unit = value["unit"] as? String,
              ["px", "rem"].contains(unit) else { return nil }
        return size == 0 ? "0" : number(size) + unit
    }

    private static func color(_ value: Any) -> String? {
        guard let value = value as? [String: Any], let space = value["colorSpace"] as? String,
              let parts = value["components"] as? [Any], parts.count == 3 else { return nil }
        let alpha = value["alpha"] as? Double ?? 1
        if space == "srgb", case let numbers = parts.compactMap({ $0 as? Double }), numbers.count == 3 {
            let bytes = numbers.map { Int((min(max($0, 0), 1) * 255).rounded()) }
            return alpha == 1
                ? "#" + bytes.map { String(format: "%02x", $0) }.joined()
                : "rgb(\(bytes.map(String.init).joined(separator: " ")) / \(number(alpha)))"
        }
        let isPercent = space == "hsl" || space == "hwb"
        var texts: [String] = []
        for (index, part) in parts.enumerated() {
            if let part = part as? Double { texts.append(number(part) + (isPercent && index > 0 ? "%" : "")) }
            else if part as? String == "none" { texts.append("none") }
            else { return nil }
        }
        let inside = texts.joined(separator: " ") + (alpha == 1 ? "" : " / \(number(alpha))")
        if ["hsl", "hwb", "lab", "lch", "oklab", "oklch"].contains(space) { return "\(space)(\(inside))" }
        return CSSTokenValue.spaces.contains(space) ? "color(\(space) \(inside))" : nil
    }

    private static func number(_ number: Double) -> String {
        let rounded = (number * 10_000).rounded() / 10_000
        return Int(exactly: rounded).map(String.init) ?? String(rounded)
    }
}

// MARK: - What an import changes on a site

extension DesignTokensImport {
    /// One value that an import changes.
    public struct Change: Identifiable, Equatable, Sendable {
        /// The custom property with no `--`, with `dark-` in front for dark mode.
        public let token: String
        /// What the site has now.
        public let before: String
        public let after: String
        public var id: String { token }
    }

    /// - Parameter site: The values of the site, under the keys of ``DesignApplyService/siteVars(in:)``.
    /// - Returns: The values of the file that the site has a place for and that are different, by name. Then the
    ///   names of the tokens that the site has no use for.
    func changes(to site: [String: String]) -> (changes: [Change], unused: [String]) {
        var found: [String: String] = [:]
        var unused: [String] = []
        // Names as in an export.
        for (values, isDark) in [(light, false), (dark, true)] {
            for (path, value) in values {
                let name = Self.name(of: path)
                let key = isDark ? DesignApplyService.darkPaletteKey(name) : name
                // Dark mode points its links at a color of their own, and that line never changes.
                if isDark, name == "color-link" { continue }
                if let css = Self.accepted(value, as: key, on: site) { found[key] = css } else { unused.append((isDark ? "dark." : "") + path.joined(separator: ".")) }
            }
        }
        // Names as other tools give them.
        let foreign = foreignTokens
        let mapping = DesignDocumentTokenMapping.map(DesignDocument(name: nil, description: nil, version: nil, tokens: foreign.values, sections: [], warnings: []))
        for (key, source) in mapping.sources where found[key] == nil && site[key] != nil {
            found[key] = mapping.cssVars[key]
            unused.removeAll { $0 == foreign.paths[source] }
        }
        let changes = found.compactMap { key, css -> Change? in
            guard let before = site[key], Self.comparable(before) != Self.comparable(css) else { return nil }
            return Change(token: key, before: before, after: css)
        }
        return (changes.sorted { $0.token < $1.token }, unused.sorted())
    }

    private static func name(of path: [String]) -> String {
        (path.first == DesignTokenGroup.otherGroup ? Array(path.dropFirst()) : path).joined(separator: "-")
    }

    /// The CSS that can go to the site, or `nil` when the site has no such property or the value is not safe.
    private static func accepted(_ value: Value, as key: String, on site: [String: String]) -> String? {
        guard let now = site[key] else { return nil }
        if let alias = value.alias.map(name), now == "var(--\(alias))" { return now }
        if let slot = DesignDocumentTokenMapping.slots.first(where: { $0.cssVar == key }) {
            return DesignDocumentTokenMapping.checked(value.css, as: slot.kind)
        }
        if let alias = value.alias.map(name), site[alias] != nil, alias.allSatisfy({ $0.isLetter || $0.isNumber || "-_".contains($0) }) {
            return "var(--\(alias))"
        }
        let css = value.css.trimmingCharacters(in: .whitespaces)
        guard !css.isEmpty, css.count <= 200, css.rangeOfCharacter(from: DesignDocumentTokenMapping.forbidden) == nil,
              !css.lowercased().contains("url("), DesignDocumentTokenMapping.splitTopLevel(css, on: ",") != nil,
              css.filter({ $0 == "\"" }).count.isMultiple(of: 2), css.filter({ $0 == "'" }).count.isMultiple(of: 2) else { return nil }
        return css
    }

    /// The same value can have small differences in its text.
    private static func comparable(_ css: String) -> String {
        let css = css.lowercased().replacing("'", with: "\"").replacing(" ", with: "")
        return DesignDocumentTokenMapping.checked(css, as: .color) ?? css
    }

    /// The tokens under the names that a design file has: `colors.primary` and `colors.dark.primary`.
    private var foreignTokens: (values: [String: String], paths: [String: String]) {
        var values: [String: String] = [:]
        var paths: [String: String] = [:]
        for (tokens, isDark) in [(light, false), (dark, true)] {
            for (path, value) in tokens {
                var steps = path
                if ["color", "colour", "colours"].contains(path[0].lowercased()) { steps[0] = "colors" }
                if isDark, steps[0] == "colors" { steps.insert("dark", at: 1) }
                let name = steps.joined(separator: ".")
                values[name] = value.css
                paths[name] = (isDark ? "dark." : "") + path.joined(separator: ".")
            }
        }
        return (values, paths)
    }
}
