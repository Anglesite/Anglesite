import AnglesiteBridgeCore
import AnglesiteCore
import Foundation
import UWP
import WinAppSDK
import WinUI
import WindowsFoundation

/// One window with a command bar, a message bar, a tree of pages, and the preview.
///
/// With no test host it shows the built-in test page. With one (``LANTestHost``) it shows that
/// Mac's preview, and the tree has the pages of the site's sitemap.
final class MainWindow {
    private let window = Window()
    private let messages = InfoBar()
    private let tree = TreeView()
    private let preview: PreviewWebView
    private let host: LANTestHost?
    private var runtime: RemoteSandboxSiteRuntime?
    /// The page of each node. A node's own `content` comes back from Windows as an object, not as the
    /// text that went in.
    private var pages: [(node: TreeViewNode, path: String)] = []

    init(host: LANTestHost?) {
        self.host = host
        // The test page's messages are the ones that the block editor sends, so the answer comes from
        // the place where the editor's writing help will.
        preview = PreviewWebView(handlers: .init(writingHelp: { text, _ in
            .rewritten("Swift on Windows got “\(text)”.")
        }))
        window.title = "Anglesite"
        window.systemBackdrop = MicaBackdrop()
        window.content = content()
        try? window.appWindow.resize(SizeInt32(width: 1200, height: 760))
    }

    func open() {
        preview.view.loaded.addHandler { [weak self] _, _ in
            Task { @MainActor in await self?.start() }
        }
        try? window.activate()
    }

    // MARK: - Parts

    private func content() -> Grid {
        let reload = button("Reload", .refresh) { [weak self] in try? self?.preview.view.reload() }
        let start = button("Start again", .play) { [weak self] in Task { @MainActor in await self?.start() } }
        let commands = CommandBar()
        commands.defaultLabelPosition = .right
        commands.primaryCommands.append(reload)
        if host != nil { commands.primaryCommands.append(start) }

        messages.isOpen = true
        messages.isClosable = true

        tree.selectionMode = .single
        tree.canDragItems = false
        try? AutomationProperties.setName(tree, "Pages")
        tree.itemInvoked.addHandler { [weak self] _, args in
            guard let self, let node = args?.invokedItem as? TreeViewNode,
                let page = pages.first(where: { $0.node == node })
            else { return }
            preview.open(path: page.path)
        }

        let columns = Grid()
        columns.columnDefinitions.append(column(280, .pixel))
        columns.columnDefinitions.append(column(1, .star))
        add(tree, to: columns, column: 0)
        add(preview.view, to: columns, column: 1)

        let rows = Grid()
        for height in [GridUnitType.auto, .auto, .star] {
            let row = RowDefinition()
            row.height = GridLength(value: 1, gridUnitType: height)
            rows.rowDefinitions.append(row)
        }
        let parts: [FrameworkElement] = [commands, messages, columns]
        for (index, part) in parts.enumerated() {
            try? Grid.setRow(part, Int32(index))
            rows.children.append(part)
        }
        return rows
    }

    private func button(_ label: String, _ symbol: Symbol, action: @escaping () -> Void) -> AppBarButton {
        let button = AppBarButton()
        button.label = label
        button.icon = SymbolIcon(symbol)
        button.click.addHandler { _, _ in action() }
        return button
    }

    private func column(_ width: Double, _ unit: GridUnitType) -> ColumnDefinition {
        let column = ColumnDefinition()
        column.width = GridLength(value: width, gridUnitType: unit)
        return column
    }

    private func add(_ part: FrameworkElement, to grid: Grid, column: Int32) {
        try? Grid.setColumn(part, column)
        grid.children.append(part)
    }

    private func say(_ title: String, _ text: String, _ severity: InfoBarSeverity) {
        messages.title = title
        messages.message = text
        messages.severity = severity
        messages.isOpen = true
        log("message bar: \(title). \(text)")
    }

    private func log(_ text: String) {
        try? FileHandle.standardError.write(contentsOf: Data("window: \(text)\n".utf8))
    }

    /// Fills the tree: one branch for each first part of a path, with its pages in it.
    private func show(paths: [String]) {
        tree.rootNodes.clear()
        pages = []
        func node(_ text: String, opens path: String?) -> TreeViewNode {
            let node = TreeViewNode()
            node.content = text
            if let path { pages.append((node, path)) }
            return node
        }
        let branches = Dictionary(grouping: paths) { $0.split(separator: "/").first.map { "/\($0)/" } ?? "/" }
        for (name, paths) in branches.sorted(by: { $0.key < $1.key }) {
            let branch = node(name, opens: paths.contains(name) ? name : nil)
            for path in paths.sorted() where path != name {
                branch.children.append(node(path, opens: path))
            }
            branch.isExpanded = paths.count < 20
            tree.rootNodes.append(branch)
        }
        log("the tree has \(pages.count) pages")
    }

    // MARK: - Preview

    @MainActor
    private func start() async {
        guard let host else {
            show(paths: ["/", "/about/", "/blog/", "/blog/first-post/", "/blog/second-post/"])
            await preview.show(html: TestPage.html)
            say("Test window", "This window opens no site yet.", .informational)
            return
        }
        say("Starting the preview", "The preview runs on \(host.configuration.host).", .informational)
        let runtime = runtime ?? host.makeRuntime()
        self.runtime = runtime
        await runtime.start(siteID: "windows-test", siteDirectory: URL(filePath: "."))
        switch await runtime.state {
        case .ready(_, let url, _):
            await preview.show(site: url)
            do {
                show(paths: try await host.pages())
                say("Preview from another computer", "This is for tests only. The site is on \(host.configuration.host).", .success)
            } catch {
                say("The list of pages did not open", "\(error)", .warning)
            }
        case .failed(_, let message):
            say("The preview did not start", message, .error)
        default:
            say("The preview stopped", "Press Start again.", .warning)
        }
    }
}
