import CWinRT
import Foundation
import WinSDK

/// Loads Microsoft's Windows App Runtime, which holds the window parts, into an app that has no
/// MSIX package. An app in an MSIX package names the runtime in its manifest and needs none of this.
public enum WindowsAppRuntime {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    private typealias Initialize = @convention(c) (UInt32, PCWSTR?, UInt64, Int32) -> HRESULT

    /// Finds an installed runtime with the same major version, which is new enough, and adds it to
    /// this process. With none, Windows shows a message with a link to get it.
    public static func load() throws {
        var length: UInt32 = 0
        guard GetCurrentPackageFullName(&length, nil) == APPMODEL_ERROR_NO_PACKAGE else { return }
        guard let path = Bundle.module.path(forResource: "Microsoft.WindowsAppRuntime.Bootstrap", ofType: "dll"),
            let library = path.replacingOccurrences(of: "/", with: "\\").withCString(encodedAs: UTF16.self, LoadLibraryW),
            let function = GetProcAddress(library, "MddBootstrapInitialize2")
        else { throw Failure(description: "Microsoft.WindowsAppRuntime.Bootstrap.dll did not load: Windows error \(GetLastError())") }

        // WINDOWSAPPSDK_RELEASE_MAJORMINOR and WINDOWSAPPSDK_RUNTIME_VERSION_UINT64 of 2.7.2, and
        // MddBootstrapInitializeOptions_OnNoMatch_ShowUI.
        let result = unsafeBitCast(function, to: Initialize.self)(0x0002_0007, nil, 0x0002_0007_0002_0000, 0x0008)
        guard result >= 0 else {
            throw Failure(description: "No Windows App Runtime 2.7.2 or later: Windows error 0x\(String(UInt32(bitPattern: result), radix: 16))")
        }
    }
}
