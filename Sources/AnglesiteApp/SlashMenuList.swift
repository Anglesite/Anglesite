import AnglesiteCore
import AppKit
import SwiftUI

/// The list of the `/` menu (#2831), on a page and in a post: a native table in a small panel at the
/// caret, like the completion list in a Mac text editor.
///
/// The panel never becomes the key window, so the caret stays in the text and typing goes on. Who
/// opens the list also has the keys, and says which row is selected. It isn't an `NSMenu`, because an
/// open menu takes every key.
@MainActor
final class SlashMenuList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private static let rowHeight: CGFloat = 26
    private static let width: CGFloat = 240
    private static let mostRows = 8

    /// A click on the item with this id.
    var onChoose: ((String) -> Void)?

    private var panel: WYSIWYGFloatingPanel?
    private let table = SlashMenuTableView()
    private var items: [WYSIWYGSlashMenuItem] = []
    private var selectedID: String?

    /// Shows `shown`, which has the item `newID`. `place` puts the panel beside the text.
    func show(
        _ shown: [WYSIWYGSlashMenuItem], selectedID newID: String, place: (WYSIWYGFloatingPanel, CGSize) -> Void
    ) {
        guard let row = shown.firstIndex(where: { $0.id == newID }) else {
            close()
            return
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if shown != items {
            items = shown
            table.reloadData()
        }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
        announce(shown[row])
        place(panel, size)
    }

    func close() {
        panel?.hide()
        items = []
        selectedID = nil
        table.reloadData()
    }

    private var size: CGSize {
        let rows = CGFloat(min(items.count, Self.mostRows))
        return CGSize(
            width: Self.width,
            height: rows * (Self.rowHeight + table.intercellSpacing.height) + SlashMenuTableView.edge * 2)
    }

    private func makePanel() -> WYSIWYGFloatingPanel {
        let column = NSTableColumn(identifier: SlashMenuTableView.cellIdentifier)
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.backgroundColor = .clear
        table.rowHeight = Self.rowHeight
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(chooseClickedRow)
        table.setAccessibilityLabel(String(localized: "Blocks to add", comment: "VoiceOver: the block editor's list of blocks that opens when the owner types /."))

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(
            top: SlashMenuTableView.edge, left: 0, bottom: SlashMenuTableView.edge, right: 0)

        return WYSIWYGFloatingPanel(content: scroll)
    }

    @objc private func chooseClickedRow() {
        guard items.indices.contains(table.clickedRow) else { return }
        onChoose?(items[table.clickedRow].id)
    }

    /// VoiceOver stays on the text, so it hears each selected block from here.
    private func announce(_ item: WYSIWYGSlashMenuItem) {
        guard item.id != selectedID else { return }
        selectedID = item.id
        AccessibilityNotification.Announcement(item.title).post()
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let item = items[row]
        let cell = tableView.makeView(withIdentifier: SlashMenuTableView.cellIdentifier, owner: nil) as? NSTableCellView
            ?? SlashMenuTableView.makeCell()
        cell.textField?.stringValue = item.title
        cell.imageView?.image = NSImage(systemSymbolName: item.symbolName, accessibilityDescription: nil)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SlashMenuRowView()
    }
}

private final class SlashMenuTableView: NSTableView {
    static let cellIdentifier = NSUserInterfaceItemIdentifier("block")
    static let edge: CGFloat = 5

    // One click chooses, though the panel is never the key window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }

    static func makeCell() -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = cellIdentifier
        let image = NSImageView()
        let title = NSTextField(labelWithString: "")
        title.lineBreakMode = .byTruncatingTail
        for view in [image, title] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        cell.imageView = image
        cell.textField = title
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            image.widthAnchor.constraint(equalToConstant: 18),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
            title.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

/// Draws the selection in the accent color. A table in a window that isn't key draws it gray, as if
/// the keyboard were somewhere else, but here the arrow keys do move it.
private final class SlashMenuRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }
}
