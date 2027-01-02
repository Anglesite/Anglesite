import Foundation

/// One property in the Style tab.
public struct StyleRow: Identifiable, Equatable, Sendable {
    /// What CSS says about the property.
    public let property: CSSProperty
    /// The value that the rule sets, or `nil` when it sets none.
    public let value: String?
    /// Whether the rule sets it with `!important`.
    public let isImportant: Bool
    /// The shorthand in the rule that gives the value: `padding` for `padding-top`. `nil` when the rule
    /// has the property itself, and when it does not set it.
    public let shorthand: String?
    /// What the element has now from any rule, or what it has when no rule sets one.
    public let effective: String?
    /// The declarations that compete for the property now, the strongest first. Empty for a shorthand, and
    /// when the element has the browser's own value.
    public let competitors: [StyleCascade.Entry]
    /// Whether another rule wins over the one that the tab shows, so that its value has no effect.
    public let isBeaten: Bool
    /// The properties that this one sets together, when it is a shorthand.
    public let parts: [StyleRow]

    public var id: String { property.name }
    /// The control that can show ``value``.
    public var control: StyleControl { StyleControl(value: value, for: property) }
    /// Whether the rule has the property itself, so that it can be taken away.
    public var isDeclared: Bool { value != nil && shorthand == nil }
    /// Whether the rule sets the property, all of it or a part.
    public var isSet: Bool { value != nil || parts.contains(where: \.isSet) }
}

extension StyleRow {
    /// The value after one click of a stepper. `nil` when the value is not a number.
    ///
    /// - Parameter direction: 1 for more, and -1 for less.
    public func stepped(by direction: Double) -> String? {
        guard case .measure(let number, let unit) = control else { return nil }
        return StyleControl.format(max(number + direction * property.step(unit: unit), property.minimum ?? -.infinity)) + unit
    }

    /// The value for what a person typed in place of the number. "2" keeps the unit, and "2px", "auto" or
    /// "calc(…)" is a value of its own.
    public func value(typed: String) -> String {
        let typed = typed.trimmingCharacters(in: .whitespaces)
        guard case .measure(_, let unit) = control, Double(typed) != nil else { return typed }
        return typed + unit
    }

    /// The value to start with in another unit. A new unit gives a new size, so only zero can stay.
    public func value(in unit: String) -> String { StyleControl.format(startNumber(in: unit)) + unit }

    private func startNumber(in unit: String) -> Double {
        if case .measure(let number, let current) = control, current == unit || number == 0 { return number }
        return switch unit {
        case "%", "vw", "vh", "dvh", "cqi": 100
        // A line is thin, and a round corner is not.
        case "px": id.contains("radius") ? 16 : 1
        case "ch": 60
        case "deg": 0
        case "ms": 200
        case "": id == "font-weight" ? 400 : 1
        default: 1
        }
    }
}

/// A part of the Style tab: the properties of one CSS module.
public struct StyleSection: Identifiable, Equatable, Sendable {
    /// The id of the module, such as `css-box`.
    public let id: String
    /// The title of the module, such as "Box Model".
    public let title: String
    /// The usual properties first, then the others that the rule sets.
    public let rows: [StyleRow]

    /// Whether the rule sets one of its properties.
    public var isSet: Bool { rows.contains(where: \.isSet) }
}

/// Sorts what a style rule sets into the modules of CSS.
public struct StyleSections: Sendable {
    private let catalog: CSSPropertyCatalog
    private let declarations: [ComponentModel.Declaration]
    private let reported: [String: MatchedStylesReport.Declaration]
    private let cascade: StyleCascade?
    private let shown: [MatchedStylesReport.Rule]
    /// The value of `display` that the element has, or `nil` when it is not known.
    private let display: String?

