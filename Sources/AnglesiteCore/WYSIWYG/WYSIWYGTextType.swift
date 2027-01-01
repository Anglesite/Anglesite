/// The kinds of text that the Format menu can make of a block, by their HTML tags.
public enum WYSIWYGTextType {
    /// The text types of the Format menu, in its order. A separator goes between the two groups.
    public static let text = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "address"]
    public static let lists = ["ul", "ol", "dl"]

    /// The item that opens the Equation sheet. The sheet makes the formula, so the item has no block of its
    /// own to add.
    public static let equation = "math"

    /// What the choice of `tag` makes of a text that is `current` now. As in other text editors, the
    /// choice of a list or a quote that is checked ends it.
    public static func result(ofChoosing tag: String, current: String?) -> String {
        tag == current && (tag == "blockquote" || lists.contains(tag)) ? "p" : tag
    }
}
