import AnglesiteBridgeCore
import AnglesiteCore
import AppKit
import OSLog
import WebKit

/// The block editor's `/` menu (#2831). The page says what to show and which row is selected
/// (`JS/wysiwyg-engine/src/slash-menu.ts`); a click here goes back to it.
@MainActor
final class WYSIWYGSlashMenuPresenter {
    private static let logger = Logger(subsystem: "io.dwk.anglesite", category: "WYSIWYGSlashMenu")

    private let list = SlashMenuList()
    private var lastRevision = -Double.infinity
    private weak var webView: WKWebView?

    init() {
        list.onChoose = { [weak self] id in self?.choose(id) }
    }

    /// Shows what the page asked for. `allItems` is the list the page got when it was mounted.
    func update(_ update: WYSIWYGSlashMenu.Update, allItems: [WYSIWYGSlashMenuItem], in webView: WKWebView) {
        guard update.revision > lastRevision else { return }
        lastRevision = update.revision
        self.webView = webView
        guard let state = update.state else {
            close()
            return
        }
        let shown = state.itemIDs.compactMap { id in allItems.first { $0.id == id } }
        // Scrolled out of view, the panel hides, but the menu stays open in the page and comes back.
        list.show(shown, selectedID: state.selectedID) { panel, size in
            panel.show(size: size, .below, state.rect, in: webView)
        }
    }

    func close() {
        list.close()
    }

    private func choose(_ id: String) {
        guard let webView else { return }
        Task {
            do {
                _ = try await webView.callAsyncJavaScript(
                    WYSIWYGSlashMenu.chooseScript, arguments: ["id": id], in: nil, contentWorld: .page)
            } catch {
                Self.logger.error("Slash menu click failed: \(error.localizedDescription, privacy: .public)") // owner-error-text: not shown (log)
            }
        }
    }
}
