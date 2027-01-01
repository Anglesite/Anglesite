import Foundation

/// What the owner says about an image: its words, that it is decoration, or nothing yet.
///
/// The three are different in the page's source. `alt="…"` has the words, `alt=""` tells a screen
/// reader to skip the image, and no `alt` is an image that nobody has described: the checks find it.
public enum ImageDescription: Equatable, Sendable {
    case notWritten
    case decoration
    case words(String)

    /// Reads the `alt` of a block.
    public init(alt: PropValue?) {
        guard case .string(let text)? = alt else {
            self = .notWritten
            return
        }
        self = text.allSatisfy(\.isWhitespace) ? .decoration : .words(text)
    }

    /// What a text field holds. An empty one is not an answer, so it never makes an image decoration.
    public init(typed text: String) {
        self = text.allSatisfy(\.isWhitespace) ? .notWritten : .words(text)
    }

    /// The `alt` for `Op.setProp`; `.null` takes the attribute away.
    public var alt: PropValue {
        switch self {
        case .notWritten: .null
        case .decoration: .string("")
        case .words(let text): .string(text)
        }
    }
}
