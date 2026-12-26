import AnglesiteCore
import Foundation

/// The blocks in the block editor's `/` menu (#2831): the text blocks, which the page can show at once,
/// then the same components as the Insert menu.
enum WYSIWYGSlashMenuItems {
    static func all(palette: [WYSIWYGBlockPaletteEntry]) -> [WYSIWYGSlashMenuItem] {
        textItems + palette.filter { $0.kind != .text }.map(item(for:))
    }

    /// What a text can become: the text blocks, without the line.
    static var turnIntoItems: [WYSIWYGSlashMenuItem] {
        textItems.filter { $0.id != "hr" }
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
                id: "hr", title: String(localized: "Divider", comment: "Block editor / menu: a line across the page between two parts."),
                keywords: words(String(localized: "line, separator", comment: "Block editor / menu: other words that find Divider. Give the words an owner may type in your language, with commas.")),
                symbolName: "minus", block: .init(kind: .element, componentName: "hr")),
        ]
    }

    private static func list(_ tag: String) -> WYSIWYGSlashMenuItem.Block {
        .init(kind: .element, componentName: tag, children: [.init(kind: .text, componentName: "li")])
    }

    private static func item(for entry: WYSIWYGBlockPaletteEntry) -> WYSIWYGSlashMenuItem {
        let isPicture = entry.componentName == "img"
        return WYSIWYGSlashMenuItem(
            id: entry.componentName, title: entry.displayName,
            keywords: isPicture
                ? words(String(localized: "picture, photo", comment: "Block editor / menu: other words that find Image. Give the words an owner may type in your language, with commas."))
                : [],
            symbolName: isPicture ? "photo" : "square.on.square",
            // The page model reports a plain tag as an element. The engine pairs the new block with
            // the one in the answer, so the two kinds must be the same.
            block: .init(
                kind: entry.manifestName == nil ? .element : entry.kind, componentName: entry.componentName,
                manifestName: entry.manifestName))
    }

    private static func words(_ list: String) -> [String] {
        list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
