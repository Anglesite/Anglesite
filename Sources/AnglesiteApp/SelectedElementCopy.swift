import Foundation
import AnglesiteCore

/// What the owner calls the element they selected, for the sign above the chat's message field.
enum SelectedElementCopy {
    /// "Heading", "Image", or a block's own name.
    static func kind(of element: SelectedElement) -> String {
        if let name = element.blockName { return name }
        switch element.tag.lowercased() {
        case "h1", "h2", "h3", "h4", "h5", "h6": return String(localized: "Heading")
        case "p", "text", "span": return String(localized: "Text")
        case "ul", "ol", "dl": return String(localized: "List")
        case "li", "dt", "dd": return String(localized: "List Item")
        case "img", "picture", "svg": return String(localized: "Image")
        case "a": return String(localized: "Link")
        case "button": return String(localized: "Button")
        case "blockquote": return String(localized: "Quote")
        case "table": return String(localized: "Table")
        case "pre", "code": return String(localized: "Code")
        case "form": return String(localized: "Form")
        case "video": return String(localized: "Video")
        case "section", "div", "main", "article", "header", "footer", "aside", "nav": return String(localized: "Section")
        default: return element.isPlainElement ? String(localized: "Element") : element.tag
        }
    }

    /// The kind and the first words of it, on one line: “Heading: Welcome to my site”.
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
