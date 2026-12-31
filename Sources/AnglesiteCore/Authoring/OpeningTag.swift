/// The attributes of the opening tag that a piece of a page's source starts with.
///
/// The page model gives each attribute as text, so `class={name}` and `class="name"` look the same in
/// it. An edit that writes over the first one would lose the owner's code. This reads the difference
/// from the source itself.
struct OpeningTag: Equatable {
    /// The names of the attributes whose value is text, or that have no value.
    private(set) var literal: Set<String> = []
    /// The names of the attributes whose value is code: `href={url}`, `{href}` or a template string.
    private(set) var dynamic: Set<String> = []
    /// Whether the tag takes attributes from an object: `{...props}`. They can have any name.
    private(set) var hasSpread = false

    /// Whether an edit can set `name` and lose none of the owner's code.
    func canSet(_ name: String) -> Bool {
        if hasSpread || dynamic.contains(name) { return false }
        return name != "class" || !(literal.contains("class:list") || dynamic.contains("class:list"))
    }

    /// `nil` when `markup` doesn't start with a tag that this can read to its end.
    init?(markup: String) {
        var rest = Substring(markup)
        guard rest.popFirst() == "<", rest.first?.isLetter == true else { return nil }
        _ = Self.take(&rest) { !$0.isWhitespace && $0 != ">" && $0 != "/" }
        while true {
            rest = rest.drop { $0.isWhitespace || $0 == "/" }
            switch rest.first {
            case nil: return nil
            case ">": return
            case "{":
                guard let code = Self.takeBraces(&rest) else { return nil }
                let name = code.filter { !$0.isWhitespace }
                if name.hasPrefix("...") { hasSpread = true } else { dynamic.insert(name) }
            default:
                let name = String(Self.take(&rest) { !$0.isWhitespace && !"=>/".contains($0) })
                guard !name.isEmpty else { return nil }
                let after = rest.drop { $0.isWhitespace }
                guard after.first == "=" else {
                    literal.insert(name)
                    continue
                }
                rest = after.dropFirst().drop { $0.isWhitespace }
                switch rest.first {
                case "{":
                    guard Self.takeBraces(&rest) != nil else { return nil }
                    dynamic.insert(name)
                case "`":
                    guard Self.takeQuoted(&rest) else { return nil }
                    dynamic.insert(name)
                case "\"", "'":
                    guard Self.takeQuoted(&rest) else { return nil }
                    literal.insert(name)
                default:
                    _ = Self.take(&rest) { !$0.isWhitespace && $0 != ">" }
                    literal.insert(name)
                }
            }
        }
    }

    private static func take(_ text: inout Substring, while matches: (Character) -> Bool) -> Substring {
        let taken = text.prefix(while: matches)
        text = text[taken.endIndex...]
        return taken
    }

    /// Takes a text in quotes. An attribute's quotes have no escapes, so the next one ends it.
    private static func takeQuoted(_ text: inout Substring) -> Bool {
        guard let quote = text.popFirst(), let end = text.firstIndex(of: quote) else { return false }
        text = text[text.index(after: end)...]
        return true
    }

    /// Takes `{…}` with the braces inside it, and returns what is between them. `nil` for code with a
    /// template string, which can hold code again: this doesn't read that far.
    private static func takeBraces(_ text: inout Substring) -> Substring? {
        var depth = 0
        var quote: Character?
        var isEscaped = false
        for index in text.indices {
            let character = text[index]
            if let open = quote {
                if isEscaped { isEscaped = false }
                else if character == "\\" { isEscaped = true }
                else if character == open { quote = nil }
                continue
            }
            switch character {
            case "\"", "'": quote = character
            case "`": return nil
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 {
                    let code = text[text.index(after: text.startIndex)..<index]
                    text = text[text.index(after: index)...]
                    return code
                }
            default: break
            }
        }
        return nil
    }
}

/// What the app asks about a block's own markup.
public enum AstroMarkup {
    /// Whether an edit can set the attribute `name` on the element that `markup` starts with, and lose
    /// none of the owner's code. `false` when the tag can't be read.
    public static func canSetAttribute(_ name: String, onTagOf markup: String) -> Bool {
        OpeningTag(markup: markup)?.canSet(name) ?? false
    }
}
