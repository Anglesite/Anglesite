import AnglesiteCore

/// What the Style tab shows and changes: one rule of the component, in the sections of CSS.
extension ComponentEditorModel {
    /// Read once: the file has 842 properties.
    static let bundledCSSProperties = try? CSSPropertyCatalog.bundled()

    /// The rules that a change can go to, the strongest first. Empty while nothing is selected in the canvas.
    var styleTargets: [StyleTarget] {
        guard let model, let matchedStyles else { return [] }
        return StyleTarget.targets(in: model, for: matchedStyles)
    }

    /// The rule that the sections show.
    var styleTarget: StyleTarget? {
        if let pickedRuleIndex, let model { return StyleTarget.rule(at: pickedRuleIndex, in: model) }
        let targets = styleTargets
        guard let model, let base = targets.first(where: { $0.id == styleTargetID }) ?? targets.first else { return nil }
        return base.target(when: styleCondition, in: model)
    }

    /// Where the values of the selected element come from.
    var styleCascade: StyleCascade? {
        guard let cssProperties, let matchedStyles else { return nil }
        return StyleCascade(report: matchedStyles, catalog: cssProperties)
    }

    /// What ``styleTarget`` sets. `nil` with no rule to show.
    var styleSections: StyleSections? {
        guard let cssProperties, let model, let target = styleTarget else { return nil }
        let reported = matchedStyles.map { report in
            report.rules.filter { target.ruleIndex != nil && model.styleIndex(of: $0) == target.ruleIndex }
        }
        return StyleSections(
            catalog: cssProperties, declarations: target.ruleIndex.map { model.styles[$0].declarations } ?? [],
            reported: reported ?? [], cascade: pickedRuleIndex == nil ? styleCascade : nil)
    }

    /// Writes one value to ``styleTarget``. Makes the rule when the component does not have it yet.
    @discardableResult
    func setStyle(_ property: String, to value: String) async -> Bool {
        guard let target = styleTarget else { return false }
        guard let index = target.ruleIndex, let span = ruleSpan(atIndex: index) else {
            // An edit server before 1.20 knows one media query around a rule, and nothing else.
            let media = target.atRules.count == 1 && target.atRules[0].name == "media" ? target.atRules[0].prelude : nil
            return await addStyleRule(
                selector: target.selector, media: media, atRules: media == nil ? target.atRules : [],
                declarations: [(property: property, value: value)])
        }
        return await setStyleProperty(
            ruleSpan: [span.start, span.end], property: writtenName(of: property, inRuleAt: index) ?? property, value: value)
    }

    /// Takes a property out of ``styleTarget``.
    @discardableResult
    func removeStyle(_ property: String) async -> Bool {
        guard let index = styleTarget?.ruleIndex, let span = ruleSpan(atIndex: index),
              let written = writtenName(of: property, inRuleAt: index) else { return false }
        return await removeStyleProperty(ruleSpan: [span.start, span.end], property: written)
    }

    /// The name that the rule has for a property, which can be an old one: `word-wrap` for `overflow-wrap`.
    /// The edit server looks for the name as it is in the file.
    private func writtenName(of property: String, inRuleAt index: Int) -> String? {
        model?.styles[index].declarations.last { $0.property == property || cssProperties?[$0.property]?.name == property }?.property
    }
}
