import Foundation

extension MathFormula {
    /// A formula in words, for a reader that gets only text: its LaTeX between two dollar signs. That is the
    /// LaTeX that the formula came with when this app can't say all of it, or only its letters and numbers
    /// when it came with none.
    /// - Parameter mathML: The `<math>` element, as the file has it.
    static func words(of mathML: String) -> String {
        let words: String
        if let latex = MathFormula(mathML: mathML)?.latex {
            words = latex
        } else if let annotation = mathML.firstMatch(of: #/<annotation\s[^>]*application/x-tex[^>]*>([^<]*)</annotation\s*>/#) {
            words = decoded(String(annotation.output.1))
        } else {
            words = decoded(mathML.replacing(#/<annotation[\s\S]*?<\/annotation\s*>|<[^>]*>/#, with: " "))
        }
        return "$\(words.split { $0.isWhitespace || ("\u{2061}"..."\u{2064}").contains($0) }.joined(separator: " "))$"
    }
}

/// A text with a sign in place of each of its formulas, while another function takes the tags and the marks
/// out of the rest: the `_` of `x_1` isn't a mark, and the braces of LaTeX aren't an Astro expression. The
/// site has the same in `src/lib/math.ts`.
struct TextWithoutFormulas {
    private(set) var text = ""
    private var words: [String] = []

    /// - Parameters:
    ///   - source: The text of a post or of a page.
    ///   - isMarkdown: Whether code in it is between backticks. A formula in code stays there.
    init(_ source: String, isMarkdown: Bool) {
        text = MarkdownFormula.replacing(in: source, isMarkdown: isMarkdown) { formula in
            words.append(MathFormula.words(of: formula))
            return Self.sign(words.count - 1)
        }
    }

    /// `text` with the words of each formula where its sign is.
    func withWords(_ text: String) -> String {
        words.enumerated().reduce(text) { $0.replacingOccurrences(of: Self.sign($1.offset), with: $1.element) }
    }

    /// Two characters that no font has and no text should, around the number of the formula.
    private static func sign(_ index: Int) -> String { "\u{E000}\(index)\u{E001}" }
}
