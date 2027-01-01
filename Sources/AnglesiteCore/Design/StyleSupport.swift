import Foundation

/// Which properties and words of the CSS list the preview's browser does not have. The W3C's list can be
/// newer than the browser, and a control must not offer what then does nothing.
public struct StyleSupport: Equatable, Sendable {
    private let missing: Set<String>

    /// Takes all for known, until the browser has answered.
    public init() { missing = [] }

    /// - Parameter reply: What ``script(for:)`` gave. `nil` when it is not that.
    public init?(reply: Any?) {
        guard let missing = reply as? [String] else { return nil }
        self.missing = Set(missing)
    }

    /// JavaScript that asks the browser for each property and each of its words. It gives the ones that
    /// the browser does not have: `["border-width hairline", "line-snap"]`.
    public static func script(for catalog: CSSPropertyCatalog) -> String {
        let known = Dictionary(uniqueKeysWithValues: catalog.properties.map { ($0.name, $0.keywords) })
        let json = (try? JSONEncoder().encode(known)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return """
            Object.entries(\(json)).flatMap(([name, words]) => CSS.supports(name, "inherit") \
            ? words.filter((word) => !CSS.supports(name, word)).map((word) => name + " " + word) : [name])
            """
    }

    /// Whether the browser has the property.
    public func has(_ property: CSSProperty) -> Bool { !missing.contains(property.name) }

    /// The words of a property that the browser has.
    public func keywords(of property: CSSProperty) -> [String] {
        property.keywords.filter { !missing.contains("\(property.name) \($0)") }
    }
}
