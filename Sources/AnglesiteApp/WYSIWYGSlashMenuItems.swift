import AnglesiteCore
import Foundation

/// The blocks that each site has (#2831), in the owner's language. `WYSIWYGBlockPalette` adds the site's
/// own ones.
enum WYSIWYGSlashMenuItems {
    /// What a text can become, and be made back from: not a line, a table or code.
    static var turnIntoItems: [WYSIWYGSlashMenuItem] {
        textItems.filter { !["hr", "table", "pre"].contains($0.id) }
    }

    /// The blocks of a text. A post, which is Markdown, has these only.
    static var textItems: [WYSIWYGSlashMenuItem] {
        [
            WYSIWYGSlashMenuItem(
                id: "p", title: String(localized: "Paragraph"),
                keywords: words(String(localized: "text, body", comment: "Block editor / menu: other words that find Paragraph. Give the words an owner may type in your language, with commas.")),
                symbolName: "text.alignleft", block: .init(kind: .text, componentName: "p")),
            WYSIWYGSlashMenuItem(
                id: "h2", title: String(localized: "Heading"),
                keywords: words(String(localized: "title, section", comment: "Block editor / menu: other words that find Heading. Give the words an owner may type in your language, with commas.")),
                symbolName: "textformat.size.larger", block: .init(kind: .text, componentName: "h2")),
            WYSIWYGSlashMenuItem(
                id: "h3", title: String(localized: "Subheading", comment: "Block editor / menu: a smaller heading, under a Heading."),
                keywords: words(String(localized: "small heading, subtitle", comment: "Block editor / menu: other words that find Subheading. Give the words an owner may type in your language, with commas.")),
                symbolName: "textformat.size.smaller", block: .init(kind: .text, componentName: "h3")),
            WYSIWYGSlashMenuItem(
                id: "ul", title: String(localized: "Bulleted List", comment: "Block editor / menu: a list with a dot before each item."),
                keywords: words(String(localized: "bullets, points", comment: "Block editor / menu: other words that find Bulleted List. Give the words an owner may type in your language, with commas.")),
                symbolName: "list.bullet", block: list("ul")),
            WYSIWYGSlashMenuItem(
                id: "ol", title: String(localized: "Numbered List", comment: "Block editor / menu: a list with a number before each item."),
                keywords: words(String(localized: "ordered, steps", comment: "Block editor / menu: other words that find Numbered List. Give the words an owner may type in your language, with commas.")),
                symbolName: "list.number", block: list("ol")),
            WYSIWYGSlashMenuItem(
                id: "blockquote", title: String(localized: "Quote", comment: "Block editor / menu: a block for words that someone else said or wrote."),
                keywords: words(String(localized: "quotation, citation", comment: "Block editor / menu: other words that find Quote. Give the words an owner may type in your language, with commas.")),
                symbolName: "text.quote",
                block: .init(kind: .element, componentName: "blockquote", children: [.init(kind: .text, componentName: "p")])),
            WYSIWYGSlashMenuItem(
                id: "pre", title: String(localized: "Code Block", comment: "Block editor / menu: lines of computer code, shown as they are typed."),
                keywords: words(String(localized: "code, preformatted", comment: "Block editor / menu: other words that find Code Block. Give the words an owner may type in your language, with commas.")),
                symbolName: "curlybraces", block: .init(kind: .text, componentName: "pre")),
            WYSIWYGSlashMenuItem(
                id: "hr", title: String(localized: "Divider", comment: "Block editor / menu: a line across the page between two parts."),
                keywords: words(String(localized: "line, separator", comment: "Block editor / menu: other words that find Divider. Give the words an owner may type in your language, with commas.")),
                symbolName: "minus", block: .init(kind: .element, componentName: "hr")),
            WYSIWYGSlashMenuItem(
                id: "table", title: String(localized: "Table"),
                keywords: words(String(localized: "rows, columns", comment: "Block editor / menu: other words that find Table. Give the words an owner may type in your language, with commas.")),
                symbolName: "tablecells", block: table),
        ]
    }

    private static func list(_ tag: String) -> WYSIWYGSlashMenuItem.Block {
        .init(kind: .element, componentName: tag, children: [.init(kind: .text, componentName: "li")])
    }

    /// The page model reports a plain tag as an element. The engine pairs the new block with the one in
    /// the answer, so the two kinds must be the same.
    static var image: WYSIWYGSlashMenuItem {
        WYSIWYGSlashMenuItem(
            id: "img", title: String(localized: "Image"),
            keywords: words(String(localized: "picture, photo", comment: "Block editor / menu: other words that find Image. Give the words an owner may type in your language, with commas.")),
            symbolName: "photo", block: .init(kind: .element, componentName: "img"))
    }

    /// Insert ▸ Heading has all six levels. The other lists have the two that a page needs most.
    static func heading(_ level: Int) -> WYSIWYGSlashMenuItem {
        WYSIWYGSlashMenuItem(
            id: "h\(level)", title: String(localized: "Heading \(level)"), symbolName: "textformat.size",
            block: .init(kind: .text, componentName: "h\(level)"))
    }

    /// Two columns, with a row for their names and one empty row.
    private static var table: WYSIWYGSlashMenuItem.Block {
        func row(_ cell: String) -> WYSIWYGSlashMenuItem.Block {
            let cell = WYSIWYGSlashMenuItem.Block(kind: .text, componentName: cell)
            return .init(kind: .element, componentName: "tr", children: [cell, cell])
        }
        return .init(kind: .element, componentName: "table", children: [
            .init(kind: .element, componentName: "thead", children: [row("th")]),
            .init(kind: .element, componentName: "tbody", children: [row("td")]),
        ])
    }

    private static func words(_ list: String) -> [String] {
        list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
