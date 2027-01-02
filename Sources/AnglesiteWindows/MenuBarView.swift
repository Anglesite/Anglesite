import AnglesiteCore
import AnglesiteShellCore
import Foundation
import WinUI

/// The menu bar of a window, made from ``ShellMenu/bar``, and the same menus in the command bar.
@MainActor
final class MenuBarView {
    let view = MenuBar()

    /// Does a command.
    var perform: (ShellCommand) -> Void = { _ in }
    /// Opens a site of the list of recent ones.
    var openRecent: (SiteStore.Site) -> Void = { _ in }

    /// Does a command that changes the page.
    var edit: (EditCommand) -> Void = { _ in }
    /// Gives the focus back to the part that had it before a menu opened.
    var goBack: () -> Void = {}
    /// Says that the menus have the focus, or no longer have it.
    var hasFocus: (Bool) -> Void = { _ in }
    /// Adds a block of the site's own, or one of its forms.
    var insert: (WYSIWYGBlockPaletteEntry) -> Void = { _ in }

    private var items: [ShellCommand: [MenuFlyoutItem]] = [:]
    private var edits: [EditCommand: MenuFlyoutItem] = [:]
    /// The menus whose items come from the site, by what is in them.
    private var lists: [String: MenuFlyoutSubItem] = [:]
    private var shown: [String: [String]] = [:]
    /// The menus of the bar, by their titles.
    private var bar: [String: MenuBarItem] = [:]
    /// The items of each menu.
    private var menus: [[MenuFlyoutItemBase]] = []
    /// Whether a menu of the bar is open.
    private var isOpen = false
    private var hadFocus = false

    init() {
        for menu in ShellMenu.bar {
            let top = MenuBarItem()
            top.title = menu.title
            top.accessKey = String(menu.accessKey)
            let items = make(menu)
            for item in items { top.items.append(item) }
            // WinUI leaves the focus on the menu bar when the menu was not opened with its own keys, and the
            // next arrow key or Enter would open the menu again.
            let first = items[0]
            first.loaded.addHandler { [weak self] _, _ in
                ui {
                    self?.isOpen = true
                    self?.noteFocus()
                }
            }
            first.unloaded.addHandler { [weak self] _, _ in
                ui {
                    self?.isOpen = false
                    self?.giveBackFocus()
                }
            }
            top.gotFocus.addHandler { [weak self] _, _ in ui { self?.noteFocus() } }
            top.lostFocus.addHandler { [weak self] _, _ in
                // A menu that opens takes the focus from its title first.
                _ = try? self?.view.dispatcherQueue.tryEnqueue(.low) { ui { self?.noteFocus() } }
            }
            view.items.append(top)
            bar[menu.title] = top
        }
    }

    /// Opens a menu of the bar, for keys that came while the page had the focus.
    func open(_ title: String) {
        if let menu = bar[title] { try? MenuBarItemAutomationPeer(menu).expand() }
    }

    /// Gives the focus back after a menu, when the menu bar has it.
    private func giveBackFocus() {
        // Later, because another menu can open now, or what the command shows can take the focus.
        _ = try? view.dispatcherQueue.tryEnqueue(.low) { [weak self] in
            ui {
                guard let self else { return }
                if !self.isOpen, self.barHasFocus { self.goBack() }
                self.noteFocus()
            }
        }
    }

    private var barHasFocus: Bool { bar.values.contains { $0.focusState != .unfocused } }

    private func noteFocus() {
        let has = isOpen || barHasFocus
        guard has != hadFocus else { return }
        hadFocus = has
        hasFocus(has)
    }

    /// Makes the items that can do nothing now gray.
    func update(_ state: ShellState) {
        for (command, all) in items { for item in all { item.isEnabled = command.isEnabled(in: state) } }
    }

    /// Makes the items of the Edit, Insert and Format menus gray, and marks them, as the editor says.
    func update(_ editor: PageEditor?, _ undoManager: UndoManager) {
        for (command, item) in edits {
            let isEnabled = editor?.isEnabled(command) ?? (command == .undo && undoManager.canUndo || command == .redo && undoManager.canRedo)
            if item.isEnabled != isEnabled { item.isEnabled = isEnabled }
            if let item = item as? ToggleMenuFlyoutItem { item.isChecked = isEnabled && editor?.isChecked(command) == true }
        }
        show(editor?.siteBlocks ?? [], in: Self.siteBlocks)
        show(editor?.forms ?? [], in: Self.forms)
    }

    private func show(_ entries: [WYSIWYGBlockPaletteEntry], in name: String) {
        guard let list = lists[name], shown[name] != entries.map(\.id) else { return }
        shown[name] = entries.map(\.id)
        list.items.clear()
        list.isEnabled = !entries.isEmpty
        for entry in entries {
            let item = MenuFlyoutItem()
            item.text = entry.displayName
            item.onClick { [weak self] in self?.insert(entry) }
            list.items.append(item)
        }
    }

