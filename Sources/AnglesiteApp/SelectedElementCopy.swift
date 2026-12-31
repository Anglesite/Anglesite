import Foundation
import AnglesiteCore

/// What the owner calls the element they selected, for the sign above the chat's message field.
enum SelectedElementCopy {
    /// "Heading 1", "Image", or a block's own name: the same as in Metadata and in the Format menu.
    static func kind(of element: SelectedElement) -> String {
        if let name = element.blockName { return name }
        if element.tag.lowercased() == "text" { return String(localized: "Text") } // words with no element of their own
        return HTMLElementName.name(ofTag: element.tag) ?? (element.isPlainElement ? String(localized: "Element") : element.tag)
    }

    /// The kind and the first words of it, on one line: “Heading 1: Welcome to my site”.
    static func title(of element: SelectedElement) -> String {
        let kind = kind(of: element)
        let hint = element.text ?? element.attribute("alt") ?? element.attribute("src") ?? ""
        let words = hint.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return kind }
        let short = words.count > 60 ? String(words.prefix(59)) + "…" : words
        return String(localized: "\(kind): \(short)")
    }

    static func symbolName(for element: SelectedElement) -> String {
        guard element.blockName == nil else { return "square.on.square" }
        switch element.tag.lowercased() {
        case "img", "picture", "svg": return "photo"
        case "a": return "link"
        case "h1", "h2", "h3", "h4", "h5", "h6", "p", "text", "span", "li", "blockquote": return "text.cursor"
        default: return "cursorarrow.rays"
        }
    }
}
