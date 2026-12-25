import AnglesiteBridgeCore
import AnglesiteCore
import Foundation
import struct UWP.SizeInt32
import WinUI

/// The Windows test window (#568): one WinUI 3 window with a web view, and a page in it that sends
/// a message to Swift and shows the answer. It opens no site and starts no container; the Windows
/// shell (#569) does.
final class AnglesiteWindowsApp: SwiftApplication {
    private var window: Window?
    private var preview: PreviewWebView?

    override func onLaunched(_ args: LaunchActivatedEventArgs) {
        let window = Window()
        window.title = "Anglesite"
        try? window.appWindow.resize(SizeInt32(width: 900, height: 620))
        // The page's messages are the ones that the block editor sends, so the answer comes from the
        // place where the editor's writing help will.
        let preview = PreviewWebView(handlers: .init(writingHelp: { text, _ in
            .rewritten("Swift on Windows got “\(text)”.")
        }))
        preview.view.loaded.addHandler { _, _ in
            Task { @MainActor in await preview.show(html: TestPage.html) }
        }
        window.content = preview.view
        try? window.activate()
        self.window = window
        self.preview = preview
    }
}
