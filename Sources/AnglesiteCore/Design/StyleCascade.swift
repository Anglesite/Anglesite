import Foundation

/// Where the value of a CSS property comes from: all the declarations that compete for it, the
/// strongest first, as [the cascade](https://www.w3.org/TR/css-cascade-5/#cascade-sort) orders them.
public struct StyleCascade: Sendable {
    /// Why a declaration loses to the strongest one: the first thing that the cascade compares in
    /// which the two differ.
    public enum Reason: Sendable, Equatable {
        /// The other one is on the element itself, or on a nearer ancestor.
        case inheritance
        /// The other one has `!important`.
        case importance
        /// The other one is in the `style` attribute.
        case styleAttribute
        /// The other one is in a stronger layer, or in none.
        case layer
        /// The selector of the other one is more specific.
        case specificity
        /// The other one comes later in the page.
        case order
    }

    /// A declaration that competes for the property.
    public struct Entry: Sendable, Equatable {
        /// The declared property: the one asked for, or a shorthand that sets it with a variable.
        public let property: String
        /// The value as the browser writes it.
        public let value: String
        /// Whether it has `!important`.
        public let isImportant: Bool
        /// The rule that has it, or `nil` for the `style` attribute.
        public let rule: MatchedStylesReport.Rule?
        /// How far up the element is that has it: 0 is the selected one (or its part), 1 the next one up.
        public let distance: Int
        /// The states that the rule asks for, such as `hover`. Empty for one that applies without.
        public let states: [String]
        /// Why it loses, or `nil` for the strongest one.
        public internal(set) var beatenBy: Reason?

        fileprivate let specificity: [Int]
        fileprivate let order: Int
    }

    /// Where a declaration is, for an owner who knows no selectors and no files.
    public enum Place: Sendable, Equatable {
        /// The `style` attribute of an element.
        case attribute
        /// Another rule that only the selected element has.
        case element
        case theme
        /// A rule that the browser gives no file for.
        case site
        case page
        /// The site's own style sheet, which Design Settings changes.
        case design
        /// A component or a layout, by its name.
        case part(String)
    }

    private let report: MatchedStylesReport
    private let catalog: CSSPropertyCatalog

    /// - Parameters:
    ///   - report: What the canvas says about the selected element.
    ///   - catalog: Says which properties inherit, and what a shorthand sets.
    public init(report: MatchedStylesReport, catalog: CSSPropertyCatalog) {
        self.report = report
        self.catalog = catalog
    }

    /// The declarations that apply now, the strongest first. Empty when the value is the browser's own.
    ///
    /// - Parameters:
    ///   - property: A longhand, such as `padding-top`, or a custom property.
    ///   - pseudoElement: A part of the element, such as `::before`. `nil` for the element itself.
    public func entries(for property: String, pseudoElement: String? = nil) -> [Entry] {
        let inherits = property.hasPrefix("--") || catalog[property]?.isInherited == true
        var entries: [Entry] = []
        func add(_ element: MatchedStylesReport.Element, at distance: Int, pseudoElement: String? = nil) {
            entries += declarations(of: property, on: element, at: distance, pseudoElement: pseudoElement)
                .filter { $0.applies && $0.entry.states.isEmpty }.map(\.entry)
        }
        // A part of an element inherits from the element, so the element is then one step up.
        if let pseudoElement, let element = report.elements.first { add(element, at: 0, pseudoElement: pseudoElement) }
        let first = pseudoElement == nil ? 0 : 1
        for (index, element) in report.elements.enumerated() where inherits || first + index == 0 {
            add(element, at: first + index)
        }
        entries.sort { Self.compare($0, $1).stronger }
        guard let winner = entries.first else { return [] }
        for index in entries.indices.dropFirst() {
            entries[index].beatenBy = Self.compare(winner, entries[index]).reason
        }
        return entries
    }

    /// The declarations on the selected element that apply only in a state or a condition that is
    /// not there now, in the order of the page.
    public func conditionalEntries(for property: String, pseudoElement: String? = nil) -> [Entry] {
        guard let element = report.elements.first else { return [] }
        return declarations(of: property, on: element, at: 0, pseudoElement: pseudoElement)
            .filter { !$0.applies || !$0.entry.states.isEmpty }.map(\.entry)
    }

