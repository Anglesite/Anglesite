/// A command of the Windows app's menus (#569). The names, the order and the keys are those of
/// Windows' own apps, where the Mac's menus are Apple's (docs/windows-assed-app-spec.md, part 2).
///
/// Only commands that work are here, so a menu never has an item that does nothing.
public enum ShellCommand: String, CaseIterable, Sendable {
    // File
    case openSite, newWindow, showInExplorer, closeWindow, exit
    // View
    case showPages, nextArea, systemAppearance, lightAppearance, darkAppearance
    case zoomIn, zoomOut, actualSize
    // Site
    case back, forward, reload, openInBrowser, restartPreview
    // Help
    case website, about

    /// The words in the menu.
    public var title: String {
        switch self {
        case .openSite: "Open Site…"
        case .newWindow: "New Window"
        case .showInExplorer: "Show in File Explorer"
        case .closeWindow: "Close Window"
        case .exit: "Exit"
        case .showPages: "List of Pages"
        case .nextArea: "Go to Next Area"
        case .systemAppearance: "Same as Windows"
        case .lightAppearance: "Light"
        case .darkAppearance: "Dark"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .actualSize: "Actual Size"
        case .back: "Back"
        case .forward: "Forward"
        case .reload: "Reload Page"
        case .openInBrowser: "Open in Browser"
        case .restartPreview: "Restart Preview"
        case .website: "Anglesite Website"
        case .about: "About Anglesite"
        }
    }

    /// The letter that chooses the item in its open menu.
    public var accessKey: Character {
        switch self {
        case .openSite: "O"
        case .newWindow: "N"
        case .showInExplorer: "E"
        case .closeWindow: "C"
        case .exit: "X"
        case .showPages: "P"
        case .nextArea: "G"
        case .systemAppearance: "W"
        case .lightAppearance: "L"
        case .darkAppearance: "D"
        case .zoomIn: "I"
        case .zoomOut: "U"
        case .actualSize: "S"
        case .back: "B"
        case .forward: "F"
        case .reload: "R"
        case .openInBrowser: "O"
        case .restartPreview: "P"
        case .website: "W"
        case .about: "A"
        }
    }

    /// The keys that do it from anywhere in the window, the first one of which the menu shows.
    public var shortcuts: [Shortcut] {
        switch self {
        case .openSite: [.init(.letter("O"), .control)]
        case .newWindow: [.init(.letter("N"), [.control, .shift])]
        case .closeWindow: [.init(.letter("W"), .control)]
        case .nextArea: [.init(.f6)]
        case .zoomIn: [.init(.plus, .control)]
        case .zoomOut: [.init(.minus, .control)]
        case .actualSize: [.init(.zero, .control)]
        case .back: [.init(.left, .alt)]
        case .forward: [.init(.right, .alt)]
        case .reload: [.init(.f5), .init(.letter("R"), .control)]
        case .showInExplorer, .exit, .showPages, .systemAppearance, .lightAppearance, .darkAppearance,
             .openInBrowser, .restartPreview, .website, .about: []
        }
    }

    /// Whether the command can do something now.
    public func isEnabled(in state: ShellState) -> Bool {
        switch self {
        case .openSite, .newWindow, .closeWindow, .exit, .website, .about, .nextArea: true
        case .showInExplorer, .restartPreview, .showPages: state.hasSite
        case .back: state.isReady && state.canGoBack
        case .forward: state.isReady && state.canGoForward
        case .reload, .openInBrowser, .zoomIn, .zoomOut, .actualSize, .systemAppearance, .lightAppearance,
             .darkAppearance:
            state.isReady
        }
    }
}

/// What a window's commands depend on.
public struct ShellState: Equatable, Sendable {
    /// Whether the window has a site, with or without a preview.
    public var hasSite = false
    /// Whether the preview shows a page.
    public var isReady = false
    /// Whether the preview has a page before this one.
    public var canGoBack = false
    /// Whether the preview has a page after this one.
    public var canGoForward = false

    /// A window without a site.
    public init() {}
}

