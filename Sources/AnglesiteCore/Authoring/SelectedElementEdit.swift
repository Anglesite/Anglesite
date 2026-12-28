import Foundation

/// One change to the element that the owner selected, read from what the model asked for and
/// checked before it becomes a suggestion. No model or platform type is in here, so CI tests it on
/// every platform.
enum SelectedElementEdit: Equatable, Sendable {
    case text(String)
    case attribute(name: String, value: String)
    case style(property: String, value: String)

    /// Words that name the selection itself. The tool tells the model to use the first.
    static let selectors: Set<String> = ["selected", "selection", "this", ""]

    /// Whether the model means the selected element. A message sent with an element selected can
    /// still be about another one ("change the title on the About page"), and a wrong guess would
    /// change the selection instead. So a tag counts only alone, and together with the selection's own
    /// file: `p:nth-of-type(3)` is another paragraph.
    static func targets(_ element: SelectedElement, selector: String, filePath: String) -> Bool {
        let selector = selector.trimmingCharacters(in: CharacterSet(charactersIn: " \n\t\"'`")).lowercased()
        if selectors.contains(selector) { return true }
        return selector == element.tag.lowercased()
            && filePath.trimmingCharacters(in: .whitespacesAndNewlines) == element.file
    }

    /// Reads "alt=A red bicycle". `nil` when it isn't one, or when the attribute can run code.
    static func attribute(from value: String) -> SelectedElementEdit? {
        guard let (name, value) = split(value, at: "="),
              let first = name.first, first.isLetter,
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_:".contains($0)) }),
              !name.lowercased().hasPrefix("on"), !["style", "srcdoc"].contains(name.lowercased()),
              // Astro runs the others itself: `set:html` puts its value on the page as HTML.
              !name.contains(":") || name.hasPrefix("xlink:") || name.hasPrefix("xml:"),
              !runsCode(value)
        else { return nil }
        return .attribute(name: name, value: value)
    }

    /// Reads "color: blue". `nil` when it isn't one declaration, or when it loads something.
    static func style(from text: String) -> SelectedElementEdit? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(";") { text.removeLast() }
        guard let (property, value) = split(text, at: ":"), !value.isEmpty,
              property.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              property.contains(where: \.isLetter),
              !value.contains(where: { $0.isNewline || ";{}<>\\".contains($0) }),
              !value.contains("/*"),
              !["url(", "image(", "image-set(", "expression("].contains(where: { value.lowercased().contains($0) })
        else { return nil }
        return .style(property: property.lowercased(), value: value)
    }

    private static func split(_ text: String, at separator: Character) -> (String, String)? {
        guard let index = text.firstIndex(of: separator) else { return nil }
        let name = text[..<index].trimmingCharacters(in: .whitespacesAndNewlines)
        var value = text[text.index(after: index)...].trimmingCharacters(in: .whitespacesAndNewlines)
        // A model often writes the value as in HTML: alt="A red bicycle".
        if value.count >= 2, let quote = value.first, "\"'".contains(quote), value.last == quote {
            value = String(value.dropFirst().dropLast())
        }
        return name.isEmpty ? nil : (name, value)
    }

    /// An address that a browser runs instead of opening. Browsers ignore spaces and control
    /// characters in the scheme.
    private static func runsCode(_ value: String) -> Bool {
        let scheme = value.lowercased().unicodeScalars.filter { $0.value > 0x20 }.prefix(11)
        let start = String(String.UnicodeScalarView(scheme))
        return start.hasPrefix("javascript:") || start.hasPrefix("vbscript:") || start.hasPrefix("data:text/h")
    }
}

/// What a chat tool tells the model when it can't change the selected element. For the model, so in
/// English; the model puts it into its answer to the owner.
enum SelectedElementReply {
    static let inComponentEditor =
        "I can't change an element in the component editor from chat, so nothing was changed. "
        + "The owner can change it in the inspector."
    static let canvasNotOpen = "Turn on Site ▸ Edit Page first, then ask me to change the selected element."
    static let changed =
        "The selected element changed or is gone since the message was sent, so nothing was changed. "
        + "Ask the owner to select it again."
    static let noText =
        "The selected element has no words of its own that can be changed, so nothing was changed. "
        + "Ask the owner to select the text itself."
    static let badAttribute =
        "That isn't an attribute I can set. Write it as name=value, for example alt=A red bicycle. Nothing was changed."
    static let dynamicAttribute =
        "The page's own code decides that part of the selected element, so I can't change it from chat. "
        + "Nothing was changed. The owner can change it in the code editor."
    static let badStyle =
        "That isn't a style I can set. Write one declaration, for example color: blue. Nothing was changed."
    static let componentStyle =
        "The selected element is a block with its own design, so I can't give it a style from chat. Nothing was changed. "
        + "The owner can change its settings in the inspector."
    static let dismissed = "You dismissed this change, so the page is unchanged. Don't make it again unless you're asked to."
    static let failed = "The change couldn't be made, so the page is unchanged. The page may have changed. Try again."
    static let applied = "I changed the selected element. Undo (⌘Z) if you don't like it."
}
