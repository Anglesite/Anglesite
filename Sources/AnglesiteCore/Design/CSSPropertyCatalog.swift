import Foundation

/// One CSS property, as the W3C's specifications define it.
public struct CSSProperty: Sendable, Equatable, Identifiable {
    /// How settled a property is, and so how the Style tab shows it.
    public enum Level: String, Sendable, Codable {
        /// In all current browsers, and either in the CSS Snapshot or there for 30 months.
        case standard
        /// In all current browsers, but not for that long. Shown with a mark.
        case new
        /// Not in all browsers. Shown only when the site has it already.
        case draft
    }

    /// What kind of value a control can show. Each one alone is a complete value of the property.
    public enum ValueKind: String, Sendable, Codable {
        case length, percentage, number, integer, angle, time, color, image, string
    }

    /// The name in CSS, such as `padding-top`.
    public let name: String
    /// The id of the module that defines it, such as `css-box`. ``CSSPropertyCatalog/title(ofModule:)`` has its title.
    public let module: String
    /// Where the specification defines it.
    public let specification: URL
    /// How settled it is.
    public let level: Level
    /// Its value definition syntax, such as `auto | <length-percentage>`.
    public let syntax: String?
    /// The value that an element has when no rule sets one.
    public let initialValue: String?
    /// Whether an element takes the value of its parent when no rule sets one.
    public let isInherited: Bool
    /// The properties that it sets together, when it is a shorthand.
    public let longhands: [String]
    /// The keywords that are complete values, in the order of the specification. The CSS-wide ones,
    /// such as `inherit`, are not among them, because each property has those. `all` has no others.
    public let keywords: [String]
    /// The other kinds of complete values.
    public let kinds: [ValueKind]
    /// The smallest number that CSS accepts, or `nil` when it has no limit. A few properties have a
    /// largest one too, such as `font-weight`. The preview tells for each value if CSS accepts it.
    public let minimum: Double?

    public var id: String { name }
    /// Whether the property sets others, such as `padding` or `border`.
    public var isShorthand: Bool { !longhands.isEmpty }
}

/// The CSS properties, grouped by the module that defines them.
///
/// The data is from the W3C, and the script in `JS/css-properties` makes the file. So the Style tab
/// has no list of properties that a person wrote.
public struct CSSPropertyCatalog: Sendable {
    /// All properties in the order of their names. Old names of a property are not among them.
    public let properties: [CSSProperty]
    private let byName: [String: CSSProperty]
    private let aliases: [String: String]
    private let moduleTitles: [String: String]

    /// Reads the file that the script makes.
    ///
    /// - Parameter data: The contents of `properties.json`.
    /// - Throws: The decoding error when the data has another form.
    public init(data: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: data)
        moduleTitles = file.modules
        properties = file.properties.compactMap(\.property)
        byName = Dictionary(uniqueKeysWithValues: properties.map { ($0.name, $0) })
        aliases = Dictionary(uniqueKeysWithValues: file.properties.compactMap { entry in entry.aliasOf.map { (entry.name, $0) } })
    }

    /// The catalog in the app. `nil` in a tool that has none, such as a test.
    public static func bundled(in bundle: Bundle = .main) throws -> CSSPropertyCatalog? {
        guard let file = bundle.url(forResource: "properties", withExtension: "json", subdirectory: "CSSProperties") else {
            return nil
        }
        return try CSSPropertyCatalog(data: Data(contentsOf: file))
    }

    /// The property with a name, which can be an old one: `word-wrap` gives `overflow-wrap`.
    ///
    /// `nil` for a custom property (`--color-text`), and for a name that CSS does not have.
    public subscript(name: String) -> CSSProperty? {
        let name = name.lowercased()
        return byName[aliases[name] ?? name]
    }

    /// The title of a module, such as "Box Model" for `css-box`.
    public func title(ofModule module: String) -> String {
        moduleTitles[module] ?? module
    }

    /// The properties that an owner can add, whose name, old name or module has the text.
    ///
    /// The exact name comes first, then the names that start with the text. A draft is not among them.
    public func search(_ text: String) -> [CSSProperty] {
        let text = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty else { return [] }
        let renamed = Set(aliases.filter { $0.key.contains(text) }.values)
        func rank(_ property: CSSProperty) -> Int? {
            if property.name == text { return 0 }
            if property.name.hasPrefix(text) { return 1 }
            if property.name.contains(text) || renamed.contains(property.name) { return 2 }
            return title(ofModule: property.module).lowercased().contains(text) ? 3 : nil
        }
        return properties
            .compactMap { property in property.level == .draft ? nil : rank(property).map { (rank: $0, property: property) } }
            // `sorted` keeps no order between equals, so the name decides.
            .sorted { ($0.rank, $0.property.name) < ($1.rank, $1.property.name) }
            .map(\.property)
    }
}

// MARK: - The file

private struct File: Decodable {
    let modules: [String: String]
    let properties: [Entry]
}

/// One line of the file: a property, or an old name that points to one.
private struct Entry: Decodable {
    let name: String
    let module: String
    let href: URL
    let aliasOf: String?
    let level: CSSProperty.Level?
    let syntax: String?
    let initial: String?
    let inherited: Bool?
    let longhands: [String]?
    let keywords: [String]?
    let kinds: [CSSProperty.ValueKind]?
    let min: Double?

    var property: CSSProperty? {
        guard aliasOf == nil, let level else { return nil }
        return CSSProperty(
            name: name, module: module, specification: href, level: level, syntax: syntax, initialValue: initial,
            isInherited: inherited ?? false, longhands: longhands ?? [], keywords: keywords ?? [], kinds: kinds ?? [],
            minimum: min)
    }
}