    private static let (recentSites, siteBlocks, forms) = ("recent sites", "blocks", "forms")

    /// A menu for a button. It does the same as the one of the menu bar.
    func flyout(_ menu: ShellMenu) -> MenuFlyout {
        let flyout = MenuFlyout()
        for item in make(menu) { flyout.items.append(item) }
        return flyout
    }

    /// Puts the mark of a choice, or of an item that is on or off.
    func setChecked(_ command: ShellCommand, _ isChecked: Bool) {
        for item in items[command] ?? [] {
            switch item {
            case let item as ToggleMenuFlyoutItem: item.isChecked = isChecked
            case let item as RadioMenuFlyoutItem: item.isChecked = isChecked
            default: break
            }
        }
    }

    func show(recent sites: [SiteStore.Site]) {
        guard let recent = lists[Self.recentSites] else { return }
        recent.items.clear()
        recent.isEnabled = !sites.isEmpty
        for site in RecentSites.select(from: sites) {
            let item = MenuFlyoutItem()
            item.text = site.name
            item.isEnabled = site.isValid
            item.onClick { [weak self] in self?.openRecent(site) }
            recent.items.append(item)
        }
    }

    /// Chooses an item of an open menu by its letter. Windows does that itself only while it shows the
    /// letters, and it hides them when the menu opens with Alt and a letter.
    private func listen(to items: [MenuFlyoutItemBase]) {
        let index = menus.count
        menus.append(items)
        for item in items {
            item.keyDown.addHandler { [weak self] _, args in
                guard let args, !args.handled, !args.keyStatus.isMenuKeyDown,
                      let letter = UnicodeScalar(UInt32(bitPattern: args.key.rawValue)) else { return }
                ui {
                    guard let self, let chosen = self.menus[index].first(where: { $0.accessKey == String(letter) }) else { return }
                    args.handled = true
                    guard chosen.isEnabled else { return }
                    if let chosen = chosen as? MenuFlyoutItem {
                        try? MenuFlyoutItemAutomationPeer(chosen).invoke()
                    } else {
                        // The arrow key opens a menu in the menu.
                        _ = try? chosen.focus(.keyboard)
                    }
                }
            }
        }
    }

    private func make(_ menu: ShellMenu) -> [MenuFlyoutItemBase] {
        let items = items(of: menu)
        listen(to: items)
        return items
    }

    private func items(of menu: ShellMenu) -> [MenuFlyoutItemBase] {
        menu.items.flatMap { item -> [MenuFlyoutItemBase] in
            switch item {
            case .command(let command):
                return [make(command, as: [.showPages, .showSettings, .editPage].contains(command) ? ToggleMenuFlyoutItem() : MenuFlyoutItem())]
            case .choice(let commands):
                // The same choice in another menu is a group of its own.
                let group = "\(menu.title) \(items[commands[0]]?.count ?? 0)"
                return commands.map { command in
                    let item = RadioMenuFlyoutItem()
                    item.groupName = group
                    return make(command, as: item)
                }
            case .submenu(let menu):
                let sub = MenuFlyoutSubItem()
                sub.text = menu.title
                sub.accessKey = String(menu.accessKey)
                for item in make(menu) { sub.items.append(item) }
                switch menu.items {
                case [.recentSites]: lists[Self.recentSites] = sub
                case [.siteBlocks]: lists[Self.siteBlocks] = sub
                case [.forms]: lists[Self.forms] = sub
                default: break
                }
                return [sub]
            case .edit(let command, let key):
                return [make(command, key)]
            case .recentSites, .siteBlocks, .forms:
                return []
            case .separator:
                return [MenuFlyoutSeparator()]
            }
        }
    }

    private func make(_ command: EditCommand, _ key: Character) -> MenuFlyoutItem {
        let canHaveMark = switch command {
        case .format, .dateOrTime, .ruby, .align, .direction, .textType: true
        default: false
        }
        let item = canHaveMark ? ToggleMenuFlyoutItem() : MenuFlyoutItem()
        item.text = command.title
        item.accessKey = String(key)
        item.onClick { [weak self] in self?.edit(command) }
        if let first = command.shortcuts.first { item.keyboardAcceleratorTextOverride = first.text }
        if let explanation = command.explanation {
            try? ToolTipService.setToolTip(item, explanation)
            try? AutomationProperties.setHelpText(item, explanation)
        }
        edits[command] = item
        return item
    }

    private func make(_ command: ShellCommand, as item: MenuFlyoutItem) -> MenuFlyoutItem {
        item.text = command.title
        item.accessKey = String(command.accessKey)
        item.onClick { [weak self] in self?.perform(command) }
        if let first = command.shortcuts.first { item.keyboardAcceleratorTextOverride = first.text }
        items[command, default: []].append(item)
        return item
    }
}
