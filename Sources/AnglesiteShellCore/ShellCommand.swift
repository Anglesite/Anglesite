/// A command of the Windows app's menus (#569). The names, the order and the keys are those of
/// Windows' own apps, where the Mac's menus are Apple's (docs/windows-assed-app-spec.md, part 2).
///
/// Only commands that work are here, so a menu never has an item that does nothing.
public enum ShellCommand: String, CaseIterable, Sendable {
    // File
    case newPage, newPost, openSite, joinSite, newWindow, showInExplorer, closeWindow, exit
    // View
    case showPages, showSettings, nextArea, systemAppearance, lightAppearance, darkAppearance
    case zoomIn, zoomOut, actualSize
    // Site
    case editPage, duplicatePage, deletePage, designSettings, publish, back, forward, reload, openInBrowser, restartPreview
    // Help
    case website, about

    /// The words in the menu.
    public var title: String {
        switch self {
        case .newPage: "New Page…"
        case .newPost: "New Post…"
        case .openSite: "Open Site…"
        case .joinSite: "Join a Site…"
        case .newWindow: "New Window"
        case .showInExplorer: "Show in File Explorer"
        case .closeWindow: "Close Window"
        case .exit: "Exit"
        case .showPages: "List of Pages"
        case .showSettings: "Settings of the Page"
        case .nextArea: "Go to Next Area"
        case .systemAppearance: "Same as Windows"
        case .lightAppearance: "Light"
        case .darkAppearance: "Dark"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .actualSize: "Actual Size"
        case .editPage: "Edit Page"
        case .duplicatePage: "Duplicate Page"
        case .deletePage: "Delete Page…"
        case .designSettings: "Design Settings…"
        case .publish: "Publish Site…"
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
        case .newPage: "P"
        case .newPost: "T"
        case .openSite: "O"
        case .joinSite: "J"
        case .newWindow: "N"
        case .showInExplorer: "E"
        case .closeWindow: "C"
        case .exit: "X"
        case .showPages: "P"
        case .showSettings: "T"
        case .nextArea: "G"
        case .systemAppearance: "W"
        case .lightAppearance: "L"
        case .darkAppearance: "D"
        case .zoomIn: "I"
        case .zoomOut: "U"
        case .actualSize: "S"
        case .editPage: "E"
        case .duplicatePage: "D"
        case .deletePage: "L"
        case .designSettings: "S"
        case .publish: "U"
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
        case .newPage: [.init(.letter("N"), .control)]
        case .openSite: [.init(.letter("O"), .control)]
        case .newWindow: [.init(.letter("N"), [.control, .shift])]
        case .closeWindow: [.init(.letter("W"), .control)]
        case .showSettings: [.init(.enter, .alt)]
        case .nextArea: [.init(.f6)]
        case .zoomIn: [.init(.plus, .control)]
        case .zoomOut: [.init(.minus, .control)]
        case .actualSize: [.init(.digit(0), .control)]
        case .back: [.init(.left, .alt)]
        case .forward: [.init(.right, .alt)]
        case .reload: [.init(.f5), .init(.letter("R"), .control)]
        case .publish: [.init(.letter("P"), [.control, .shift])]
        case .newPost, .joinSite, .showInExplorer, .exit, .showPages, .systemAppearance, .lightAppearance, .darkAppearance,
             .editPage, .duplicatePage, .deletePage, .designSettings, .openInBrowser, .restartPreview, .website, .about: []
        }
    }

    /// Whether the command can do something now.
    public func isEnabled(in state: ShellState) -> Bool {
        switch self {
        case .openSite, .joinSite, .newWindow, .closeWindow, .exit, .website, .about, .nextArea: true
        case .showInExplorer, .restartPreview, .showPages, .showSettings, .newPage, .designSettings: state.hasSite
        case .newPost: state.canAddPosts
        case .publish: state.hasTeam
        case .duplicatePage: state.page != nil
        case .deletePage: state.page?.isHome == false
        case .back: state.isReady && state.canGoBack
        case .forward: state.isReady && state.canGoForward
        case .reload, .openInBrowser, .zoomIn, .zoomOut, .actualSize, .systemAppearance, .lightAppearance,
             .darkAppearance, .editPage:
            state.isReady
        }
    }
}

