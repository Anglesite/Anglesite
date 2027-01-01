import Foundation
import UWP
import WinAppSDK
import WindowsFoundation

/// Keeps the app to one process. A second start gives its site to the first one, and ends.
enum SingleInstance {
    /// Gives this start to the app that runs already.
    ///
    /// - Returns: `false` when this is the only one, which then goes on.
    static func handOver() throws -> Bool {
        guard let first = try AppInstance.findOrRegisterForKey("io.dwk.anglesite"), !first.isCurrent else { return false }
        guard let start = try AppInstance.getCurrent().getActivatedEventArgs() else { return true }
        // This thread runs no message loop yet, so another one must wait for the answer.
        let sent = DispatchSemaphore(value: 0)
        nonisolated(unsafe) let (to, what) = (first, start)
        Task.detached {
            try? await to.redirectActivationToAsync(what).get()
            sent.signal()
        }
        sent.wait()
        return true
    }

    /// Calls `open` on the main actor with the site of each later start, or `nil` for a start without one.
    static func onLaterStart(_ open: @escaping @MainActor (URL?) -> Void) throws {
        try AppInstance.getCurrent().activated.addHandler { _, start in
            let line = (start?.data as? AnyILaunchActivatedEventArgs)?.arguments ?? ""
            // Without an MSIX package this is the whole command line, with the program first.
            let path = WindowsShell.arguments(of: line).dropFirst().first
            Task { @MainActor in open(path.map { URL(filePath: $0) }) }
        }
    }
}
