import AnglesiteWindowsContainer
import Foundation
import WinSDK
import WinUI
import WindowsUISupport

@main
enum Launcher {
    static func main() throws {
        if CommandLine.arguments.dropFirst().first == ContainerSetup.argument { ContainerSetup.runAsAdministrator() }

        // WebView2 does not start in COM's multithreaded apartment, and the Swift runtime can have put
        // this thread there already. Leave that one first, because a thread can't change from one to
        // the other.
        while CoInitializeEx(nil, DWORD(COINIT_APARTMENTTHREADED.rawValue)) == changedMode { CoUninitialize() }
        try WindowsAppRuntime.load()
        // All windows are in one process, because the sites share one virtual machine.
        if try SingleInstance.handOver() { return }

        var app: AnglesiteWindowsApp?
        try Application.start { _ in
            app = AnglesiteWindowsApp()
            // WinUI runs a Windows message loop, which knows nothing of Swift's main actor.
            SetTimer(nil, 0, 15) { _, _, _, _ in _ = RunLoop.main.limitDate(forMode: .default) }
        }
        withExtendedLifetime(app) {}
    }

    /// `RPC_E_CHANGED_MODE`, a macro that Swift does not import.
    private static let changedMode = HRESULT(bitPattern: 0x8001_0106)
}
