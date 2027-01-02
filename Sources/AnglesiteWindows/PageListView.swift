import AnglesiteCore
import AnglesiteShellCore
import WinUI

/// The tree of the site's pages.
@MainActor
final class PageListView {
    let view = TreeView()

    /// Shows a page in the preview.
    var open: (_ route: String) -> Void = { _ in }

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
    }

    /// Shows new pages. Folders stay open or closed, and the same page stays selected.
    func show(_ tree: [URLTreeNode]) {
        let isFirst = self.tree.isEmpty
        let open = Set(rows.filter { $0.node.isExpanded }.map(\.page.id))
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
                node.isExpanded = isFirst ? (1..<20).contains(page.children?.count ?? 0) : open.contains(page.id)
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
        for folder in path.dropLast() { rows.first { $0.page.id == folder.id }?.node.isExpanded = true }
        view.selectedNode = rows.first { $0.page.id == path.last?.id }?.node
    }
}
