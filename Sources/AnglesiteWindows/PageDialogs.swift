import AnglesiteShellCore
import WinUI

/// The questions about pages and posts.
@MainActor
enum PageDialogs {
    /// Asks for the title of a new page, and for its address.
    ///
    /// - Returns: What the owner wrote, or `nil` for a no. An empty address means one from the title.
    static func newPage(in window: Window) async -> (title: String, address: String)? {
        let (title, address) = (TextBox(), TextBox())
        title.header = "Title"
        address.header = "Address"
        address.placeholderText = "From the title"
        guard await ask("New page", [title, address], button: "Create", needing: title, in: window) else { return nil }
        return (title.text, address.text)
    }

    /// Asks for the title of a new post.
    static func newPost(in window: Window) async -> String? {
        let title = TextBox()
        title.header = "Title"
        title.description = "Visitors don’t see it before you show it to them in its settings."
        return await ask("New post", [title], button: "Create", needing: title, in: window) ? title.text : nil
    }

    static func delete(_ item: SiteItem, in window: Window) async -> Bool {
        let text = TextBlock()
        text.text = "It goes from your website when you publish the next time. You can bring it back with Undo while this window is open."
        text.textWrapping = .wrap
        return await ask("Delete “\(item.title)”?", [text], button: "Delete", needing: nil, in: window)
    }

    private static func ask(
        _ question: String, _ parts: [FrameworkElement], button: String, needing field: TextBox?, in window: Window
    ) async -> Bool {
        let all = StackPanel()
        all.spacing = 12
        for part in parts { all.children.append(part) }
        let dialog = ContentDialog()
        dialog.xamlRoot = window.content.xamlRoot
        dialog.title = question
        dialog.content = all
        dialog.primaryButtonText = button
        dialog.closeButtonText = "Cancel"
        // Enter doesn't delete anything.
        dialog.defaultButton = field == nil ? .close : .primary
        if let field {
            dialog.isPrimaryButtonEnabled = false
            field.textChanged.addHandler { _, _ in
                ui { dialog.isPrimaryButtonEnabled = !field.text.allSatisfy(\.isWhitespace) }
            }
        }
        // Windows shows one dialog at a time, and refuses a second one.
        return (try? await dialog.showAsync().get()) == .primary
    }
}
