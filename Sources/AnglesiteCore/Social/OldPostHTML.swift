import Foundation

/// Writes the text of an old post again as plain, valid HTML (#2693).
///
/// The site's build stops at a page with invalid HTML, and the page must not carry a script or a
/// style from a file. So nothing is copied: only the elements below are written, each one closed in
/// the right place, and of their attributes only a link's address. Text in any other element stays,
/// without the element.
enum OldPostHTML {
    private static let blocks: Set<String> = ["p", "blockquote", "pre", "ul", "ol", "li"]
    private static let inlines: Set<String> = ["a", "strong", "em", "del", "code"]
    private static let sameAs = [
        "b": "strong", "i": "em", "s": "del", "strike": "del", "div": "p",
        "h1": "p", "h2": "p", "h3": "p", "h4": "p", "h5": "p", "h6": "p",
    ]

    /// - Parameters:
    ///   - html: The post's `content`, as its server wrote it.
    ///   - link: The address to write for a link, or `nil` to keep only its text.
    static func clean(_ html: String, link: (URL) -> String?) -> String {
        var writer = Writer()
        var rest = html[...]
        while !rest.isEmpty {
            guard let open = rest.firstIndex(of: "<") else {
                writer.text(decode(rest))
                break
            }
            writer.text(decode(rest[..<open]))
            rest = rest[open...]
            guard let tag = rest.prefixMatch(of: #/<(\/?)([A-Za-z][A-Za-z0-9]*)((?:[^>"']|"[^"]*"|'[^']*')*)>/#) else {
                if rest.hasPrefix("<!--"), let end = rest.range(of: "-->") {
                    rest = rest[end.upperBound...]
                } else {
                    writer.text("<")
                    rest = rest.dropFirst()
                }
                continue
            }
            rest = rest[tag.range.upperBound...]
            let written = tag.output.2.lowercased()
            let name = sameAs[written] ?? written
            let closes = !tag.output.1.isEmpty
            if ["script", "style"].contains(name), !closes {
                let end = rest.range(of: "</\(name)", options: .caseInsensitive)?.lowerBound ?? rest.endIndex
                rest = rest[end...]
            } else if closes {
                writer.close(name)
            } else if name == "br" {
                writer.lineBreak()
            } else if name == "a" {
                let address = tag.output.3.firstMatch(of: #/(?i)\shref\s*=\s*(?:"([^"]*)"|'([^']*)')/#)
                    .flatMap { MastodonArchive.webAddress(decode($0.output.1 ?? $0.output.2 ?? "")) }
                if let target = address.flatMap(link) { writer.openLink(target) }
            } else if blocks.contains(name) {
                writer.openBlock(name)
            } else if inlines.contains(name) {
                writer.openInline(name)
            }
        }
        return writer.finished()
    }

    /// `text` for an element's content or a double-quoted attribute.
    static func escape(_ text: String) -> String {
        ContentScaffold.escapeAttr(text)
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func decode(_ text: Substring) -> String {
        text.contains("&") ? decodeHTMLEntities(text.replacingOccurrences(of: "&nbsp;", with: "\u{A0}")) : String(text)
    }

    /// `text` with each email address as a link. The check before a publish takes a bare address on a
    /// page for one that leaked, and a link for one that is there on purpose. An address with an `@`
    /// before it is a Fediverse handle.
    static func linkingEmail(_ text: String) -> String {
        replacingEmail(in: text, text: escape) { "<a href=\"mailto:\($0)\">\($0)</a>" }
    }

    /// `text` without its email addresses, for a place that can't have a link.
    static func withoutEmail(_ text: String) -> String {
        replacingEmail(in: text, text: { $0 }) { _ in "(email address)" }
    }

    private static func replacingEmail(
        in text: String, text other: (String) -> String, address replacement: (String) -> String
    ) -> String {
        var result = ""
        var rest = text[...]
        while let match = rest.firstMatch(of: #/(?<before>^|[^A-Za-z0-9._%+@-])(?<address>[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})/#) {
            result += other(String(rest[..<match.address.startIndex])) + replacement(String(match.address))
            rest = rest[match.range.upperBound...]
        }
        return result + other(String(rest))
    }

    /// Writes elements so that each one is closed, and is where HTML allows it.
    private struct Writer {
        private var html = ""
        private var open: [String] = []

        private var isInList: Bool { ["ul", "ol"].contains(open.last ?? "") }

        mutating func text(_ text: String) {
            guard !text.isEmpty else { return }
            if isInList {
                guard text.contains(where: { !$0.isWhitespace }) else { return }
                openBlock("li")
            }
            // A browser shows control characters as errors, and the build refuses them.
            let text = String(String.UnicodeScalarView(text.unicodeScalars.filter {
                $0.properties.generalCategory != .control || $0 == "\n" || $0 == "\t"
            }))
            html += open.contains("a") ? OldPostHTML.escape(text) : OldPostHTML.linkingEmail(text)
        }

        mutating func lineBreak() {
            if !isInList { html += "<br>" }
        }

        mutating func openInline(_ name: String) {
            if isInList { openBlock("li") }
            guard !open.contains(name) else { return }
            push(name)
        }

        mutating func openLink(_ address: String) {
            if isInList { openBlock("li") }
            close("a")
            push("a", attributes: " href=\"\(OldPostHTML.escape(address))\"")
        }

        mutating func openBlock(_ name: String) {
            // Only text can be in a paragraph or in an inline element, so those end here.
            if let first = open.firstIndex(where: { OldPostHTML.inlines.contains($0) || $0 == "p" || $0 == "pre" }) {
                pop(to: first)
            }
            if name == "li" {
                if let last = open.lastIndex(where: { ["li", "ul", "ol"].contains($0) }) {
                    pop(to: open[last] == "li" ? last : last + 1)
                }
                if !isInList { push("ul") }
            } else if isInList {
                push("li")
            }
            push(name)
        }

        mutating func close(_ name: String) {
            guard let index = open.lastIndex(of: name) else { return }
            pop(to: index)
        }

        mutating func finished() -> String {
            pop(to: 0)
            return html
        }

        private mutating func push(_ name: String, attributes: String = "") {
            open.append(name)
            html += "<\(name)\(attributes)>"
        }

        private mutating func pop(to count: Int) {
            while open.count > count { html += "</\(open.removeLast())>" }
        }
    }
}
