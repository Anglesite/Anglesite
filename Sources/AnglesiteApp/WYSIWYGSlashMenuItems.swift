import AnglesiteCore
import Foundation

/// The blocks that each site has (#2831), in the owner's language. `WYSIWYGBlockPalette` adds the site's
/// own ones.
enum WYSIWYGSlashMenuItems {
    /// The name of an HTML element, the same in every menu.
    static func title(of tag: String) -> String {
        switch tag {
        case "p": String(localized: "Paragraph")
        case "h1", "h2", "h3", "h4", "h5", "h6": String(localized: "Heading \(Int(tag.dropFirst()) ?? 1)")
        case "blockquote": String(localized: "Blockquote")
        case "pre": String(localized: "Preformatted Text")
        case "address": String(localized: "htmlElement.address", defaultValue: "Address", comment: "Format menu and block menus: the HTML element for the contact details of a person or a business.")
        case "ul": String(localized: "Unordered List", comment: "Format menu and block menus: the HTML element for a list with a dot before each item.")
        case "ol": String(localized: "Ordered List", comment: "Format menu and block menus: the HTML element for a list with a number before each item.")
        case "dl": String(localized: "Description List", comment: "Format menu and block menus: the HTML element for a list of terms, each with its description.")
        case "hr": String(localized: "Horizontal Rule")
        case "table": String(localized: "Table")
        case equationID: String(localized: "Equation", comment: "Metadata inspector: the kind of the selected element, a math formula.")
        default: tag
        }
    }

    /// The text types of the Format menu, in its order. A separator goes between the two groups.
    static let textTypes = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "address"]
    static let listTypes = ["ul", "ol", "dl"]

    /// What the choice of `tag` makes of a text that is `current` now. As in other Mac text editors, the
    /// choice of a list or a quote that is checked ends it.
    static func result(ofChoosing tag: String, current: String?) -> String {
        tag == current && (tag == "blockquote" || listTypes.contains(tag)) ? "p" : tag
    }

    /// The item that opens the Equation sheet. The sheet makes the formula, so the item has no block of its
    /// own to add.
    static let equationID = "math"

    /// The blocks of a text. A post, which is Markdown, has these only, and no equation where its format shows
    /// HTML tags as text.
    static var textItems: [WYSIWYGSlashMenuItem] {
        pageItems.filter { !["dl", "address"].contains($0.id) }
    }

    /// The blocks of a text on a page.
    static var pageItems: [WYSIWYGSlashMenuItem] {
        [
            item(
                "p", String(localized: "text, body", comment: "Block editor / menu: other words that find Paragraph. Give the words an owner may type in your language, with commas."),
                symbolName: "text.alignleft"),
            item(
                "h2", String(localized: "title, section", comment: "Block editor / menu: other words that find Heading 2. Give the words an owner may type in your language, with commas."),
                symbolName: "textformat.size.larger"),
            item(
                "h3", String(localized: "small heading, subheading, subtitle", comment: "Block editor / menu: other words that find Heading 3. Give the words an owner may type in your language, with commas."),
                symbolName: "textformat.size.smaller"),
            item(
                "ul", String(localized: "bulleted list, bullets, points", comment: "Block editor / menu: other words that find Unordered List. Give the words an owner may type in your language, with commas."),
                symbolName: "list.bullet", block: list("ul")),
            item(
                "ol", String(localized: "numbered list, steps", comment: "Block editor / menu: other words that find Ordered List. Give the words an owner may type in your language, with commas."),
                symbolName: "list.number", block: list("ol")),
            item(
                "dl", String(localized: "definition list, dictionary, glossary, terms", comment: "Block editor / menu: other words that find Description List. Give the words an owner may type in your language, with commas."),
                symbolName: "list.dash", block: .init(kind: .element, componentName: "dl", children: [
                    .init(kind: .text, componentName: "dt"), .init(kind: .text, componentName: "dd"),
                ])),
            item(
                "blockquote", String(localized: "quote, quotation, citation", comment: "Block editor / menu: other words that find Blockquote. Give the words an owner may type in your language, with commas."),
                symbolName: "text.quote",
                block: .init(kind: .element, componentName: "blockquote", children: [.init(kind: .text, componentName: "p")])),
            item(
                "pre", String(localized: "code block", comment: "Block editor / menu: other words that find Preformatted Text. Give the words an owner may type in your language, with commas."),
                symbolName: "curlybraces"),
            item(
                "address", String(localized: "contact, email, phone", comment: "Block editor / menu: other words that find Address. Give the words an owner may type in your language, with commas."),
                symbolName: "person.text.rectangle"),
            item(
                "hr", String(localized: "divider, line, separator", comment: "Block editor / menu: other words that find Horizontal Rule. Give the words an owner may type in your language, with commas."),
                symbolName: "minus", block: .init(kind: .element, componentName: "hr")),
            item(
                "table", String(localized: "rows, columns", comment: "Block editor / menu: other words that find Table. Give the words an owner may type in your language, with commas."),
                symbolName: "tablecells", block: table),
            item(
                equationID, String(localized: "math, formula, LaTeX", comment: "Block editor / menu: other words that find Equation. Give the words an owner may type in your language, with commas."),
                symbolName: "x.squareroot", block: .init(kind: .element, componentName: equationID)),
        ]
    }

    private static func item(
        _ tag: String, _ keywords: String, symbolName: String, block: WYSIWYGSlashMenuItem.Block? = nil
    ) -> WYSIWYGSlashMenuItem {
        WYSIWYGSlashMenuItem(
            id: tag, title: title(of: tag), keywords: words(keywords), symbolName: symbolName,
            block: block ?? .init(kind: .text, componentName: tag))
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
            id: "h\(level)", title: title(of: "h\(level)"), symbolName: "textformat.size",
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

    /// The words that the elements of the Insert menu start with.
    static var elementWords: WYSIWYGPageElement.Words {
        WYSIWYGPageElement.Words(
            details: String(localized: "Details"),
            open: String(localized: "Open"),
            close: String(localized: "Close"),
            navigation: String(localized: "Related pages", comment: "Insert menu: the name of a new navigation element, which a screen reader says. The owner can change it."),
            search: String(localized: "Search"),
            progress: String(localized: "Progress", comment: "Insert menu: the label of a new progress bar on the page. The owner can change it."),
            meter: String(localized: "Level", comment: "Insert menu: the label of a new meter on the page, a bar that shows an amount such as free seats. The owner can change it."))
    }

    private static func words(_ list: String) -> [String] {
        list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
