import Foundation
import WinSDK

/// Keeps the app to one process. A second start gives its site to the first one, and ends.
///
/// It uses a hidden window and not the Windows App SDK's `AppInstance`, whose call from the second process
/// needs a COM apartment that a thread of Swift doesn't have, and gives the site's path in a command line.
enum SingleInstance {
    private static let name = "io.dwk.anglesite"

    /// Gives this start to the app that runs already.
    ///
    /// - Returns: `false` when this is the only one, which then goes on.
    static func handOver() -> Bool {
        // Nobody closes it: Windows does that when the process ends.
        let isSecond = name.withCString(encodedAs: UTF16.self) {
            CreateMutexW(nil, false, $0) != nil && GetLastError() == DWORD(ERROR_ALREADY_EXISTS)
        }
        guard isSecond else { return false }
        // The path is relative to this process's folder, which the other one doesn't know.
        let site = CommandLine.arguments.dropFirst().first.map { URL(filePath: $0).absoluteString } ?? ""
        // The first one can still be on its way to its first window, or to its end.
        for _ in 0..<100 {
            if let window = name.withCString(encodedAs: UTF16.self, { FindWindowExW(onlyMessages, nil, $0, nil) }),
               send(site, to: window) { return true }
            Sleep(100)
        }
        return true
    }

    /// Opens the site of each later start in this process.
    static func takeLaterStarts() {
        name.withCString(encodedAs: UTF16.self) { name in
            var kind = WNDCLASSW()
            kind.lpszClassName = name
            kind.hInstance = GetModuleHandleW(nil)
            kind.lpfnWndProc = { window, message, wParam, lParam in
                guard message == UINT(WM_COPYDATA), let data = UnsafePointer<COPYDATASTRUCT>(bitPattern: Int(lParam))?.pointee else {
                    return DefWindowProcW(window, message, wParam, lParam)
                }
                let text = String(decoding: UnsafeRawBufferPointer(start: data.lpData, count: Int(data.cbData)), as: UTF8.self)
                Task { @MainActor in
                    Windows.shared.log("a later start gives \(text.isEmpty ? "no site" : text)")
                    Windows.shared.open(URL(string: text), from: nil)
                }
                return 1
            }
            RegisterClassW(&kind)
            CreateWindowExW(0, name, nil, 0, 0, 0, 0, 0, onlyMessages, nil, kind.hInstance, nil)
        }
    }

    private static func send(_ text: String, to window: HWND) -> Bool {
        // Only the process that the person started may put a window in front, and it can pass that on.
        var process: DWORD = 0
        GetWindowThreadProcessId(window, &process)
        AllowSetForegroundWindow(process)
        var bytes = Array(text.utf8)
        return bytes.withUnsafeMutableBytes { bytes in
            var data = COPYDATASTRUCT(dwData: 0, cbData: DWORD(bytes.count), lpData: bytes.baseAddress)
            return withUnsafePointer(to: &data) {
                SendMessageTimeoutW(window, UINT(WM_COPYDATA), 0, LPARAM(Int(bitPattern: $0)), UINT(SMTO_ABORTIFHUNG), 10_000, nil) != 0
            }
        }
    }

    /// `HWND_MESSAGE`, a macro that Swift does not import: the parent of windows that nobody sees.
    private static var onlyMessages: HWND? { HWND(bitPattern: -3) }
}
