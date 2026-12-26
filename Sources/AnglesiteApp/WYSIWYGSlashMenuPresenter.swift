import AnglesiteBridgeCore
import AnglesiteCore
import AppKit
import OSLog
import SwiftUI
import WebKit

/// The block editor's `/` menu (#2831): a native table in a small panel at the caret, like the
/// completion list in a Mac text editor.
///
/// The panel never becomes the key window, so the caret stays in the page and typing goes on. The page
/// says what to show and which row is selected (`JS/wysiwyg-engine/src/slash-menu.ts`); a click here
/// goes back to it. It isn't an `NSMenu`, because an open menu takes every key.
@MainActor
final class WYSIWYGSlashMenuPresenter: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private static let logger = Logger(subsystem: "io.dwk.anglesite", category: "WYSIWYGSlashMenu")
    private static let rowHeight: CGFloat = 26
    private static let width: CGFloat = 240
    private static let mostRows = 8
    private static let gap: CGFloat = 4

    private var panel: NSPanel?
    private let table = SlashMenuTableView()
    private var items: [WYSIWYGSlashMenuItem] = []
    private var selectedID: String?
    private var lastRevision = -Double.infinity
    private weak var webView: WKWebView?

    /// Shows what the page asked for. `allItems` is the list the page got when it was mounted.
    func update(_ update: WYSIWYGSlashMenu.Update, allItems: [WYSIWYGSlashMenuItem], in webView: WKWebView) {
        guard update.revision > lastRevision else { return }
        lastRevision = update.revision
        guard let state = update.state, let window = webView.window else {
            close()
            return
        }
        self.webView = webView
        let shown = state.itemIDs.compactMap { id in allItems.first { $0.id == id } }
        guard let row = shown.firstIndex(where: { $0.id == state.selectedID }) else {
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

        let anchor = WYSIWYGLinkEdit.anchorRect(
            for: state.rect, zoom: Double(webView.pageZoom * webView.magnification),
            viewHeight: Double(webView.bounds.height), isFlipped: webView.isFlipped)
        // Scrolled out of view: the menu stays open in the page, and comes back with its text.
        guard webView.bounds.intersects(anchor) else {
            hide()
            return
        }
        let line = window.convertToScreen(webView.convert(anchor, to: nil))
        panel.setFrame(frame(beside: line, on: window.screen), display: true)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
    }

    func close() {
        hide()
        items = []
        selectedID = nil
        table.reloadData()
    }

    private func hide() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// Under the line with the `/`, or above it where there is no room, and always on the screen.
    private func frame(beside line: CGRect, on screen: NSScreen?) -> CGRect {
        let rows = CGFloat(min(items.count, Self.mostRows))
        let size = CGSize(
            width: Self.width,
            height: rows * (Self.rowHeight + table.intercellSpacing.height) + SlashMenuTableView.edge * 2)
        var origin = CGPoint(x: line.minX, y: line.minY - Self.gap - size.height)
        if let visible = screen?.visibleFrame {
            if origin.y < visible.minY { origin.y = line.maxY + Self.gap }
            origin.x = max(visible.minX, min(origin.x, visible.maxX - size.width))
        }
        return CGRect(origin: origin, size: size)
    }

    private func makePanel() -> NSPanel {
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

        let background = NSVisualEffectView()
        background.material = .menu
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        scroll.autoresizingMask = [.width, .height]
        scroll.frame = background.bounds
        background.addSubview(scroll)

        let panel = SlashMenuPanel(
            contentRect: CGRect(x: 0, y: 0, width: Self.width, height: Self.rowHeight),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.contentView = background
        return panel
    }

    @objc private func chooseClickedRow() {
        guard let webView, items.indices.contains(table.clickedRow) else { return }
        let id = items[table.clickedRow].id
        Task {
            do {
                _ = try await webView.callAsyncJavaScript(
                    WYSIWYGSlashMenu.chooseScript, arguments: ["id": id], in: nil, contentWorld: .page)
            } catch {
                Self.logger.error("Slash menu click failed: \(error.localizedDescription, privacy: .public)") // owner-error-text: not shown (log)
            }
        }
    }

    /// VoiceOver stays on the page's text, so it hears each selected block from here.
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

/// Stays out of the way of the keyboard: the page keeps it.
private final class SlashMenuPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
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