/// What a window's commands depend on.
public struct ShellState: Equatable, Sendable {
    /// Whether the window has a site, with or without a preview.
    public var hasSite = false
    /// Whether several people edit the site. Only such a site can be published here.
    public var hasTeam = false
    /// Whether the site has a place for posts.
    public var canAddPosts = false
    /// The page or post that the preview shows, when the site has a file for it.
    public var page: SiteItem?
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
        case digit(Int)
        case plus, minus, equals, leftBracket, rightBracket, left, right, up, down, delete, enter, f3, f5, f6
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
        case .digit(let digit): [0x30 + digit, 0x60 + digit]
        case .plus: [0xBB, 0x6B]
        case .minus: [0xBD, 0x6D]
        case .left: [0x25]
        case .right: [0x27]
        case .equals: [0xBB]
        case .leftBracket: [0xDB]
        case .rightBracket: [0xDD]
        case .up: [0x26]
        case .down: [0x28]
        case .delete: [0x2E]
        case .enter: [0x0D]
        case .f3: [0x72]
        case .f5: [0x74]
        case .f6: [0x75]
        }
    }

    private var keyText: String {
        switch key {
        case .letter(let letter): String(letter)
        case .digit(let digit): "\(digit)"
        case .plus: "Plus"
        case .minus: "Minus"
        case .left: "Left"
        case .right: "Right"
        case .up: "Up"
        case .down: "Down"
        case .delete: "Del"
        case .enter: "Enter"
        case .equals: "="
        case .leftBracket: "["
        case .rightBracket: "]"
        case .f3: "F3"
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
        /// A command that changes the page, with the letter that chooses it in the open menu.
        case edit(EditCommand, Character)
        /// The sites that were open last.
        case recentSites
        /// The site's own blocks, which are known when the site is open.
        case siteBlocks
        /// The forms that the owner made.
        case forms
        case separator
    }

    public let title: String
    /// The letter that opens the menu, with Alt.
    public let accessKey: Character
    public let items: [Item]

    /// The menu bar.
    public static let bar: [ShellMenu] = [
        ShellMenu(title: "File", accessKey: "F", items: [
            .command(.newPage), .command(.newPost),
            .separator,
            .command(.openSite), .command(.joinSite),
            .submenu(ShellMenu(title: "Open Recent", accessKey: "R", items: [.recentSites])),
            .separator,
            .command(.newWindow), .command(.showInExplorer),
            .separator,
            .command(.closeWindow), .command(.exit),
        ]),
        edit,
        ShellMenu(title: "View", accessKey: "V", items: [
            .command(.showPages), .command(.showSettings), .command(.nextArea),
            .separator,
            .submenu(appearance),
            .separator,
            .command(.zoomIn), .command(.zoomOut), .command(.actualSize),
        ]),
        insert, format,
        ShellMenu(title: "Site", accessKey: "S", items: [
            .command(.editPage),
            .separator,
            .command(.duplicatePage), .command(.deletePage),
            .separator,
            .command(.designSettings),
            .separator,
            .command(.publish),
            .separator,
            .command(.back), .command(.forward), .command(.reload),
            .separator,
            .command(.openInBrowser), .command(.restartPreview),
        ]),
        ShellMenu(title: "Help", accessKey: "H", items: [.command(.website), .separator, .command(.about)]),
    ]

    private static let edit = ShellMenu(title: "Edit", accessKey: "E", items: [
        .edit(.undo, "U"), .edit(.redo, "R"),
        .separator,
        .edit(.cut, "T"), .edit(.copy, "C"), .edit(.paste, "P"), .edit(.pasteText, "X"), .edit(.delete, "D"), .edit(.selectAll, "A"),
        .separator,
        .edit(.duplicate, "I"), .edit(.moveUp, "M"), .edit(.moveDown, "W"), .edit(.selectParent, "S"),
        .separator,
        .edit(.find, "F"), .edit(.findNext, "N"), .edit(.findPrevious, "V"),
    ])

    private static let insert = ShellMenu(title: "Insert", accessKey: "I", items: [
        .submenu(ShellMenu(title: "Component", accessKey: "C", items: [.siteBlocks])),
        .separator,
        .submenu(ShellMenu(title: "Sections", accessKey: "S", items: [
            .edit(.element(.article), "A"), .edit(.element(.section), "S"), .edit(.element(.nav), "N"), .edit(.element(.aside), "B"),
            .separator,
            .edit(.element(.header), "H"), .edit(.element(.footer), "F"), .edit(.element(.hgroup), "G"),
            .separator,
            .edit(.element(.search), "R"),
        ])),
        .edit(.element(.figure), "F"),
        .submenu(ShellMenu(title: "Heading", accessKey: "H", items: headings { .insert($0) })),
        .edit(.insert("p"), "P"), .edit(.insert("hr"), "R"), .edit(.insert("pre"), "X"), .edit(.insert("blockquote"), "B"),
        .edit(.insert("address"), "D"),
        .submenu(ShellMenu(title: "List", accessKey: "L", items: [
            .edit(.insert("ol"), "O"), .edit(.insert("ul"), "U"), .edit(.insert("dl"), "D"),
        ])),
        .separator,
        .edit(.insert("table"), "T"), .edit(.siteBlock("VideoPlayer"), "V"), .edit(.siteBlock("AudioPlayer"), "U"),
        .edit(.image, "I"), .edit(.siteBlock("Gallery"), "G"),
        .submenu(ShellMenu(title: "Form", accessKey: "O", items: [.forms])),
        .separator,
        .edit(.lineBreak, "K"), .edit(.wordBreak, "N"),
        .separator,
        .edit(.equation, "E"),
        .submenu(ShellMenu(title: "Advanced", accessKey: "A", items: [
            .edit(.element(.details), "D"), .edit(.element(.dialog), "G"),
            .edit(.element(.progress), "P"), .edit(.element(.meter), "M"),
        ])),
    ])

    private static let format = ShellMenu(title: "Format", accessKey: "O", items: [
        .submenu(ShellMenu(title: "Font", accessKey: "F", items: [
            .edit(.format(.strong), "S"), .edit(.format(.em), "E"), .edit(.format(.u), "U"), .edit(.format(.s), "K"),
            .separator,
            .edit(.format(.sup), "P"), .edit(.format(.sub), "B"), .edit(.format(.small), "L"), .edit(.format(.mark), "M"),
            .separator,
            .edit(.copyStyle, "C"), .edit(.pasteStyle, "Y"),
        ])),
        .submenu(ShellMenu(title: "Phrase", accessKey: "H", items: [
            .edit(.format(.code), "C"), .edit(.format(.kbd), "K"), .edit(.format(.samp), "S"), .edit(.format(.var), "V"),
            .separator,
            .edit(.format(.cite), "T"), .edit(.format(.q), "Q"), .edit(.format(.dfn), "D"), .edit(.format(.abbr), "A"),
            .separator,
            .edit(.format(.ins), "I"), .edit(.format(.del), "E"),
            .separator,
            .edit(.format(.b), "W"), .edit(.format(.i), "N"),
            .separator,
            .edit(.dateOrTime, "M"), .edit(.ruby, "R"),
        ])),
        .submenu(ShellMenu(title: "Text", accessKey: "T", items: [
            .edit(.align(.left), "L"), .edit(.align(.center), "C"), .edit(.align(.justify), "J"), .edit(.align(.right), "R"),
            .separator,
            .submenu(ShellMenu(title: "Writing Direction", accessKey: "W", items: [
                .edit(.direction(.leftToRight), "L"), .edit(.direction(.rightToLeft), "R"),
                .separator,
                .edit(.format(.bdi), "I"), .edit(.format(.bdoLeftToRight), "F"), .edit(.format(.bdoRightToLeft), "O"),
            ])),
        ])),
        .separator,
        .edit(.textType("p"), "P"),
        .submenu(ShellMenu(title: "Heading", accessKey: "G", items: headings { .textType($0) })),
        .edit(.textType("blockquote"), "B"), .edit(.textType("pre"), "X"), .edit(.textType("address"), "A"),
        .separator,
        .edit(.textType("ul"), "U"), .edit(.textType("ol"), "O"), .edit(.textType("dl"), "D"),
        .edit(.increaseLevel, "I"), .edit(.decreaseLevel, "S"),
        .separator,
        .edit(.addLink, "K"), .edit(.removeLink, "R"),
    ])

    private static func headings(_ command: (String) -> EditCommand) -> [Item] {
        (1...6).map { .edit(command("h\($0)"), Character("\($0)")) }
    }

    /// The commands of this menu, and of the menus in it, that change the page.
    public var editCommands: [EditCommand] {
        items.flatMap { item -> [EditCommand] in
            switch item {
            case .edit(let command, _): [command]
            case .submenu(let menu): menu.editCommands
            case .command, .choice, .recentSites, .siteBlocks, .forms, .separator: []
            }
        }
    }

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
            case .edit, .recentSites, .siteBlocks, .forms, .separator: []
            }
        }
    }
}
