import AnglesiteBridgeCore
import AnglesiteShellCore
import Foundation
import WinSDK

/// The clipboard, as Copy, Cut and Paste of a block use it. Windows' newer interface for it can't be read
/// without a wait, so this is the older one.
@MainActor
final class WindowsClipboard: WYSIWYGPasteboard {
    /// The window that puts something on the clipboard.
    private let window: HWND?
    private static let html = format("HTML Format")
    private static let block = format("io.dwk.anglesite.block")

    /// - Parameter id: The window's id, which is its handle.
    init(window id: UInt64) { window = HWND(bitPattern: UInt(id)) }

    var changeCount: Int { Int(GetClipboardSequenceNumber()) }

    func write(html: String, plainText: String, block: Data?) {
        withClipboard {
            EmptyClipboard()
            let text = Array(plainText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n").utf16) + [0]
            put(text.withUnsafeBytes { Data($0) }, as: UINT(CF_UNICODETEXT))
            put(ClipboardHTML.data(for: html) + [0], as: Self.html)
            if let block { put(block, as: Self.block) }
        }
    }

    func add(block: Data) { withClipboard { put(block, as: Self.block) } }

    func block() -> Data? {
        withClipboard {
            guard let handle = GetClipboardData(Self.block), let bytes = GlobalLock(handle) else { return nil }
            defer { GlobalUnlock(handle) }
            // Windows can give more bytes than were put there. The block is JSON, which has no zeros.
            return Data(bytes: bytes, count: Int(GlobalSize(handle))).prefix { $0 != 0 }
        } ?? nil
    }

    private func put(_ data: Data, as format: UINT) {
        guard let handle = GlobalAlloc(UINT(GMEM_MOVEABLE | GMEM_ZEROINIT), SIZE_T(data.count)) else { return }
        guard let bytes = GlobalLock(handle) else {
            GlobalFree(handle)
            return
        }
        data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
        GlobalUnlock(handle)
        // The clipboard owns it from now on, but not when it refuses it.
        if SetClipboardData(format, handle) == nil { GlobalFree(handle) }
    }

    /// Another app can have the clipboard for a moment.
    @discardableResult
    private func withClipboard<T>(_ work: () -> T) -> T? {
        for _ in 0..<10 {
            if OpenClipboard(window) {
                defer { CloseClipboard() }
                return work()
            }
            Sleep(10)
        }
        return nil
    }

    private static func format(_ name: String) -> UINT { name.withCString(encodedAs: UTF16.self) { RegisterClipboardFormatW($0) } }
}
