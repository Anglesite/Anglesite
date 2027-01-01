/// A part of the text of a `<ruby>`, and the reading over it. An empty one shows nothing.
public struct RubyReading: Equatable, Sendable {
    public var text: String
    public var value: String

    public init(text: String, value: String) {
        self.text = text
        self.value = value
    }
}
