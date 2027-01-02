import AnglesiteBridgeCore
import AnglesiteCore

/// The block editor's words in the shells that have no String Catalog yet. They are the Mac app's English
/// words.
public enum EditorWords {
    /// What the shared editor asks for (`WYSIWYGShell`). The engine shows its own English text.
    public static let shell = WYSIWYGShellWords(
        cut: "Cut", paste: "Paste", changeMicrodata: "Change Microdata", changeDrawing: "Change Drawing", form: "Form",
        elements: .init(
            details: "Details", open: "Open", close: "Close", navigation: "Related pages", search: "Search",
            progress: "Progress", meter: "Level"),
        engine: [:])

    /// The name of an HTML element, the same in every menu.
    public static func name(of tag: String) -> String {
        switch tag {
        case "p": "Paragraph"
        case "h1", "h2", "h3", "h4", "h5", "h6": "Heading \(tag.dropFirst())"
        case "blockquote": "Blockquote"
        case "pre": "Preformatted Text"
        case "address": "Address"
        case "ul": "Unordered List"
        case "ol": "Ordered List"
        case "dl": "Description List"
        case "hr": "Horizontal Rule"
        case "table": "Table"
        case "img": "Image"
        case WYSIWYGTextType.equation: "Equation"
        default: tag
        }
    }

    static func name(of element: WYSIWYGPageElement) -> String {
        switch element {
        case .article: "Article"
        case .section: "Section"
        case .aside: "Sidebar"
        case .header: "Header"
        case .footer: "Footer"
        case .hgroup: "Heading Group"
        case .nav: "Navigation"
        case .search: "Search"
        case .figure: "Figure"
        case .details: "Details & Summary"
        case .dialog: "Dialog"
        case .progress: "Progress Bar"
        case .meter: "Meter"
        }
    }

    static func name(of format: WYSIWYGTextBar.Format) -> String {
        switch format {
        case .strong: "Strong"
        case .em: "Emphasis"
        case .code: "Code"
        case .link: "Link"
        case .ins: "Inserted Text"
        case .del: "Deleted Text"
        case .u: "Underline"
        case .s: "Strikethrough"
        case .mark: "Marked Text"
        case .small: "Small"
        case .q: "Inline Quotation"
        case .cite: "Citation"
        case .dfn: "Definition"
        case .abbr: "Abbreviation"
        case .kbd: "Keyboard Input"
        case .samp: "Sample Output"
        case .var: "Variable"
        case .sup: "Superscript"
        case .sub: "Subscript"
        case .b: "Keywords"
        case .i: "Alternate Voice"
        case .bdi: "Isolate from the Text Around It"
        case .time: "Date or Time"
        case .ruby: "Ruby Annotation"
        case .bdoLeftToRight: "Force Left to Right"
        case .bdoRightToLeft: "Force Right to Left"
        }
    }

    /// What is wrong with a formula.
    public static func text(for problem: MathLaTeXProblem) -> String {
        switch problem {
        case .unknownCommand(let name): "Anglesite doesn't know \(name)."
        case .unknownEnvironment(let name): "Anglesite doesn't know the environment \(name)."
        case .missing(let what): "Something is missing: \(what)"
        case .incomplete: "The LaTeX isn't complete yet."
        case .misplaced(let what): "\(what) can't be here."
        case .tooDeep: "This has too many parts inside each other."
        }
    }

    /// The blocks that each page can have, with other words that find them in the `/` list.
    static let blocks: [WYSIWYGSlashMenuItem] = [
        ("p", ["text", "body"]), ("h2", ["title", "section"]), ("h3", ["small heading", "subheading", "subtitle"]),
        ("ul", ["bulleted list", "bullets", "points"]), ("ol", ["numbered list", "steps"]),
        ("dl", ["definition list", "dictionary", "glossary", "terms"]), ("blockquote", ["quote", "quotation", "citation"]),
        ("pre", ["code block"]), ("address", ["contact", "email", "phone"]), ("hr", ["divider", "line", "separator"]),
        ("table", ["rows", "columns"]), (WYSIWYGTextType.equation, ["math", "formula", "LaTeX"]),
    ].map { item($0.0, $0.1) }

    static let image = item("img", ["picture", "photo"])

    static func item(_ tag: String, _ keywords: [String] = []) -> WYSIWYGSlashMenuItem {
        // The name of a picture of Apple's has no use here.
        WYSIWYGSlashMenuItem(id: tag, title: name(of: tag), keywords: keywords, symbolName: "", block: .element(tag))
    }
}