/// A key, with the keys that are held down.
public struct Shortcut: Hashable, Sendable {
    /// A key of the keyboard.
    public enum Key: Hashable, Sendable {
        /// A letter, as a capital one.
        case letter(Character)
        case zero, plus, minus, left, right, f5, f6
    }

    /// The keys that are held down.
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1)
        public static let shift = Modifiers(rawValue: 2)
        public static let alt = Modifiers(rawValue: 4)
    }

    public let key: Key
    public let modifiers: Modifiers

    public init(_ key: Key, _ modifiers: Modifiers = []) { (self.key, self.modifiers) = (key, modifiers) }

    /// The words for the menu, such as `Ctrl+Shift+N`.
    public var text: String {
        let held = [(Modifiers.control, "Ctrl"), (.alt, "Alt"), (.shift, "Shift")]
            .filter { modifiers.contains($0.0) }.map(\.1)
        return (held + [keyText]).joined(separator: "+")
    }

    /// The keys that type it, by Windows' own numbers
    /// (https://learn.microsoft.com/windows/win32/inputdev/virtual-key-codes). A page has the same ones in
    /// the `keyCode` of its `keydown` event. They follow the letters on the keyboard, where a page's `code`
    /// is the place of the key, and is empty for keys that another program presses.
    public var virtualKeys: [Int] {
        switch key {
        case .letter(let letter): [Int(letter.asciiValue ?? 0)]
        case .zero: [0x30, 0x60]
        case .plus: [0xBB, 0x6B]
        case .minus: [0xBD, 0x6D]
        case .left: [0x25]
        case .right: [0x27]
        case .f5: [0x74]
        case .f6: [0x75]
        }
    }

    private var keyText: String {
        switch key {
        case .letter(let letter): String(letter)
        case .zero: "0"
        case .plus: "Plus"
        case .minus: "Minus"
        case .left: "Left"
        case .right: "Right"
        case .f5: "F5"
        case .f6: "F6"
        }
    }
}

/// One menu of the menu bar.
public struct ShellMenu: Equatable, Sendable {
    /// An item of a menu.
    public enum Item: Equatable, Sendable {
        case command(ShellCommand)
        /// Commands of which one is chosen, with a mark at it.
        case choice([ShellCommand])
        case submenu(ShellMenu)
        /// The sites that were open last.
        case recentSites
        case separator
    }

    public let title: String
    /// The letter that opens the menu, with Alt.
    public let accessKey: Character
    public let items: [Item]

    /// The menu bar.
    public static let bar: [ShellMenu] = [
        ShellMenu(title: "File", accessKey: "F", items: [
            .command(.openSite),
            .submenu(ShellMenu(title: "Open Recent", accessKey: "R", items: [.recentSites])),
            .separator,
            .command(.newWindow), .command(.showInExplorer),
            .separator,
            .command(.closeWindow), .command(.exit),
        ]),
        ShellMenu(title: "View", accessKey: "V", items: [
            .command(.showPages), .command(.nextArea),
            .separator,
            .submenu(appearance),
            .separator,
            .command(.zoomIn), .command(.zoomOut), .command(.actualSize),
        ]),
        ShellMenu(title: "Site", accessKey: "S", items: [
            .command(.back), .command(.forward), .command(.reload),
            .separator,
            .command(.openInBrowser), .command(.restartPreview),
        ]),
        ShellMenu(title: "Help", accessKey: "H", items: [.command(.website), .separator, .command(.about)]),
    ]

    /// How the preview looks. It is in the command bar too, and never on the site.
    public static let appearance = ShellMenu(title: "Preview Appearance", accessKey: "A", items: [
        .choice([.systemAppearance, .lightAppearance, .darkAppearance])
    ])

    /// The commands of this menu and of the menus in it.
    public var commands: [ShellCommand] {
        items.flatMap { item -> [ShellCommand] in
            switch item {
            case .command(let command): [command]
            case .choice(let commands): commands
            case .submenu(let menu): menu.commands
            case .recentSites, .separator: []
            }
        }
    }
}