    /// - Parameters:
    ///   - catalog: The list of CSS properties.
    ///   - declarations: What the rule has in the source.
    ///   - reported: The same rule as the browser has it, where a shorthand is split. More than one part when
    ///     the source has nested rules between its declarations.
    ///   - cascade: What the selected element has from all rules. `nil` with no element selected.
    public init(
        catalog: CSSPropertyCatalog, declarations: [ComponentModel.Declaration],
        reported: [MatchedStylesReport.Rule] = [], cascade: StyleCascade? = nil
    ) {
        self.catalog = catalog
        self.declarations = declarations
        self.reported = Dictionary(reported.flatMap(\.declarations).map { ($0.property, $0) }) { _, last in last }
        shown = reported
        self.cascade = cascade
        display = cascade?.entries(for: "display").first?.value
    }

    /// The declarations of the rule that the list of CSS properties does not have: the custom ones, and
    /// those of one browser. The tab shows them as text.
    public var others: [ComponentModel.Declaration] {
        declarations.filter { catalog[$0.property] == nil }
    }

    /// The sections, in the order of their first usual property.
    ///
    /// - Parameter usual: The properties that show without a value, in the order that they show.
    public func sections(usual: [String]) -> [StyleSection] {
        var names = usual.filter(isUseful)
        for declaration in declarations {
            guard let name = catalog[declaration.property]?.name, !names.contains(name),
                  !names.contains(where: { isPart(name, of: $0) }) else { continue }
            names.append(name)
        }
        var order: [String] = []
        var rows: [String: [StyleRow]] = [:]
        for property in names.compactMap({ catalog[$0] }) {
            let module = Self.section(of: property)
            if rows[module] == nil { order.append(module) }
            rows[module, default: []].append(row(for: property))
        }
        return order.map { StyleSection(id: $0, title: catalog.title(ofModule: $0), rows: rows[$0] ?? []) }
    }

    /// The row of one property, such as one that a search found.
    public func row(for property: CSSProperty) -> StyleRow {
        // As the browser takes it: the last one, or the last one with `!important`.
        let same = declarations.filter { catalog[$0.property]?.name == property.name }
        let declared = same.last { $0.important == true } ?? same.last
        // A longhand can be there only as a part of its shorthand. Then the browser has split it.
        let part = reported[property.name]
        let shorthand = declared == nil && part != nil
            ? declarations.last { isPart(property.name, of: $0.property) }.flatMap { catalog[$0.property]?.name } : nil
        let value = declared?.value ?? (shorthand == nil ? nil : part?.value)
        let competitors = property.isShorthand ? [] : cascade?.entries(for: property.name) ?? []
        let isShown = { (rule: MatchedStylesReport.Rule?) in shown.contains { $0.file == rule?.file && $0.index == rule?.index } }
        return StyleRow(
            property: property, value: value, isImportant: (declared?.important ?? part?.important) == true && value != nil,
            shorthand: shorthand,
            effective: property.isShorthand ? nil : competitors.first?.value ?? property.initialValue,
            competitors: competitors,
            // A rule for a state or a condition is not there when it does not apply, and then it can't lose.
            isBeaten: value != nil && competitors.contains { isShown($0.rule) } && !isShown(competitors.first?.rule),
            parts: property.longhands.compactMap { catalog[$0] }.map(row))
    }

    /// The module that a property shows under. The logical ones, such as `margin-inline`, go with the
    /// physical ones: both set the same margin, and a person looks for it in one place. CSS 2 still
    /// defines some that a module has in its next level.
    static func section(of property: CSSProperty) -> String {
        switch property.name {
        case "visibility": return "css-display"
        case "z-index": return "css-position"
        default: break
        }
        guard property.module == "css-logical" else { return property.module }
        if property.name.hasPrefix("border") { return "css-borders" }
        if property.name.hasPrefix("inset") { return "css-position" }
        return property.name.hasSuffix("size") ? "css-sizing" : "css-box"
    }

    private func isPart(_ name: String, of shorthand: String) -> Bool {
        catalog[shorthand]?.longhands.contains { $0 == name || isPart(name, of: $0) } ?? false
    }

