import AnglesiteCore
import Foundation

/// The words of the Style tab in the shells that have no String Catalog yet. They are the Mac app's English
/// words (`StyleNames`, `StyleSectionsView`), and a test compares them.
public enum StyleWords {
    /// The properties that show without a value, in the order that they show.
    public static var usual: [String] { usualNames.map(\.css) }

    /// The plain name of a property, or its name in CSS.
    public static func title(of property: String) -> String { titles[property] ?? property }

    /// The name of a row, which can be a part of a shorthand: "top" for `padding-top` under `padding`.
    public static func title(of row: StyleRow, in shorthand: String?) -> String {
        guard let shorthand, row.id.hasPrefix(shorthand + "-") else { return title(of: row.id) }
        return String(row.id.dropFirst(shorthand.count + 1)).replacing("-", with: " ")
    }

    private static let titles = Dictionary(uniqueKeysWithValues: usualNames.map { ($0.css, $0.title) })
    static let usualNames: [(css: String, title: String)] = [
        ("display", "Layout"), ("visibility", "Visibility"), ("width", "Width"), ("height", "Height"),
        ("min-width", "Minimum width"), ("max-width", "Maximum width"), ("min-height", "Minimum height"),
        ("max-height", "Maximum height"), ("aspect-ratio", "Proportions"), ("padding", "Inner space"), ("margin", "Outer space"),
        ("flex-direction", "Direction"), ("flex-wrap", "Line wrap"), ("flex", "Flexibility"), ("grid-template-columns", "Columns"),
        ("grid-template-rows", "Rows"), ("gap", "Space between items"), ("align-items", "Align items"),
        ("justify-content", "Distribute items"), ("position", "Position"), ("inset", "Distance from edges"),
        ("z-index", "Stacking order"), ("font-family", "Font"), ("font-size", "Text size"), ("font-weight", "Weight"),
        ("font-style", "Italic"), ("line-height", "Line height"), ("text-align", "Alignment"), ("text-transform", "Letter case"),
        ("letter-spacing", "Letter spacing"), ("text-wrap", "Text wrap"), ("text-decoration", "Underline"), ("color", "Text color"),
        ("opacity", "Opacity"), ("background", "Background"), ("border", "Border"), ("border-radius", "Rounded corners"),
        ("box-shadow", "Shadow"), ("overflow", "Content that does not fit"), ("object-fit", "Picture fit"), ("filter", "Filter"),
        ("mix-blend-mode", "Blend"), ("rotate", "Rotation"), ("scale", "Scale"), ("translate", "Shift"), ("cursor", "Pointer"),
    ]

    /// A plain name for when a style applies, or the condition as it is in CSS.
    public static func title(of condition: StyleCondition) -> String {
        switch condition {
        case .always: "Always"
        case .dark: "In dark mode"
        case .wide: "In a wide window"
        default:
            switch (condition.atRules.isEmpty, condition.state) {
            case (true, "hover"): "Pointer over it"
            case (true, "focus-visible"): "Selected with the keyboard"
            case (true, "active"): "While it is clicked"
            default: condition.id
            }
        }
    }

    /// One plain line about a section. `nil` for one that few pages use.
    public static func summary(of section: StyleSection) -> String? { summaries[section.id] }

    static let summaries: [String: String] = [
        "css-display": "How the element and the things in it are placed", "css-sizing": "Width and height",
        "css-box": "Space inside and outside the border", "css-flexbox": "Things in a row or a column",
        "css-grid": "Things in columns and rows", "css-gaps": "Space between the things in it",
        "css-align": "Where the things in it go", "css-position": "Out of the normal flow of the page", "css-fonts": "The letters",
        "css-inline": "The height of a line", "css-text": "The lines of text", "css-text-decor": "Lines under and through text",
        "css-color": "Text color and opacity", "css-backgrounds": "What is behind the content",
        "css-borders": "The edge, its corners and its shadow", "css-overflow": "When the content does not fit",
        "css-images": "Pictures in their frame", "filter-effects": "Blur, contrast and other effects",
        "compositing": "How it mixes with what is behind it", "css-transforms": "Turn, scale and shift",
        "css-transitions": "Smooth changes", "css-animations": "Movement", "css-ui": "The pointer and the outline",
        "css-masking": "Cut to a shape", "css-lists": "Bullets and numbers", "css-content": "Text that the style adds",
        "css-multicol": "Text in columns",
    ]

    /// What the button next to a value says: the value, or its kind when a field has the value. For a
    /// property that the element does not set, what it has now.
    public static func value(of row: StyleRow, among siteValues: [StyleSiteValue], asText: Bool) -> String {
        switch row.control {
        case _ where asText: "CSS"
        case .keyword(nil): row.parts.contains(where: \.isSet) ? "Different sides" : row.effective ?? "–"
        case .keyword(let word?): word
        case .measure(_, let unit): unit.isEmpty ? "Number" : unit
        case .color: "Color"
        case .siteValue(let css): siteValues.first { $0.css == css }.map(name(of:)) ?? css
        case .text: "CSS"
        }
    }

    /// "text muted", or "spacing × 4" for a step of the spacing unit.
    public static func name(of value: StyleSiteValue) -> String { value.step.map { "spacing × \($0)" } ?? value.title }

    /// Where the value of a row comes from, when that is not the style that shows. Empty otherwise.
    ///
    /// - Parameters:
    ///   - row: The property.
    ///   - page: The file of the page in the site.
    ///   - marker: The class that only the selected element has.
    public static func source(of row: StyleRow, page: String, marker: String?) -> String {
        guard let winner = row.competitors.first, row.value == nil || row.isBeaten else { return "" }
        let place = switch winner.place(page: page, marker: marker) {
        case .attribute: "the element's own style attribute"
        case .element: "another style of this element"
        case .theme: "the theme"
        case .site: "the site"
        case .page: "this page"
        case .design: "the site's design"
        case .part(let name): "the \(name) part of the site"
        }
        if row.isBeaten { return "No effect here: \(place) has \(winner.value)" }
        return winner.distance > 0 ? "Inherited from \(place)" : "From \(place)"
    }

    /// The properties that the search field finds, by their plain names too.
    public static func search(_ words: String, in catalog: CSSPropertyCatalog, _ support: StyleSupport) -> [CSSProperty] {
        let named = usual.filter { title(of: $0).range(of: words, options: .caseInsensitive) != nil }.compactMap { catalog[$0] }
        let found = named + catalog.search(words).filter { !named.contains($0) }
        return Array(found.filter(support.has).prefix(20))
    }
}
