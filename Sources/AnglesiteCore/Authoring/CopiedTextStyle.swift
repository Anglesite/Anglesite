/// What Format ▸ Font ▸ Copy Style copies: how a text looks, and not what it is. So it has the formats of
/// the Font menu and the alignment, but no heading, link, citation or writing direction.
public struct CopiedTextStyle: Codable, Equatable, Sendable {
    /// The formats, by the names of their HTML elements, such as `strong`.
    public var formats: [String]
    /// `left`, `center`, `right` or `justify`, or `nil` from a post, where Markdown has no alignment.
    public var align: String?

    public init(formats: [String], align: String? = nil) {
        self.formats = formats
        self.align = align
    }
}
