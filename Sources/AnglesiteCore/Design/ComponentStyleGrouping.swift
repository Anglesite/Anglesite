import Foundation

/// Groups a component's style rules by the conditions and the layer around them (design spec §4.3:
/// "Media queries as collapsible sections"), in the order that each one first appears in the source. Pure/testable — `ComponentEditorView`'s Styles panel renders one
/// collapsible section per group, reusing the existing per-rule editing UI inside.
public enum ComponentStyleGrouping {
    /// One rule plus its original index in the model's flat `styles` array — callers need the
    /// index to re-derive a fresh span via `ComponentEditorModel.ruleSpan(atIndex:)` after a
    /// prior write in the same gesture may have shifted byte offsets (same reason the previous
    /// flat rendering carried `ruleIndex` alongside each rule).
    public struct IndexedRule: Sendable, Equatable {
        /// Position in the model's flat `styles` array — the value to hand back to
        /// `ComponentEditorModel.ruleSpan(atIndex:)`, never an offset within this group.
        public let index: Int
        /// The rule as parsed from the component source, unchanged by grouping.
        public let rule: ComponentModel.StyleRule
    }

    /// The rules in one condition, or in none.
    public struct Group: Sendable, Equatable {
        /// What is around each rule of the group, as in the source: `@layer block` or
        /// `@media (min-width: 40rem)`. Two of them have a line break between. `nil` for the base rules.
        public let conditions: String?
        /// The group's rules in source order, each carrying its original flat index.
        public let rules: [IndexedRule]
    }

    /// Groups the rules with the same conditions, in the order of the source and not of the alphabet. So
    /// a component with base rules between conditions still reads from top to bottom. A condition that
    /// comes again later joins its group.
    public static func groups(from styles: [ComponentModel.StyleRule]) -> [Group] {
        var order: [String] = []
        var byKey: [String: [IndexedRule]] = [:]
        for (index, rule) in styles.enumerated() {
            let atRules = rule.atRules?.map { "@\($0.name) \($0.prelude)".trimmingCharacters(in: .whitespaces) }
            let key = atRules?.joined(separator: "\n") ?? rule.media.map { "@media \($0)" } ?? ""
            if byKey[key] == nil {
                byKey[key] = []
                order.append(key)
            }
            byKey[key]?.append(IndexedRule(index: index, rule: rule))
        }
        return order.map { key in
            Group(conditions: key.isEmpty ? nil : key, rules: byKey[key] ?? [])
        }
    }

    /// Strips a redundant leading "@media" a user may have typed into the Styles panel's "Add
    /// rule" form condition field (case-insensitive, tolerates surrounding whitespace) — the
    /// field only asks for the condition itself (e.g. `"(min-width: 768px)"`), but typing the
    /// literal `"@media (min-width: 768px)"` is a natural mistake given the field sits right
    /// next to text that says "@media". Without this, the rendered section header
    /// (`"@media \(condition)"`) would double up as `"@media @media (min-width: 768px)"`
    /// (PR #795 review).
    public static func normalizeMediaCondition(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("@media") else { return trimmed }
        return String(trimmed.dropFirst("@media".count)).trimmingCharacters(in: .whitespaces)
    }
}
