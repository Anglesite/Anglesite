import Foundation

/// What Metadata and the chat call the HTML element that is selected on the page: the name that it has in the Format
/// menu, where it is there. The tag stands beside it, so a tag that has no name here still says what it is.
enum HTMLElementName {
    static func name(ofTag tag: String) -> String? {
        let tag = tag.lowercased()
        return switch tag {
        case "p", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "address", "ul", "ol", "dl", "hr", "table":
            WYSIWYGSlashMenuItems.title(of: tag)
        case "li", "dt", "dd": String(localized: "List Item")
        case "img", "picture", "svg": String(localized: "Image")
        case "figure": String(localized: "Figure")
        case "figcaption", "caption": String(localized: "Caption", comment: "Metadata inspector: the kind of the selected element, words under a picture or table.")
        case "video": String(localized: "Video")
        case "audio": String(localized: "Audio")
        case "a": String(localized: "Link", comment: "Metadata inspector: the kind of the selected element, or the address that a link opens.")
        case "button": String(localized: "Button", comment: "Metadata inspector: the kind of the selected element.")
        case "form": String(localized: "Form")
        case "details": String(localized: "Details")
        case "section", "main": String(localized: "Section")
        case "article": String(localized: "Article")
        case "aside": String(localized: "Sidebar")
        case "nav": String(localized: "Navigation")
        case "header": String(localized: "Header", comment: "Metadata inspector: the kind of the selected element, the top part of a page or section.")
        case "footer": String(localized: "Footer", comment: "Metadata inspector: the kind of the selected element, the last part of a page or section.")
        case "hgroup": String(localized: "Heading Group", comment: "Insert menu and Metadata inspector: the HTML element for a heading and the line under it.")
        case "search": String(localized: "Search")
        case "dialog": String(localized: "Dialog")
        case "summary": String(localized: "Summary", comment: "Metadata inspector: the kind of the selected element, the line that a visitor clicks to see the details.")
        case "progress": String(localized: "Progress Bar", comment: "Insert menu and Metadata inspector: the HTML element for how much of a task is done.")
        case "meter": String(localized: "Meter", comment: "Insert menu and Metadata inspector: the HTML element for an amount in a known range, such as free seats.")
        case "math": String(localized: "Equation", comment: "Metadata inspector: the kind of the selected element, a math formula.")
        case "div": String(localized: "Group")
        case "span": String(localized: "Text")
        case "code": String(localized: "Code")
        default: nil
        }
    }
}
