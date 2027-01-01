import AnglesiteCore
import AnglesiteShellCore
import WinUI

/// The menu bar of a window, made from ``ShellMenu/bar``.
@MainActor
final class MenuBarView {
    let view = MenuBar()

    /// Does a command.
    var perform: (ShellCommand) -> Void = { _ in }
    /// Opens a site of the list of recent ones.
    var openRecent: (SiteStore.Site) -> Void = { _ in }

    private var items: [ShellCommand: MenuFlyoutItem] = [:]
    private var recent: MenuFlyoutSubItem?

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
        for (command, item) in items { item.isEnabled = command.isEnabled(in: state) }
    }

    /// Puts the mark of a choice, or of an item that is on or off.
    func setChecked(_ command: ShellCommand, _ isChecked: Bool) {
        switch items[command] {
        case let item as ToggleMenuFlyoutItem: item.isChecked = isChecked
        case let item as RadioMenuFlyoutItem: item.isChecked = isChecked
        default: break
        }
    }

    func show(recent sites: [SiteStore.Site]) {
        guard let recent else { return }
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
                return [make(command, as: command == .showPages ? ToggleMenuFlyoutItem() : MenuFlyoutItem())]
            case .choice(let commands):
                return commands.map { command in
                    let item = RadioMenuFlyoutItem()
                    item.groupName = menu.title
                    return make(command, as: item)
                }
            case .submenu(let menu):
                let sub = MenuFlyoutSubItem()
                sub.text = menu.title
                sub.accessKey = String(menu.accessKey)
                for item in make(menu) { sub.items.append(item) }
                if menu.items == [.recentSites] { recent = sub }
                return [sub]
            case .recentSites:
                return []
            case .separator:
                return [MenuFlyoutSeparator()]
            }
        }
    }

    private func make(_ command: ShellCommand, as item: MenuFlyoutItem) -> MenuFlyoutItem {
        item.text = command.title
        item.accessKey = String(command.accessKey)
        item.onClick { [weak self] in self?.perform(command) }
        if let first = command.shortcuts.first { item.keyboardAcceleratorTextOverride = first.text }
        items[command] = item
        return item
    }
}
