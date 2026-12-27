import AppKit
import SwiftUI

/// Tells the site window's model whether any sheet is showing on the window, and when one closes
/// (#2486). It asks AppKit rather than keeping a list of the window's sheets, so a new sheet is
/// covered without a change here.
struct WindowSheetBridge: NSViewRepresentable {
    let model: SiteWindowModel

    func makeNSView(context: Context) -> SheetObservingView {
        let view = SheetObservingView()
        view.model = model
        return view
    }

    func updateNSView(_ nsView: SheetObservingView, context: Context) {
        nsView.model = model
        nsView.connect()
    }

    final class SheetObservingView: NSView {
        weak var model: SiteWindowModel?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            connect()
        }

        /// Points the model at the window this view is in, and listens for that window's sheets.
        func connect() {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didEndSheetNotification, object: nil)
            model?.publishing.isSheetShowing = { [weak self] in self?.window?.attachedSheet != nil }
            guard let window else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(sheetDidEnd(_:)), name: NSWindow.didEndSheetNotification, object: window)
        }

        @objc private func sheetDidEnd(_ notification: Notification) {
            // On the next turn, once the window has let go of the sheet.
            Task { @MainActor [weak model] in model?.publishing.sheetDidClose() }
        }
    }
}