    /// Whether a rule of the site would win over a new one of this specificity for the element, whatever
    /// its order on the page. The rules with `isOwn` do not count, and neither does `!important`, which no
    /// selector beats.
    public func beats(_ specificity: [Int], for property: String, except isOwn: (MatchedStylesReport.Rule) -> Bool) -> Bool {
        let names = catalog[property].map { $0.longhands.isEmpty ? [$0.name] : $0.longhands } ?? [property]
        return names.contains { name in
            let strongest = entries(for: name).first { $0.distance == 0 && !$0.isImportant && $0.rule.map { !isOwn($0) } == true }
            guard let strongest, strongest.rule?.layer == nil else { return false }
            return !strongest.specificity.lexicographicallyPrecedes(specificity)
        }
    }

    /// The custom properties that the selected element has, each with its value, in the order of their names
    /// in the page.
    public var customProperties: [(name: String, value: String)] {
        var names: [String] = []
        for element in report.elements.reversed() {
            let declared = element.matches.flatMap { report.rules[$0.rule].declarations } + element.inline
            for name in declared.map(\.property) where name.hasPrefix("--") && !names.contains(name) { names.append(name) }
        }
        return names.compactMap { name in entries(for: name).first.map { (name, $0.value) } }
    }

    private func declarations(
        of property: String, on element: MatchedStylesReport.Element, at distance: Int, pseudoElement: String?
    ) -> [(entry: Entry, applies: Bool)] {
        func entry(_ declaration: MatchedStylesReport.Declaration, _ match: MatchedStylesReport.Match?) -> Entry {
            Entry(
                property: declaration.property, value: declaration.value, isImportant: declaration.important == true,
                rule: match.map { report.rules[$0.rule] }, distance: distance, states: match?.states ?? [],
                specificity: match?.specificity ?? [0, 0, 0], order: match?.rule ?? report.rules.count)
        }
        var found: [(entry: Entry, applies: Bool)] = []
        for match in element.matches where match.pseudoElement == pseudoElement {
            let rule = report.rules[match.rule]
            guard let declaration = rule.declarations.last(where: { sets($0.property, property) }) else { continue }
            // Not known is no: a control must not show a value that the page may not have.
            let applies = match.container == nil
                && rule.atRules.allSatisfy { $0.applies == true || ($0.applies == nil && $0.name == "container") }
            found.append((entry(declaration, match), applies))
        }
        if pseudoElement == nil, let declaration = element.inline.last(where: { sets($0.property, property) }) {
            found.append((entry(declaration, nil), true))
        }
        return found
    }

    /// Whether a declaration of one property gives a value to the other: `border` to `border-top-color`.
    private func sets(_ declared: String, _ property: String) -> Bool {
        declared == property || (catalog[declared]?.longhands.contains { sets($0, property) } ?? false)
    }

    /// Whether the first one wins over the second, and by what.
    private static func compare(_ a: Entry, _ b: Entry) -> (stronger: Bool, reason: Reason) {
        if a.distance != b.distance { return (a.distance < b.distance, .inheritance) }
        if a.isImportant != b.isImportant { return (a.isImportant, .importance) }
        if (a.rule == nil) != (b.rule == nil) { return (a.rule == nil, .styleAttribute) }
        // `!important` turns the order of the layers around, and no layer is then the weakest.
        let layers = (a.rule?.layer ?? .max, b.rule?.layer ?? .max)
        if layers.0 != layers.1 { return (a.isImportant ? layers.0 < layers.1 : layers.0 > layers.1, .layer) }
        if a.specificity != b.specificity {
            return (b.specificity.lexicographicallyPrecedes(a.specificity), .specificity)
        }
        return (a.order > b.order, .order)
    }
}

extension StyleCascade.Entry {
    /// Where the declaration is.
    ///
    /// - Parameters:
    ///   - page: The file in the site of the page that shows.
    ///   - marker: The class that only the selected element has.
    public func place(page: String, marker: String?) -> StyleCascade.Place {
        guard let rule else { return .attribute }
        if let marker, rule.selector.contains(marker) { return .element }
        if rule.layerName == "theme" { return .theme }
        guard let file = rule.file else { return .site }
        if file.hasSuffix("/" + page) { return .page }
        if file.hasSuffix("/" + DesignApplyService.globalCSSRelativePath) { return .design }
        return .part(URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent)
    }
}
