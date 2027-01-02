import AnglesiteCore

/// What the Style tab asks the browser that shows the page or the component.
extension WYSIWYGPage {
    /// Whether CSS takes the value. `true` when the browser does not answer: the edit server still refuses
    /// a value that would change more than its own declaration.
    public func acceptsStyle(_ property: String, _ value: String) async -> Bool {
        let reply = try? await call("return CSS.supports(property, value)", arguments: ["property": property, "value": value], in: .page)
        return reply as? Bool ?? true
    }

    /// Which properties and words of the CSS list the browser has.
    public func styleSupport(for catalog: CSSPropertyCatalog) async -> StyleSupport? {
        StyleSupport(reply: try? await call("return " + StyleSupport.script(for: catalog), arguments: [:], in: .page))
    }
}
