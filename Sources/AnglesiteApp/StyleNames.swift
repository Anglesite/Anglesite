import Foundation
import AnglesiteCore

/// The words that the Style tab has for CSS: a plain name for each property that most pages use, and one
/// line for each section. All other properties show their name in CSS.
enum StyleNames {
    /// The properties that show without a value, in the order that they show. Three of four declarations
    /// in Anglesite's own templates are for one of these, or for a part of one.
    static var usual: [String] { usualNames.map(\.css) }

    /// The plain name of a property, or its name in CSS.
    static func title(of property: String) -> String { titles[property] ?? property }

    /// The name of a property under its shorthand: "top" for `padding-top` under `padding`.
    static func title(of property: String, in shorthand: String) -> String {
        property.hasPrefix(shorthand + "-") ? String(property.dropFirst(shorthand.count + 1)).replacing("-", with: " ") : title(of: property)
    }

    private static let titles = Dictionary(uniqueKeysWithValues: usualNames.map { ($0.css, $0.title) })
    private static let usualNames: [(css: String, title: String)] = [
        ("display", String(localized: "Layout", comment: "Style tab: the CSS property display")),
        ("visibility", String(localized: "Visibility", comment: "Style tab: the CSS property visibility")),
        ("width", String(localized: "Width", comment: "Style tab: the CSS property width")),
        ("height", String(localized: "Height", comment: "Style tab: the CSS property height")),
        ("min-width", String(localized: "Minimum width", comment: "Style tab: the CSS property min-width")),
        ("max-width", String(localized: "Maximum width", comment: "Style tab: the CSS property max-width")),
        ("min-height", String(localized: "Minimum height", comment: "Style tab: the CSS property min-height")),
        ("max-height", String(localized: "Maximum height", comment: "Style tab: the CSS property max-height")),
        ("aspect-ratio", String(localized: "Proportions", comment: "Style tab: the CSS property aspect-ratio")),
        ("padding", String(localized: "Inner space", comment: "Style tab: the CSS property padding")),
        ("margin", String(localized: "Outer space", comment: "Style tab: the CSS property margin")),
        ("flex-direction", String(localized: "Direction", comment: "Style tab: the CSS property flex-direction")),
        ("flex-wrap", String(localized: "Line wrap", comment: "Style tab: the CSS property flex-wrap")),
        ("flex", String(localized: "Flexibility", comment: "Style tab: the CSS property flex")),
        ("grid-template-columns", String(localized: "Columns", comment: "Style tab: the CSS property grid-template-columns")),
        ("grid-template-rows", String(localized: "Rows", comment: "Style tab: the CSS property grid-template-rows")),
        ("gap", String(localized: "Space between items", comment: "Style tab: the CSS property gap")),
        ("align-items", String(localized: "Align items", comment: "Style tab: the CSS property align-items")),
        ("justify-content", String(localized: "Distribute items", comment: "Style tab: the CSS property justify-content")),
        ("position", String(localized: "Position", comment: "Style tab: the CSS property position")),
        ("inset", String(localized: "Distance from edges", comment: "Style tab: the CSS property inset")),
        ("z-index", String(localized: "Stacking order", comment: "Style tab: the CSS property z-index")),
        ("font-family", String(localized: "Font", comment: "Style tab: the CSS property font-family")),
        ("font-size", String(localized: "Text size", comment: "Style tab: the CSS property font-size")),
        ("font-weight", String(localized: "Weight", comment: "Style tab: the CSS property font-weight")),
        ("font-style", String(localized: "Italic", comment: "Style tab: the CSS property font-style")),
        ("line-height", String(localized: "Line height", comment: "Style tab: the CSS property line-height")),
        ("text-align", String(localized: "Alignment", comment: "Style tab: the CSS property text-align")),
        ("text-transform", String(localized: "Letter case", comment: "Style tab: the CSS property text-transform")),
        ("letter-spacing", String(localized: "Letter spacing", comment: "Style tab: the CSS property letter-spacing")),
        ("text-wrap", String(localized: "Text wrap", comment: "Style tab: the CSS property text-wrap")),
        ("text-decoration", String(localized: "Underline", comment: "Style tab: the CSS property text-decoration")),
        ("color", String(localized: "Text color", comment: "Style tab: the CSS property color")),
        ("opacity", String(localized: "Opacity", comment: "Style tab: the CSS property opacity")),
        ("background", String(localized: "Background", comment: "Style tab: the CSS property background")),
        ("border", String(localized: "Border", comment: "Style tab: the CSS property border")),
        ("border-radius", String(localized: "Rounded corners", comment: "Style tab: the CSS property border-radius")),
        ("box-shadow", String(localized: "Shadow", comment: "Style tab: the CSS property box-shadow")),
        ("overflow", String(localized: "Content that does not fit", comment: "Style tab: the CSS property overflow")),
        ("object-fit", String(localized: "Picture fit", comment: "Style tab: the CSS property object-fit")),
        ("filter", String(localized: "Filter", comment: "Style tab: the CSS property filter")),
        ("mix-blend-mode", String(localized: "Blend", comment: "Style tab: the CSS property mix-blend-mode")),
        ("rotate", String(localized: "Rotation", comment: "Style tab: the CSS property rotate")),
        ("scale", String(localized: "Scale", comment: "Style tab: the CSS property scale")),
        ("translate", String(localized: "Shift", comment: "Style tab: the CSS property translate")),
        ("cursor", String(localized: "Pointer", comment: "Style tab: the CSS property cursor")),
    ]

