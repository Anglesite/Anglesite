import AnglesiteBridgeCore
import AnglesiteCore

/// A command of the Edit, Insert and Format menus (#569), which changes the page in the preview. They are
/// the Mac's commands with the names and the keys that Windows has for them.
public enum EditCommand: Hashable, Sendable {
    // Edit
    case undo, redo, cut, copy, paste, pasteText, delete, selectAll
    case duplicate, moveUp, moveDown, selectParent
    case find, findNext, findPrevious
    // Insert
    /// One of the blocks that each site has, by its tag.
    case insert(String)
    /// An element with what it needs, such as a section with its heading.
    case element(WYSIWYGPageElement)
    /// A block of the site's own, by the name of its component.
    case siteBlock(String)
    case image, lineBreak, wordBreak, equation
    // Format
    case format(WYSIWYGTextBar.Format)
    case dateOrTime, ruby, copyStyle, pasteStyle
    case align(WYSIWYGTextLayout.Alignment)
    case direction(WYSIWYGTextLayout.Direction)
    /// Makes another kind of text of the block, by its tag.
    case textType(String)
    case increaseLevel, decreaseLevel, addLink, removeLink

    /// The words in the menu.
    public var title: String {
        switch self {
        case .undo: "Undo"
        case .redo: "Redo"
        case .cut: "Cut"
        case .copy: "Copy"
        case .paste: "Paste"
        case .pasteText: "Paste Text Only"
        case .delete: "Delete"
        case .selectAll: "Select All"
        case .duplicate: "Duplicate"
        case .moveUp: "Move Up"
        case .moveDown: "Move Down"
        case .selectParent: "Select Parent Block"
        case .find: "Find…"
        case .findNext: "Find Next"
        case .findPrevious: "Find Previous"
        case .insert(let tag), .textType(let tag): EditorWords.name(of: tag)
        case .element(let element): EditorWords.name(of: element)
        case .siteBlock("VideoPlayer"): "Video"
        case .siteBlock("AudioPlayer"): "Audio"
        case .siteBlock("Gallery"): "Image Gallery"
        case .siteBlock(let component): component
        case .image: "Image…"
        case .lineBreak: "Line Break"
        case .wordBreak: "Line Break Opportunity"
        case .equation: "Equation…"
        case .format(let format): EditorWords.name(of: format)
        case .dateOrTime: "Date or Time…"
        case .ruby: "Ruby Annotation…"
        case .copyStyle: "Copy Style"
        case .pasteStyle: "Paste Style"
        case .align(.left): "Align Left"
        case .align(.center): "Align Center"
        case .align(.right): "Align Right"
        case .align(.justify): "Justify"
        case .direction(.leftToRight): "Left to Right"
        case .direction(.rightToLeft): "Right to Left"
        case .increaseLevel: "Increase List Level"
        case .decreaseLevel: "Decrease List Level"
        case .addLink: "Add Link…"
        case .removeLink: "Remove Link"
        }
    }

    /// What the menu says about an item that its name alone doesn't make clear.
    public var explanation: String? {
        switch self {
        case .format(.b):
            "Words to notice, such as product names, that aren't more important than the rest. It looks the same as Strong, which says that the words are important."
        case .format(.i):
            "Words of another kind, such as a term, a thought or another language. It looks the same as Emphasis, which changes how you say the sentence."
        case .format(.bdi):
            "For a name that can be in Arabic or Hebrew, so that it doesn't change the order of the words and numbers beside it."
        case .wordBreak: "A place where a long word can go on in the next line, only when the line is full."
        default: nil
        }
    }

    /// The keys that do it, the first one of which the menu shows.
    public var shortcuts: [Shortcut] {
        switch self {
        case .undo: [.init(.letter("Z"), .control)]
        case .redo: [.init(.letter("Y"), .control), .init(.letter("Z"), [.control, .shift])]
        case .cut: [.init(.letter("X"), .control)]
        case .copy: [.init(.letter("C"), .control)]
        case .paste: [.init(.letter("V"), .control)]
        case .pasteText: [.init(.letter("V"), [.control, .shift])]
        case .delete: [.init(.delete)]
        case .selectAll: [.init(.letter("A"), .control)]
        case .duplicate: [.init(.letter("D"), .control)]
        case .moveUp: [.init(.up, [.alt, .shift])]
        case .moveDown: [.init(.down, [.alt, .shift])]
        case .find: [.init(.letter("F"), .control)]
        case .findNext: [.init(.f3)]
        case .findPrevious: [.init(.f3, .shift)]
        case .equation: [.init(.equals, .alt)]
        case .format(.strong): [.init(.letter("B"), .control)]
        case .format(.em): [.init(.letter("I"), .control)]
        case .format(.u): [.init(.letter("U"), .control)]
        case .format(.mark): [.init(.letter("H"), [.control, .shift])]
        case .copyStyle: [.init(.letter("C"), [.control, .alt])]
        case .pasteStyle: [.init(.letter("V"), [.control, .alt])]
        case .align(.left): [.init(.letter("L"), [.control, .shift])]
        case .align(.center): [.init(.letter("E"), [.control, .shift])]
        case .align(.right): [.init(.letter("R"), [.control, .shift])]
        case .align(.justify): [.init(.letter("J"), [.control, .shift])]
        case .textType("p"): [.init(.digit(0), [.control, .alt])]
        case .textType("ol"): [.init(.digit(7), [.control, .shift])]
        case .textType("ul"): [.init(.digit(8), [.control, .shift])]
        case .textType(let tag):
            tag.first == "h" ? tag.last?.wholeNumberValue.map { [.init(.digit($0), [.control, .alt])] } ?? [] : []
        case .increaseLevel: [.init(.rightBracket, .control)]
        case .decreaseLevel: [.init(.leftBracket, .control)]
        case .addLink: [.init(.letter("K"), .control)]
        case .selectParent, .insert, .element, .siteBlock, .image, .lineBreak, .wordBreak, .format, .dateOrTime, .ruby,
             .direction, .removeLink:
            []
        }
    }

    /// Who does it when its keys come while a text is being edited.
    public enum KeyUse: Sendable {
        /// The app, also outside of the page.
        case window
        /// The app, when the page has the keyboard.
        case page
        /// The browser while a text is being edited, and the app for a whole block.
        case block
        /// The browser, always.
        case browser
    }

    /// Who does it when its keys come.
    public var keyUse: KeyUse {
        switch self {
        case .undo, .redo, .find, .findNext, .findPrevious: .window
        case .cut, .copy, .paste, .delete: .block
        case .pasteText, .selectAll: .browser
        default: .page
        }
    }

    /// A command's name for the page's script.
    public var id: String { "\(self)" }
    /// The command with this name, from the menus.
    public init?(id: String) {
        guard let command = Self.byID[id] else { return nil }
        self = command
    }
    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    /// All commands of the menus.
    public static let all = ShellMenu.bar.flatMap(\.editCommands)
}
