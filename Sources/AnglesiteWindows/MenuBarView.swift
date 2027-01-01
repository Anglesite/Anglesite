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
    /// Adds a block of the site's own, or one of its forms.
    var insert: (WYSIWYGBlockPaletteEntry) -> Void = { _ in }

    private var items: [ShellCommand: [MenuFlyoutItem]] = [:]
    private var edits: [EditCommand: MenuFlyoutItem] = [:]
    /// The menus whose items come from the site, by what is in them.
    private var lists: [String: MenuFlyoutSubItem] = [:]
    private var shown: [String: [String]] = [:]

    init() {
        for menu in ShellMenu.bar {
            let top = MenuBarItem()
            top.title = menu.title
            top.accessKey = String(menu.accessKey)
            for item in make(menu) { top.items.append(item) }
            view.items.append(top)
        }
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

    private func make(_ menu: ShellMenu) -> [MenuFlyoutItemBase] {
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
