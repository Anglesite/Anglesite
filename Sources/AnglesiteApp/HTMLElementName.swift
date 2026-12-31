import Foundation

/// What Metadata calls the HTML element that is selected on the page. The tag stands beside it, so a
/// tag that has no name here still says what it is.
enum HTMLElementName {
    static func name(ofTag tag: String) -> String? {
        switch tag.lowercased() {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            Int(tag.dropFirst()).map { String(localized: "Heading \($0)") }
        case "p": String(localized: "Paragraph")
        case "ul": String(localized: "Bulleted List")
        case "ol": String(localized: "Numbered List")
        case "li": String(localized: "List Item")
        case "blockquote": String(localized: "Quote")
        case "pre": String(localized: "Code Block")
        case "hr": String(localized: "Divider")
        case "table": String(localized: "Table")
        case "img", "picture": String(localized: "Image")
        case "figure": String(localized: "Figure")
        case "figcaption", "caption": String(localized: "Caption", comment: "Metadata inspector: the kind of the selected element, words under a picture or table.")
        case "video": String(localized: "Video")
        case "audio": String(localized: "Audio")
        case "a": String(localized: "Link", comment: "Metadata inspector: the kind of the selected element, or the address that a link opens.")
        case "button": String(localized: "Button", comment: "Metadata inspector: the kind of the selected element.")
        case "form": String(localized: "Form")
        case "details": String(localized: "Details")
        case "section": String(localized: "Section")
        case "article": String(localized: "Article")
        case "aside": String(localized: "Sidebar")
        case "nav": String(localized: "Navigation")
        case "header": String(localized: "Header", comment: "Metadata inspector: the kind of the selected element, the top part of a page or section.")
        case "footer": String(localized: "Footer", comment: "Metadata inspector: the kind of the selected element, the last part of a page or section.")
        case "div": String(localized: "Group")
        default: nil
        }
    }
}