    /// A plain name for when a style applies, or the condition as it is in CSS.
    static func title(of condition: StyleCondition) -> String {
        switch condition {
        case .always: String(localized: "Always", comment: "Style tab: a style with no condition")
        case .dark: String(localized: "In dark mode", comment: "Style tab: when a style applies")
        case .wide: String(localized: "In a wide window", comment: "Style tab: when a style applies")
        default:
            switch (condition.atRules.isEmpty, condition.state) {
            case (true, "hover"): String(localized: "Pointer over it", comment: "Style tab: when a style applies")
            case (true, "focus-visible"): String(localized: "Selected with the keyboard", comment: "Style tab: when a style applies")
            case (true, "active"): String(localized: "While it is clicked", comment: "Style tab: when a style applies")
            default: condition.id
            }
        }
    }

    /// Where a value comes from, in a few words.
    static func source(of entry: StyleCascade.Entry) -> String {
        guard let rule = entry.rule else { return String(localized: "the element's own style attribute", comment: "Style tab: where a value comes from") }
        guard let file = rule.file?.split(separator: "/").last else { return rule.readableSelector }
        let place = rule.layerName.map { "\(file) (@layer \($0))" } ?? String(file)
        return String(localized: "\(rule.readableSelector) in \(place)", comment: "Style tab: where a value comes from: a selector in a file")
    }

    /// Why a value loses to the first one.
    static func explanation(of reason: StyleCascade.Reason) -> String {
        switch reason {
        case .inheritance: String(localized: "It is from an element further out.", comment: "Style tab: why a value has no effect")
        case .importance: String(localized: "The first one has !important.", comment: "Style tab: why a value has no effect")
        case .styleAttribute: String(localized: "The first one is on the element itself.", comment: "Style tab: why a value has no effect")
        case .layer: String(localized: "Its layer is weaker.", comment: "Style tab: why a value has no effect")
        case .specificity: String(localized: "Its selector is less specific.", comment: "Style tab: why a value has no effect")
        case .order: String(localized: "It comes earlier on the page.", comment: "Style tab: why a value has no effect")
        }
    }

    /// One plain line about a section, for its CSS module. `nil` for a module that few pages use.
    static func summary(ofSection module: String) -> String? { summaries[module] }

    private static let summaries: [String: String] = [
        "css-display": String(localized: "How the element and the things in it are placed", comment: "Style tab: the section for the CSS module css-display"),
        "css-sizing": String(localized: "Width and height", comment: "Style tab: the section for the CSS module css-sizing"),
        "css-box": String(localized: "Space inside and outside the border", comment: "Style tab: the section for the CSS module css-box"),
        "css-flexbox": String(localized: "Things in a row or a column", comment: "Style tab: the section for the CSS module css-flexbox"),
        "css-grid": String(localized: "Things in columns and rows", comment: "Style tab: the section for the CSS module css-grid"),
        "css-gaps": String(localized: "Space between the things in it", comment: "Style tab: the section for the CSS module css-gaps"),
        "css-align": String(localized: "Where the things in it go", comment: "Style tab: the section for the CSS module css-align"),
        "css-position": String(localized: "Out of the normal flow of the page", comment: "Style tab: the section for the CSS module css-position"),
        "css-fonts": String(localized: "The letters", comment: "Style tab: the section for the CSS module css-fonts"),
        "css-inline": String(localized: "The height of a line", comment: "Style tab: the section for the CSS module css-inline"),
        "css-text": String(localized: "The lines of text", comment: "Style tab: the section for the CSS module css-text"),
        "css-text-decor": String(localized: "Lines under and through text", comment: "Style tab: the section for the CSS module css-text-decor"),
        "css-color": String(localized: "Text color and opacity", comment: "Style tab: the section for the CSS module css-color"),
        "css-backgrounds": String(localized: "What is behind the content", comment: "Style tab: the section for the CSS module css-backgrounds"),
        "css-borders": String(localized: "The edge, its corners and its shadow", comment: "Style tab: the section for the CSS module css-borders"),
        "css-overflow": String(localized: "When the content does not fit", comment: "Style tab: the section for the CSS module css-overflow"),
        "css-images": String(localized: "Pictures in their frame", comment: "Style tab: the section for the CSS module css-images"),
        "filter-effects": String(localized: "Blur, contrast and other effects", comment: "Style tab: the section for the CSS module filter-effects"),
        "compositing": String(localized: "How it mixes with what is behind it", comment: "Style tab: the section for the CSS module compositing"),
        "css-transforms": String(localized: "Turn, scale and shift", comment: "Style tab: the section for the CSS module css-transforms"),
        "css-transitions": String(localized: "Smooth changes", comment: "Style tab: the section for the CSS module css-transitions"),
        "css-animations": String(localized: "Movement", comment: "Style tab: the section for the CSS module css-animations"),
        "css-ui": String(localized: "The pointer and the outline", comment: "Style tab: the section for the CSS module css-ui"),
        "css-masking": String(localized: "Cut to a shape", comment: "Style tab: the section for the CSS module css-masking"),
        "css-lists": String(localized: "Bullets and numbers", comment: "Style tab: the section for the CSS module css-lists"),
        "css-content": String(localized: "Text that the style adds", comment: "Style tab: the section for the CSS module css-content"),
        "css-multicol": String(localized: "Text in columns", comment: "Style tab: the section for the CSS module css-multicol"),
    ]
}
