# WindowsUI

Swift code for the window parts of the [Windows App SDK](https://learn.microsoft.com/windows/apps/windows-app-sdk/) 2.7.2 (WinUI 3), and for [WebView2](https://learn.microsoft.com/microsoft-edge/webview2/). The Windows test window uses it ([#569](https://github.com/Anglesite/Anglesite/issues/569)).

Microsoft describes its parts in `winmd` files. [Swift/WinRT](https://github.com/thebrowsercompany/swift-winrt) reads these files and makes Swift code. The code is about 60 MB, so it is not in git. Make it one time on Windows, and again when a file in this folder changes:

```powershell
packaging\windows\WindowsUI\generate.ps1
```

You need the Windows SDK 10.0.26100, which comes with Swift's own instructions for Windows.

## Files

| File | Use |
| --- | --- |
| `generate.ps1` | Downloads Microsoft's packages, checks their checksums, and makes the code. |
| `types.txt` | The types that get Swift code. Add a line here to use one more control. |
| `excluded-types.txt` | Types for which the tool makes code that does not compile. |
| `Sources/WindowsUISupport` | The two parts that the tool does not make: how an app loads the Windows App Runtime, and how it uses WinUI's own controls. |

## Why not swift-winui

[swift-winui](https://github.com/moreSwift/swift-winui) was the first choice for the test window. Its code is for Windows App SDK 1.5, which [Microsoft stopped supporting in February 2025](https://learn.microsoft.com/windows/apps/windows-app-sdk/release-channels), and it has no tree list, command bar or message bar.

## Packages

| Package | License |
| --- | --- |
| [Microsoft.WindowsAppSDK](https://www.nuget.org/packages/Microsoft.WindowsAppSDK/2.7.2) 2.7.2: its parts WinUI, InteractiveExperiences, Foundation and Runtime | [Microsoft's terms](https://www.nuget.org/packages/Microsoft.WindowsAppSDK/2.7.2/License). An app may ship the runtime. |
| [Microsoft.Web.WebView2](https://www.nuget.org/packages/Microsoft.Web.WebView2/1.0.3719.77) 1.0.3719.77 | BSD-3-Clause |
| [TheBrowserCompany.SwiftWinRT](https://www.nuget.org/packages/TheBrowserCompany.SwiftWinRT/0.6.0) 0.6.0 | BSD-3-Clause. It is a tool: the code that it makes has its helper files. |
