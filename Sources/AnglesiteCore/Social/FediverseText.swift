import Foundation

/// The text of a post as other Fediverse servers show it (#2810).
///
/// Mastodon and the others read a post's `content` as HTML, whatever its `mediaType` says, so Markdown
/// would arrive as one paragraph with its marks in it. This isn't a Markdown renderer: it keeps the
/// paragraphs, the line breaks and the links, and removes the other marks.
enum FediverseText {
    /// - Parameters:
    ///   - markdown: The post's text.
    ///   - page: The post's page, which relative links start from.
    ///   - maxLength: Paragraphs after the one that reaches this many characters are left out.
    /// - Returns: The HTML, with one `<p>` for each paragraph. Empty when there is no text.
    static func html(fromMarkdown markdown: String, page: URL, maxLength: Int = .max) -> String {
        var paragraphs: [String] = []
        var length = 0
        var isCode = false
        var lines: [String] = []

        func endParagraph() {
            if !lines.isEmpty { paragraphs.append("<p>\(lines.joined(separator: "<br>"))</p>") }
            lines = []
        }
        for line in markdown.components(separatedBy: .newlines) {
            if line.contains(#/^\s*(?:```|~~~)/#) {
                isCode.toggle()
                continue
            }
            let isBlank = line.allSatisfy(\.isWhitespace)
            if isBlank, !isCode {
                endParagraph()
                if length >= maxLength { break }
                continue
            }
            length += line.count
            let html = isCode ? escaped(line) : inline(withoutBlockMark(line), page: page)
            if !html.isEmpty { lines.append(html) }
        }
        endParagraph()
        return paragraphs.joined()
    }

    /// A line without the mark of a heading or a quote, and with `•` for the mark of a list.
    private static func withoutBlockMark(_ line: String) -> String {
        line.trimmingCharacters(in: .whitespaces)
            .replacing(#/^#{1,6}\s+/#, with: "")
            .replacing(#/^(?:>\s?)+/#, with: "")
            .replacing(#/^[-*+]\s+/#, with: "• ")
    }

    /// One line, with its links.
    private static func inline(_ line: String, page: URL) -> String {
        // In order: code, an image (an attachment, or on the page), an address in `<>`, an HTML tag,
        // a link, and an address by itself.
        let mark = #/`(?<code>[^`]+)`|!\[[^\]]*\]\([^)]*\)|<(?<bracketed>https?://[^>\s]+)>|</?[A-Za-z!][^>]*>|\[(?<label>[^\]]+)\]\(\s*<?(?<target>[^)\s>]+)>?(?:\s+[^)]*)?\)|(?<bare>https?://[^\s<>"]*[^\s<>".,;:!?')\]*_])/#
        var html = ""
        var rest = line[...]
        while let match = rest.firstMatch(of: mark) {
            html += text(rest[..<match.range.lowerBound])
            if let code = match.output.code {
                html += escaped(String(code))
            } else if let address = match.output.bracketed ?? match.output.bare {
                html += anchor(String(address), text: escaped(String(address)))
            } else if let label = match.output.label, let target = match.output.target {
                let address = URL(string: String(target), relativeTo: page)?.absoluteURL
                let isWeb = address?.scheme == "https" || address?.scheme == "http"
                html += isWeb ? anchor(address?.absoluteString ?? "", text: text(label)) : text(label)
            }
            rest = rest[match.range.upperBound...]
        }
        return (html + text(rest)).trimmingCharacters(in: .whitespaces)
    }

    private static func anchor(_ address: String, text: String) -> String {
        "<a href=\"\(escaped(address))\">\(text)</a>"
    }

    /// Text without the marks of bold and italics. A bold mark can also be alone here, when the
    /// other one is after a link.
    private static func text(_ markdown: Substring) -> String {
        escaped(String(markdown)
            .replacing(#/(^|[^\\])(?:\*\*|~~)/#) { String($0.output.1) }
            .replacing(#/(^|[^\w*\\])\*([^\s*](?:[^*]*[^\s*])?)\*/#) { "\($0.output.1)\($0.output.2)" }
            .replacing(#/(^|[^\w\\])(__?)([^\s_](?:[^_]*[^\s_])?)\2(?!\w)/#) { "\($0.output.1)\($0.output.3)" }
            .replacing(#/\\([\\`*_{}\[\]()#+\-.!>~|])/#) { String($0.output.1) })
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