    /// Whether a property can do something for the element. Flexbox and grid have no effect on a box of
    /// another kind. With no element selected, all can.
    private func isUseful(_ name: String) -> Bool {
        guard let property = catalog[name] else { return false }
        guard let display, !row(for: property).isSet else { return true }
        switch property.module {
        case "css-flexbox": return display.contains("flex")
        case "css-grid": return display.contains("grid")
        case "css-align", "css-gaps": return display.contains("flex") || display.contains("grid")
        default: return true
        }
    }
}

/// A rule that the Style tab can change for the selected element.
public struct StyleTarget: Identifiable, Equatable, Sendable {
    /// The selector in the source.
    public let selector: String
    /// The position in ``ComponentModel/styles``, or `nil` for a rule that the first change makes.
    public let ruleIndex: Int?
    /// The selector as the browser has it, for a preview of a change. It has Astro's scope, so that the
    /// preview is as strong as the rule.
    public let browserSelector: String
    /// What is around the rule: the layer of the rules next to it, and the condition.
    public let atRules: [ComponentModel.AtRule]
    /// Two rules can have one selector, so this has a number too.
    public let id: String

    /// The rule with `selector` that has no condition: the last one of the file, or a new one.
    static func always(for selector: String, in model: ComponentModel) -> StyleTarget {
        let index = model.unconditionalIndex(of: selector)
        return StyleTarget(
            selector: selector, ruleIndex: index, browserSelector: selector,
            atRules: index.map { model.styles[$0].conditions } ?? [], id: selector)
    }

    /// A rule that a person picked from the list of all rules, whatever it applies to.
    public static func rule(at index: Int, in model: ComponentModel) -> StyleTarget? {
        guard model.styles.indices.contains(index) else { return nil }
        let rule = model.styles[index]
        return StyleTarget(
            selector: rule.selector, ruleIndex: index, browserSelector: rule.selector, atRules: rule.conditions, id: "#\(index)")
    }

    /// The rules of the component that apply to the selected element without a condition, the strongest
    /// first. Then a new rule for each class that has none, or for the tag of an element with no class.
    public static func targets(in model: ComponentModel, for report: MatchedStylesReport) -> [StyleTarget] {
        guard let element = report.elements.first else { return [] }
        var targets: [StyleTarget] = []
        var counts: [String: Int] = [:]
        func add(_ selector: String, _ index: Int?, _ browserSelector: String) {
            let count = counts[selector, default: 0]
            counts[selector] = count + 1
            targets.append(StyleTarget(
                selector: selector, ruleIndex: index, browserSelector: browserSelector,
                atRules: index.map { model.styles[$0].conditions } ?? model.usualLayer,
                id: count == 0 ? selector : "\(selector) \(count + 1)"))
        }
        let rules = element.matches
            .filter { $0.states == nil && $0.pseudoElement == nil && $0.container == nil }
            .sorted { ($0.specificity + [$0.rule]).lexicographicallyPrecedes($1.specificity + [$1.rule]) }.reversed()
            .map { report.rules[$0.rule] }
        for rule in rules where rule.atRules.allSatisfy({ $0.name == "layer" }) {
            guard let index = model.styleIndex(of: rule), !targets.contains(where: { $0.ruleIndex == index }) else { continue }
            add(model.styles[index].selector, index, rule.selector)
        }
        // The report can be older than the model: the rule that the last change made is only in the source.
        let inSource = model.unconditionalIndex
        let classes = element.classes.filter { !$0.hasPrefix("astro-") }.map { ".\($0)" }
        for selector in classes where !targets.contains(where: { $0.selector == selector }) {
            add(selector, inSource(selector), selector)
        }
        if targets.isEmpty { add(element.tag, inSource(element.tag), element.tag) }
        return targets
    }

    /// The rule with the same selector that applies only in `condition`: the one of the component, or a
    /// new one when it has none.
    public func target(when condition: StyleCondition, in model: ComponentModel) -> StyleTarget {
        guard condition != .always else { return self }
        let selector = condition.selector(from: selector)
        let layer = atRules.filter { $0.name == "layer" }
        let index = model.styles.lastIndex { rule in
            ComponentModel.comparableSelector(rule.selector) == ComponentModel.comparableSelector(selector) && rule.parents == nil
                && StyleCondition(atRules: rule.conditions).atRules == condition.atRules
        }
        return StyleTarget(
            selector: selector, ruleIndex: index, browserSelector: condition.selector(from: browserSelector),
            atRules: index.map { model.styles[$0].conditions } ?? layer + condition.atRules, id: "\(id) \(condition.id)")
    }
}

