import Foundation
import WinAppSDK
import WinSDK
import WinUI

/// Starts the app, in place of swift-winui's own `SwiftApplication.main()`. That one puts the main
/// thread in COM's multithreaded apartment, where WebView2 does not start and the window stays empty.
@main
enum Launcher {
    static func main() throws {
        // The Swift runtime can have put this thread in the multithreaded apartment already. Leave
        // that one first, because a thread can't change from one to the other.
        while CoInitializeEx(nil, DWORD(COINIT_APARTMENTTHREADED.rawValue)) == changedMode { CoUninitialize() }
        try withExtendedLifetime(WindowsAppRuntimeInitializer(threadingModel: .single)) {
            var app: AnglesiteWindowsApp?
            Application.start { _ in
                app = AnglesiteWindowsApp()
                // WinUI runs a Windows message loop, which knows nothing of Swift's main actor.
                SetTimer(nil, 0, 15) { _, _, _, _ in _ = RunLoop.main.limitDate(forMode: .default) }
            }
            withExtendedLifetime(app) {}
        }
    }

    /// `RPC_E_CHANGED_MODE`, a macro that Swift does not import.
    private static let changedMode = HRESULT(bitPattern: 0x8001_0106)
}
