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
        let code = await Task.detached { WindowsShell.runAsAdministrator(argument) }.value
        return switch code {
        case ExitCode.done: .done
        case ExitCode.needsRestart: .needsRestart
        case nil: .declined
        default: .failed
        }
    }

    /// The whole work of a process that ``turnOn()`` started.
    static func runAsAdministrator() -> Never {
        do {
            exit(Int32(try WslContainerControl.installMissingParts() ? ExitCode.needsRestart : ExitCode.done))
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("\(error)\n".utf8))
            exit(1)
        }
    }

    private enum ExitCode {
        static let done: UInt32 = 0
        /// `ERROR_SUCCESS_REBOOT_REQUIRED`.
        static let needsRestart: UInt32 = 3010
    }
}
