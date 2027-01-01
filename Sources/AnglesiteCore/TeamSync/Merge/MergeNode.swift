import Foundation

/// A part of a text file that the merge handles as one thing: a paragraph, a list item, a setting, a
/// color, or an element that holds others. A file is a tree of these, and the tree written out is
/// the file again, character for character.
struct MergeNode: Sendable {
    /// What a node is made of.
    enum Content: Sendable {
        /// A part that is never divided. When two people change it, they get a question.
        case whole
        /// A part that holds others. `open` and `close` are the text before the first child and
        /// after the last one.
        case group(open: String, children: [MergeNode], close: String, rule: MergeGroupRule)
    }

    /// What kind of part this is, where the text between two parts depends on it.
    enum Kind: Sendable {
        case plain
        /// An item of a Markdown list: the next item can follow on the next line.
        case listItem
        /// A CSS declaration, which needs a `;` before the next part.
        case declaration
        /// An `import` line. Two people who each add one both keep it.
        case importLine
    }

    /// The part's name among its siblings, such as a field's or a color's. `nil` for a part that is
    /// known only by its text.
    var key: String?
    var kind: Kind
    var content: Content
    /// The part's whole text.
    let text: String
    /// The text between this part and the next one. Empty for the last part.
    var gap: String

    init(_ text: String, key: String? = nil, kind: Kind = .plain, gap: String = "") {
        self.key = key
        self.kind = kind
        self.content = .whole
        self.text = text
        self.gap = gap
    }

    init(
        open: String, children: [MergeNode], close: String, rule: MergeGroupRule, key: String? = nil,
        kind: Kind = .plain, gap: String = ""
    ) {
        self.key = key
        self.kind = kind
        self.content = .group(open: open, children: children, close: close, rule: rule)
        self.text = open + children.map { $0.text + $0.gap }.joined() + close
        self.gap = gap
    }

    /// Gives parts with the same key a number each, so that a key names one part.
    static func numberingKeys(_ nodes: [MergeNode]) -> [MergeNode] {
        var counts: [String: Int] = [:]
        return nodes.map { node in
            guard let key = node.key else { return node }
            let count = counts[key, default: 0] + 1
            counts[key] = count
            var node = node
            if count > 1 { node.key = "\(key)#\(count)" }
            return node
        }
    }
}

/// How the parts of one group go together.
enum MergeGroupRule: Sendable, Equatable {
    /// Markdown blocks: an empty line between two of them, or one line end between list items.
    case markdown
    /// HTML elements and the text between them.
    case markup
    /// One field or setting on a line.
    case fields
    /// Lines of code. Changes to lines that touch are one question, because lines of code depend on
    /// each other.
    case lines
    /// Values of a JSON object or array, with a comma between them.
    case members
    /// CSS rules and declarations.
    case style

    /// Whether `gap` can stand between `first` and `second`.
    func accepts(_ gap: String, between first: MergeNode.Kind, and second: MergeNode.Kind) -> Bool {
        switch self {
        case .markdown: gap.utf8.count { $0 == UInt8(ascii: "\n") } >= (first == .listItem && second == .listItem ? 1 : 2)
        case .markup: !gap.isEmpty
        case .fields, .lines: gap.contains("\n")
        case .members: gap.contains(",")
        case .style: first == .declaration ? gap.contains(";") : !gap.isEmpty
        }
    }

    /// The text to put between two parts when no version of the file shows one.
    func standardGap(between first: MergeNode.Kind, and second: MergeNode.Kind) -> String {
        switch self {
        case .markdown: first == .listItem && second == .listItem ? "\n" : "\n\n"
        case .markup, .fields, .lines: "\n"
        case .members: ", "
        case .style: first == .declaration ? ";\n" : "\n"
        }
    }
}
