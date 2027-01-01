import Foundation

/// The style that one element of a page has for itself: rules for a class that only this element has,
/// in the page's own `<style>`.
public struct PageElementStyle: Equatable, Sendable {
    /// The element's own class, such as `ang-1a2b3c`. `nil` when it has none yet.
    public let marker: String?
    /// The page, for its rules.
    public let page: ComponentModel
    /// When the shown rules apply.
    public let condition: StyleCondition

    public init(marker: String?, page: ComponentModel, condition: StyleCondition = .always) {
        self.marker = marker
        self.page = page
        self.condition = condition
    }

    /// What the element's own rules set in ``condition``.
    public var declarations: [ComponentModel.Declaration] {
        // The strong rule wins, so it comes last.
        [false, true].compactMap { target(strong: $0)?.ruleIndex }.flatMap { page.styles[$0].declarations }
    }

    /// The rule that a change of `property` goes to.
    ///
    /// A theme starts its rules with `:root:root body`, which is stronger than a class. So the element's
    /// rule has to be stronger still, or the change would not show. It is only when it must, because the
    /// selector is then hard to read. In a site with cascade layers it never must.
    ///
    /// - Parameters:
    ///   - property: The name of the CSS property.
    ///   - marker: The class that the element has, or gets with this change.
    ///   - cascade: What the element has from all rules. `nil` when the preview did not report it.
    public func target(for property: String, marker: String, cascade: StyleCascade?) -> StyleTarget {
        let element = PageElementStyle(marker: marker, page: page, condition: condition)
        let states = condition.state == nil ? 0 : 1
        let isBeaten = cascade?.beats([0, 2 + states, 0], for: property) { $0.selector.contains(marker) } ?? false
        // The marker is there, so there is a target.
        let strong = element.target(strong: true)!
        let isThere = strong.ruleIndex.map { page.styles[$0].declarations.contains { $0.property == property } } ?? false
        return isBeaten || isThere ? strong : element.target(strong: false)!
    }

    /// The element's own rule that sets `property`, the one that wins first. `nil` when none does.
    public func target(setting isProperty: (String) -> Bool) -> (target: StyleTarget, written: String)? {
        for strong in [true, false] {
            guard let target = target(strong: strong), let index = target.ruleIndex,
                  let declaration = page.styles[index].declarations.last(where: { isProperty($0.property) }) else { continue }
            return (target, declaration.property)
        }
        return nil
    }

    private func target(strong: Bool) -> StyleTarget? {
        marker.map { marker in
            StyleTarget.always(for: (strong ? ":root:root:root body " : "") + ".\(marker)", in: page).target(when: condition, in: page)
        }
    }

    /// Whether a rule that the browser reports is one of the element's own in ``condition``.
    public func owns(_ rule: MatchedStylesReport.Rule) -> Bool {
        guard let index = page.styleIndex(of: rule) else { return false }
        return [false, true].contains { target(strong: $0)?.ruleIndex == index }
    }
}