/// When a rule applies: always, in a state of the element such as `hover`, or in a condition of the page.
public struct StyleCondition: Hashable, Identifiable, Sendable {
    /// The conditions around the rule, outermost first. A layer is not one.
    public let atRules: [ComponentModel.AtRule]
    /// The pseudo-class that the selector ends with, such as `hover`.
    public let state: String?

    /// No condition.
    public static let always = StyleCondition(atRules: [])
    /// The states that an owner can see on a page with a pointer and a keyboard.
    public static let states = ["hover", "focus-visible", "active"].map { StyleCondition(atRules: [], state: $0) }
    /// The Mac or the phone is in dark mode.
    public static let dark = StyleCondition(atRules: [.init(name: "media", prelude: "(prefers-color-scheme: dark)")])
    /// The window has the width at which the template's own pages get their columns.
    public static let wide = StyleCondition(atRules: [.init(name: "media", prelude: "(min-width: 48rem)")])

    init(atRules: [ComponentModel.AtRule], state: String? = nil) {
        self.atRules = atRules.filter { $0.name != "layer" }.map {
            ComponentModel.AtRule(name: $0.name.lowercased(), prelude: $0.prelude.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression))
        }
        self.state = state
    }

    /// As in CSS: `:hover`, or `@media (min-width: 48rem)`. Empty for ``always``.
    public var id: String {
        (atRules.map { "@\($0.name) \($0.prelude)" } + (state.map { [":\($0)"] } ?? [])).joined(separator: " ")
    }

    /// The ones that have a plain name.
    public static let usual = states + [dark, wide]

    /// The conditions that the rules of a component have, in the order of the source. Then the usual ones
    /// that it does not have.
    public static func conditions(in model: ComponentModel) -> (used: [StyleCondition], other: [StyleCondition]) {
        var used: [StyleCondition] = []
        for rule in model.styles {
            let state = states.first { rule.selector.hasSuffix(":\($0.state ?? "")") }?.state
            let condition = StyleCondition(atRules: rule.conditions, state: state)
            if condition != .always, !used.contains(condition) { used.append(condition) }
        }
        return (used, usual.filter { !used.contains($0) })
    }

    /// The selector for the state: `.a:hover, .b:hover` for `.a, .b`.
    func selector(from selector: String) -> String {
        guard let state else { return selector }
        return Self.splitList(selector).map { "\($0):\(state)" }.joined(separator: ", ")
    }

    /// Splits at the commas that are not in brackets: `:is(.a, .b)` is one selector.
    private static func splitList(_ selector: String) -> [String] {
        var parts = [""]
        var depth = 0
        for character in selector {
            if "([".contains(character) { depth += 1 }
            if ")]".contains(character) { depth -= 1 }
            if character == ",", depth == 0 { parts.append("") } else { parts[parts.count - 1].append(character) }
        }
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}

extension ComponentModel {
    /// The last rule with `selector` that is in no condition.
    func unconditionalIndex(of selector: String) -> Int? {
        styles.lastIndex { rule in
            rule.selector == selector && rule.parents == nil && rule.conditions.allSatisfy { $0.name == "layer" }
        }
    }

    /// The layer that the component's own rules are in, for a new rule next to them.
    var usualLayer: [AtRule] {
        styles.first { $0.parents == nil }?.conditions.filter { $0.name == "layer" } ?? []
    }
}

extension ComponentModel.StyleRule {
    /// All that is around the rule. A server before 1.20 gives only the media query.
    var conditions: [ComponentModel.AtRule] {
        atRules ?? media.map { [ComponentModel.AtRule(name: "media", prelude: $0)] } ?? []
    }
}
