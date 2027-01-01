import Foundation

// A formula in the text of a block: one run, with its `<math>` element as the value.

extension RichTextRun {
    /// What stands for a formula in the text of a run: Unicode's sign for an object in a text
    /// (`FORMULA_TEXT` in the sidecar's `formula.mjs` and the engine's `formula.ts`).
    static let formulaText = "\u{FFFC}"

    /// The formula in words, for a reader that gets only text, such as the assistant: its LaTeX between two
    /// dollar signs, or only its letters and numbers when LaTeX can't say all of it. `nil` for a run that
    /// isn't a formula.
    var formulaInText: String? {
        guard kind == .math, let value else { return nil }
        let words = MathFormula(mathML: value)?.latex
            ?? value.replacing(#/<annotation[\s\S]*?<\/annotation>|<[^>]*>/#, with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return "$\(words)$"
    }

    /// The formulas in `runs`, at any depth.
    private static func formulas(in runs: [RichTextRun]) -> [RichTextRun] {
        runs.flatMap { $0.kind == .math ? [$0] : formulas(in: $0.children ?? []) }
    }

    /// The runs of a text that was written again from the ``plainText(_:)`` of `old`, with the formulas of
    /// `old` in their places.
    /// - Parameters:
    ///   - text: The new text, with each formula as ``plainText(_:)`` gave it.
    ///   - old: The runs that it replaces.
    /// - Returns: `nil` when a formula isn't in the new text, because the page would lose it.
    public static func plain(_ text: String, keepingFormulasOf old: [RichTextRun]) -> [RichTextRun]? {
        var runs = plain(text)
        for formula in formulas(in: old) {
            guard let words = formula.formulaInText,
                  let index = runs.firstIndex(where: { $0.kind == .text && $0.text.contains(words) }),
                  let place = runs[index].text.range(of: words)
            else { return nil }
            let before = String(runs[index].text[..<place.lowerBound]), after = String(runs[index].text[place.upperBound...])
            let parts = [RichTextRun(kind: .text, text: before), RichTextRun(kind: .math, text: formulaText, value: formula.value), RichTextRun(kind: .text, text: after)]
            runs.replaceSubrange(index...index, with: parts.filter { !$0.text.isEmpty })
        }
        return runs
    }
}

extension BlockModel {
    /// The change of a formula that is a block of its own, and not part of a text.
    /// - Parameters:
    ///   - id: The block.
    ///   - source: The new `<math>` element.
    /// - Returns: `nil` when the page has no such block any more.
    public func replacingFormula(_ id: BlockId, with source: String) -> Op? {
        guard let old = blocks[id], old.math != nil, let place = place(of: id) else { return nil }
        var new = old
        (new.id, new.math) = (UUID().uuidString, source)
        return .replaceBlocks(parentId: place.parentId, slot: place.slot, removed: [old], inserted: [NewBlock(new)])
    }
}
