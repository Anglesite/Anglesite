// swift-tools-version: 6.2
// Swift code for the window parts of the Windows App SDK (WinUI 3) and for WebView2. README.md in
// this folder says how it is made. Only Sources/WindowsUISupport is in git.
import PackageDescription

/// Made by generate.ps1, in Swift 5 style.
func generated(_ name: String, _ dependencies: [Target.Dependency]) -> Target {
    .target(
        name: name, dependencies: ["CWinRT"] + dependencies, path: "Sources/Generated/\(name)",
        swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-suppress-warnings"])])
}

let package = Package(
    name: "WindowsUI",
    products: [.library(name: "WindowsUI", targets: ["WinUI", "WebView2Core", "WinAppSDK", "UWP", "WindowsFoundation", "WindowsUISupport"])],
    targets: [
        .target(name: "CWinRT", path: "Sources/Generated/CWinRT"),
        generated("WindowsFoundation", []),
        generated("UWP", ["WindowsFoundation"]),
        generated("WinAppSDK", ["UWP", "WindowsFoundation"]),
        generated("WebView2Core", ["UWP", "WindowsFoundation"]),
        generated("WinUI", ["WebView2Core", "WinAppSDK", "UWP", "WindowsFoundation"]),
        .target(
            name: "WindowsUISupport",
            dependencies: ["CWinRT", "WinUI", "WinAppSDK", "UWP", "WindowsFoundation"],
            resources: [
                .copy("Generated/Microsoft.WindowsAppRuntime.Bootstrap.dll"),
                .copy("Generated/Microsoft.Web.WebView2.Core.dll"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
