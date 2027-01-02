import AnglesiteCore
import AnglesiteShellCore
import AnglesiteWindowsContainer
import Foundation
import WinSDK

/// Asks Windows whether this PC can run containers, and turns them on (``PreviewSetup``).
enum ContainerSetup {
    /// Starts the app only to run Microsoft's installer. Windows gives the rights of an administrator to
    /// a whole program and not to a part of one, so the app starts itself again with this argument.
    static let argument = "--turn-on-containers"

    static func check() async throws -> PreviewSetup.Check {
        let missing = try await WslContainerControl.missingParts()
        if missing.contains(.newerApp) { return .appTooOld }
        return missing.isEmpty ? .ready : .partsMissing
    }

    /// Asks for an administrator, runs the installer and waits for it.
    static func turnOn() async -> PreviewSetup.Installation {
        switch await Task.detached(operation: { WindowsShell.runAsAdministrator(argument) }).value {
        case .ended(ExitCode.done): return .done
        case .ended(ExitCode.needsRestart): return .needsRestart
        case .ended(let code):
            await log("Microsoft's installer for WSL failed", code)
            return .failed
        case .notStarted(DWORD(ERROR_CANCELLED)): return .declined
        case .notStarted(let code):
            await log("Microsoft's installer for WSL did not start", code)
            return .failed
        }
    }

    /// The other process has no way to the app's log, so its exit code is the reason.
    private static func log(_ text: String, _ code: UInt32) async {
        await LogCenter.shared.append(source: "window", level: .error, text: "\(text): Windows error 0x\(String(code, radix: 16))")
    }

    /// The whole work of a process that ``turnOn()`` started.
    static func runAsAdministrator() -> Never {
        do {
            exit(Int32(try WslContainerControl.installMissingParts() ? ExitCode.needsRestart : ExitCode.done))
        } catch let failure as WslcFailure where failure.code != ExitCode.done {
            exit(Int32(bitPattern: failure.code))
        } catch {
            exit(1)
        }
    }

    private enum ExitCode {
        static let done: UInt32 = 0
        /// `ERROR_SUCCESS_REBOOT_REQUIRED`.
        static let needsRestart: UInt32 = 3010
    }
}
