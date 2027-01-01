import AnglesiteCore
import WindowsUISupport

/// The Windows test window (#568, #569). It is not a product yet: it shows that Swift can use the
/// Windows App SDK's own controls, and that a page in WebView2 can talk to Swift.
final class AnglesiteWindowsApp: XamlApplication {
    private var window: MainWindow?

    override func launched() {
        window = MainWindow(host: LANTestHost.read())
        window?.open()
    }
}
