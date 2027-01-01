import Foundation
import UWP
import WinSDK
import WindowsFoundation

/// What the app asks of Windows itself: the browser, File Explorer, the clipboard, a restart.
enum WindowsShell {
    /// Opens a web page in the owner's browser. It opens nothing else, because a page of a site can ask
    /// for any address.
    static func openInBrowser(_ url: URL) {
        guard ["http", "https", "mailto"].contains(url.scheme?.lowercased()) else { return }
        _ = execute(file: url.absoluteString)
    }

    /// Opens the folder that `file` is in, with `file` selected.
    static func showInExplorer(_ file: URL) {
        let path = file.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } ?? file.path }
        _ = execute(file: "explorer.exe", parameters: "/select,\"\(path.replacingOccurrences(of: "/", with: "\\"))\"")
    }

    static func copy(_ text: String) throws {
        let package = DataPackage()
        try package.setText(text)
        try Clipboard.setContent(package)
        // Without this the text goes away with the app.
        try Clipboard.flush()
    }

    /// What came of a program that ran as an administrator.
    enum Administrated {
        /// The program's exit code.
        case ended(UInt32)
        /// Windows' error. `ERROR_CANCELLED` means that nobody gave the rights.
        case notStarted(UInt32)
    }

    /// Runs this program again with the rights of an administrator, and waits for its end.
    static func runAsAdministrator(_ argument: String) -> Administrated {
        var failure: DWORD = 0
        guard let process = execute(verb: "runas", file: programPath, parameters: argument, waits: true, failure: &failure) else {
            return .notStarted(failure)
        }
        defer { CloseHandle(process) }
        WaitForSingleObject(process, INFINITE)
        var code: DWORD = 1
        GetExitCodeProcess(process, &code)
        return .ended(code)
    }

    /// Restarts Windows, which opens this program again with `arguments` after the person signs in. Each
    /// app can first ask about work that isn't saved.
    static func restart(openingWith arguments: String) {
        _ = arguments.withCString(encodedAs: UTF16.self) { RegisterApplicationRestart($0, 0) }
        _ = execute(file: "shutdown.exe", parameters: "/g /soft /t 0")
    }

    /// The parts of a command line, by Windows' own rules.
    static func arguments(of line: String) -> [String] {
        guard !line.isEmpty else { return [] }
        var count: Int32 = 0
        guard let parts = line.withCString(encodedAs: UTF16.self, { CommandLineToArgvW($0, &count) }) else { return [] }
        defer { LocalFree(parts) }
        return (0..<Int(count)).compactMap { parts[$0].map { String(decodingCString: $0, as: UTF16.self) } }
    }

    /// The scale of the screen that a window is on, where 1 is 100%.
    static func scale(ofWindow id: UInt64) -> Double {
        let dots = GetDpiForWindow(HWND(bitPattern: UInt(id)))
        return dots == 0 ? 1 : Double(dots) / 96
    }

    /// The folder with this program and its parts.
    static let programFolder = URL(filePath: programPath).deletingLastPathComponent()

    private static var programPath: String {
        var buffer = [WCHAR](repeating: 0, count: 32768)
        GetModuleFileNameW(nil, &buffer, DWORD(buffer.count))
        return String(decodingCString: buffer, as: UTF16.self)
    }

    /// - Returns: The new process when `waits` is set and it started.
    private static func execute(
        verb: String = "open", file: String, parameters: String = "", waits: Bool = false, failure: UnsafeMutablePointer<DWORD>? = nil
    ) -> HANDLE? {
        verb.withCString(encodedAs: UTF16.self) { verb in
            file.withCString(encodedAs: UTF16.self) { file in
                parameters.withCString(encodedAs: UTF16.self) { parameters in
                    var info = SHELLEXECUTEINFOW()
                    info.cbSize = DWORD(MemoryLayout<SHELLEXECUTEINFOW>.size)
                    info.fMask = ULONG(waits ? SEE_MASK_NOCLOSEPROCESS : 0)
                    info.lpVerb = verb
                    info.lpFile = file
                    info.lpParameters = parameters
                    info.nShow = SW_SHOWNORMAL
                    guard ShellExecuteExW(&info) else {
                        failure?.pointee = GetLastError()
                        return nil
                    }
                    return info.hProcess
                }
            }
        }
    }
}
