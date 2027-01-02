import AnglesiteCore
import AnglesiteShellCore
import WinUI
import WindowsFoundation

/// The tree of the site's pages.
@MainActor
final class PageListView {
    let view = TreeView()

    /// Shows a page in the preview.
    var open: (_ route: String) -> Void = { _ in }
    /// Shows the menu of a page, at a place of the list.
    var showMenu: (_ page: URLTreeNode, _ place: Point?) -> Void = { _, _ in }

    /// The page of each node. A node's own `content` comes back from Windows as an object, not as the
    /// text that went in.
    private var rows: [(node: TreeViewNode, page: URLTreeNode)] = []
    private var tree: [URLTreeNode] = []
    private var selected: String?

    init() {
        view.selectionMode = .single
        view.canDragItems = false
        view.canReorderItems = false
        try? AutomationProperties.setName(view, "Pages")
        view.itemInvoked.addHandler { [weak self] _, args in
            ui {
                guard let self, let node = args?.invokedItem as? TreeViewNode,
                      let row = self.rows.first(where: { $0.node == node }) else { return }
                self.open(row.page.route)
            }
        }
        view.contextRequested.addHandler { [weak self] _, args in
            ui {
                guard let self, let args, let row = self.row(for: args) else { return }
                args.handled = true
                var place = Point()
                // No place means that the owner used the keyboard.
                let hasPlace = (try? args.tryGetPosition(self.view, &place)) ?? false
                self.showMenu(row.page, hasPlace ? place : nil)
            }
        }
    }

    /// The row under the pointer, or the one with the keyboard.
    private func row(for args: ContextRequestedEventArgs) -> (node: TreeViewNode, page: URLTreeNode)? {
        rows.first { row in
            // Rows that are out of sight have no view.
            guard let item = (try? view.containerFromNode(row.node)) as? TreeViewItem else { return false }
            var place = Point()
            guard (try? args.tryGetPosition(item, &place)) == true else { return item.focusState != .unfocused }
            return place.y >= 0 && Double(place.y) < item.actualHeight
        }
    }

    /// Shows new pages. Folders stay open or closed, and the same page stays selected.
    func show(_ tree: [URLTreeNode]) {
        let isFirst = self.tree.isEmpty
        let open = Set(rows.filter { $0.node.isExpanded }.map { Self.key($0.page) })
        self.tree = tree
        rows = []
        view.rootNodes.clear()
        func add(_ pages: [URLTreeNode], append: (TreeViewNode) -> Void) {
            for page in pages {
                let node = TreeViewNode()
                node.content = page.title
                rows.append((node, page))
                add(page.children ?? []) { node.children.append($0) }
                append(node)
                // A long folder, such as a blog with years of posts, would hide the ones below it.
                node.isExpanded = isFirst ? (1..<20).contains(page.children?.count ?? 0) : open.contains(Self.key(page))
            }
        }
        add(tree) { view.rootNodes.append($0) }
        if let selected { select(route: selected) }
    }

    /// Selects the page that the preview shows, and opens the folders around it.
    func select(route: String) {
        selected = route
        guard let path = URLTreeNode.path(to: route, in: tree) else {
            view.selectedNode = nil
            return
        }
        for folder in path.dropLast() { rows.first { Self.key($0.page) == Self.key(folder) }?.node.isExpanded = true }
        view.selectedNode = rows.first { row in path.last.map(Self.key) == Self.key(row.page) }?.node
    }

    /// Two posts with the same file name have the same id, and not the same address.
    private static func key(_ page: URLTreeNode) -> String { "\(page.id) \(page.route)" }
}
