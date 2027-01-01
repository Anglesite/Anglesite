#if os(Windows)
import CWslc
import Foundation
import WinSDK

/// A call to Microsoft's API that failed.
public struct WslcFailure: Error, CustomStringConvertible {
    /// What the call was for.
    public let call: String
    /// Windows' code for the reason.
    public let code: UInt32
    /// Windows' own text. It can be empty.
    public let message: String

    public var description: String {
        "\(call) failed (0x\(String(code, radix: 16)))\(message.isEmpty ? "" : ": \(message)")"
    }

    // The codes in wslcsdk.h, which Swift can't read because they are macros.
    static let imageNotFound: UInt32 = 0x8004_0601
    static let containerNotFound: UInt32 = 0x8004_0603
    static let containersTurnedOff: UInt32 = 0x8004_060C
    static let registryBlocked: UInt32 = 0x8004_060D
    /// `HCS_E_HYPERV_NOT_INSTALLED`. With all parts of Windows there, virtualization is off in the firmware.
    static let noVirtualization: UInt32 = 0x8037_0102
    /// `ERROR_SUCCESS_REBOOT_REQUIRED`.
    static let needsRestart: UInt32 = 0x8007_0BC2
    /// `ERROR_ALREADY_EXISTS`.
    static let alreadyExists: UInt32 = 0x8007_00B7
    /// `E_ABORT`, an answer to the API that stops a download.
    static let stop = HRESULT(bitPattern: 0x8000_4004)
}

/// Runs one call of the API, and throws when it fails.
func wslc(_ name: String, _ call: (UnsafeMutablePointer<PWSTR?>) -> HRESULT) throws {
    var message: PWSTR?
    let result = call(&message)
    defer { if let message { CoTaskMemFree(message) } }
    guard result < 0 else { return }
    throw WslcFailure(
        call: name, code: UInt32(bitPattern: result),
        message: message.map { String(decodingCString: $0, as: UTF16.self) } ?? "")
}

/// The same for a call that gives no text.
func wslc(_ name: String, _ call: () -> HRESULT) throws {
    try wslc(name) { _ in call() }
}

/// Memory for the settings of a call. The API's settings point to our strings and don't copy them.
final class WslcArena {
    private var blocks: [UnsafeMutableRawPointer] = []

    deinit { blocks.forEach { free($0) } }

    func array<T>(_ values: [T]) -> UnsafeMutablePointer<T> {
        let block = malloc(max(1, values.count * MemoryLayout<T>.stride))!
        blocks.append(block)
        let typed = block.bindMemory(to: T.self, capacity: values.count)
        typed.initialize(from: values, count: values.count)
        return typed
    }

    func ansi(_ string: String) -> UnsafePointer<CChar> { UnsafePointer(array(Array(string.utf8CString))) }
    func wide(_ string: String) -> UnsafePointer<WCHAR> { UnsafePointer(array(Array(string.utf16) + [0])) }
    func list(_ strings: [String]) -> UnsafeMutablePointer<UnsafePointer<CChar>?> { array(strings.map { Optional(ansi($0)) }) }
}

extension URL {
    /// `D:\site`, and not `/D:/site`.
    var windowsPath: String {
        withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } ?? path }
            .replacingOccurrences(of: "/", with: "\\")
    }
}
#endif
