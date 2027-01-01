import Foundation

/// Renders a `BlockNode` to minimal semantic HTML plus its plain-text equivalent — design doc
/// §8.4: "copying a block puts real HTML + plain text on the pasteboard." A block with no rich
/// text (e.g. a bare `Callout`) falls back to its `componentName` for both, so copying never
/// produces empty pasteboard content.
public enum WYSIWYGBlockClipboardWriter {
    public static func render(_ node: BlockNode) -> (html: String, plainText: String) {
        guard let runs = node.richText, !runs.isEmpty else {
            return ("<div>\(escapeHTML(node.componentName))</div>", node.componentName)
        }
        return ("<p>\(html(runs))</p>", runs.map(plainText).joined())
    }

    private static func plainText(_ run: RichTextRun) -> String {
        let children = run.children ?? []
        return children.isEmpty ? run.formulaInText ?? run.text : children.map(plainText).joined()
    }

    private static func html(_ runs: [RichTextRun]) -> String {
        runs.indices.map { i in
            let run = runs[i]
            guard run.kind == .ruby else { return runHTML(run) }
            let isPair = i > 0 && runs[i - 1].kind == .ruby && (run.start == .pair || isSamePart(runs[i - 1], run))
            let next = i + 1 < runs.count && runs[i + 1].kind == .ruby ? runs[i + 1] : nil
            // A part with two formats in it is two runs, with one reading.
            let isPartOpen = next.map { isSamePart(run, $0) } ?? false
            return (isPair ? "" : "<ruby>") + runHTML(run) + (isPartOpen ? "" : reading(of: run))
                + (isPartOpen || next?.start == .pair ? "" : "</ruby>")
        }.joined()
    }

    private static func isSamePart(_ run: RichTextRun, _ next: RichTextRun) -> Bool {
        next.start == nil && next.value == run.value
    }

    private static func reading(of run: RichTextRun) -> String {
        let reading = "<rt>\(escapeHTML(run.value ?? ""))</rt>"
        guard let brackets = run.brackets, brackets.count == 2 else { return reading }
        return "<rp>\(escapeHTML(brackets[0]))</rp>\(reading)<rp>\(escapeHTML(brackets[1]))</rp>"
    }

    private static func runHTML(_ run: RichTextRun) -> String {
        let children = run.children ?? []
        let text = children.isEmpty ? escapeHTML(run.text) : html(children)
        switch run.kind {
        case .text, .ruby: return text // `html` adds the reading
        case .lineBreak: return "<br>"
        case .link: return "<a href=\"\(escapeHTML(run.href ?? ""))\">\(text)</a>"
        case .wordBreak: return "<wbr>"
        case .math:
            // The engine's own attribute (`formula.ts`), so that a paste into a text keeps the formula as it was.
            let formula = run.value ?? ""
            return formula.hasPrefix("<math") ? "<math data-anglesite-mathml=\"\(escapeHTML(formula))\"\(formula.dropFirst("<math".count))" : ""
        case .time:
            let date = run.value ?? ""
            return date.isEmpty ? "<time>\(text)</time>" : "<time datetime=\"\(escapeHTML(date))\">\(text)</time>"
        case .bdoLeftToRight: return "<bdo dir=\"ltr\">\(text)</bdo>"
        case .bdoRightToLeft: return "<bdo dir=\"rtl\">\(text)</bdo>"
        default:
            return "<\(run.kind.rawValue)>\(text)</\(run.kind.rawValue)>"
        }
    }

    /// Escapes for **both** element text and double-quoted attribute values — `runHTML`
    /// interpolates the result of this into `href="…"`, and the rendered HTML is written to
    /// `NSPasteboard.general`, so an href carrying a `"` must not be able to break out of the
    /// attribute and inject a new one (e.g. `a" onmouseover="…`) into whatever app the owner
    /// pastes into next. `&` stays first so an already-escaped entity in the source text isn't
    /// double-escaped by a later replacement.
    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
