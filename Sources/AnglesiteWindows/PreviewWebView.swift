import AnglesiteBridgeCore
import AnglesiteCore
import Foundation
import WebView2Core
import WinSDK
import WinUI

/// WebView2 adapter for the page bridge: the Windows twin of `AnglesiteBridge`'s WKWebView stack and
/// of `AnglesiteLinux`'s `PreviewWebView`. The message schema and its routing are in the portable
/// `WYSIWYGOpsDispatcher`; this type only carries a page's message there and the answer back.
///
/// It injects no engine bundle yet, because there is no Windows block editor to host it (#569).
final class PreviewWebView {
    /// The view to put in the window.
    let view = WebView2()

    private let handlers: WYSIWYGOpsDispatcher.Handlers
    private let logCenter: LogCenter
    /// What the control said when it started the browser: 0, or a Windows error code.
    private var startResult: HRESULT = 0
    private var site: URL?
    private var watchesPages = false

    /// Gives a page `window.webkit.messageHandlers.wysiwyg`, the one name that the page scripts use
    /// on every platform. WebView2's own channel is `window.chrome.webview`.
    private static let bridgeScript = """
        window.webkit = { messageHandlers: { \(WYSIWYGOpsDispatcher.scriptMessageNamespace): {
          postMessage: (body) => window.chrome.webview.postMessage(body)
        } } };
        """

    init(handlers: WYSIWYGOpsDispatcher.Handlers, logCenter: LogCenter = .shared) {
        self.handlers = handlers
        self.logCenter = logCenter
        view.webMessageReceived.addHandler { [weak self] _, args in
            guard let json = args?.webMessageAsJson else { return }
            // The JSON crosses into the task, not the decoded `Any`, which isn't `Sendable`.
            Task { @MainActor in await self?.receive(json) }
        }
        view.coreWebView2Initialized.addHandler { [weak self] _, args in
            self?.startResult = args?.exception ?? 0
        }
    }

    /// Starts the browser and shows `html`. Call it once the view is in a window that is open.
    @MainActor
    func show(html: String) async {
        guard await startBrowser() != nil else { return }
        try? view.navigateToString(html)
    }

    /// Starts the browser and shows the home page of a site.
    @MainActor
    func show(site: URL) async {
        self.site = site
        guard let browser = await startBrowser() else { return }
        if !watchesPages {
            watchesPages = true
            browser.navigationCompleted.addHandler { [weak self] browser, args in
                let page = browser?.source ?? ""
                let result = args?.isSuccess == true ? "opened" : "did not open"
                Task { @MainActor in await self?.log("\(page) \(result)") }
            }
        }
        open(path: "/")
    }

    /// Shows a page of the site. It does nothing while the test page shows.
    func open(path: String) {
        guard let site, let url = URL(string: path, relativeTo: site) else { return }
        try? view.coreWebView2?.navigate(url.absoluteString)
    }

    @MainActor
    private func startBrowser() async -> CoreWebView2? {
        if let browser = view.coreWebView2 { return browser }
        do {
            // This call throws nothing when the browser can't start: only the event has the reason.
            try await view.ensureCoreWebView2Async().get()
            guard let browser = view.coreWebView2 else {
                await log("The web view did not start: Windows error 0x\(String(UInt32(bitPattern: startResult), radix: 16))")
                return nil
            }
            _ = try await browser.addScriptToExecuteOnDocumentCreatedAsync(Self.bridgeScript).get()
            return browser
        } catch {
            await log("The web view did not start: \(error)")
            return nil
        }
    }

    @MainActor
    private func receive(_ json: String) async {
        guard let body = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed) else {
            await log("undecodable script message: \(json)")
            return
        }
        switch await WYSIWYGOpsDispatcher.dispatch(body: body, via: nil, handlers: handlers) {
        case .writingHelpReply(let requestId, let outcome):
            await reply("_handleWritingHelpReply", requestId: requestId, payload: outcome)
        case .log(let message, let isWarning):
            await log(message, stream: isWarning ? .stderr : .stdout)
        case .rejected(let reason):
            await log("rejected message: \(reason)")
        case let other:
            await log("no consumer in the test window for \(other)")
        }
    }

    /// Calls `window.__anglesiteWysiwygHost?.<callback>?.(<requestId>, <payload>)` in the page, as
    /// the other two adapters do.
    @MainActor
    private func reply(_ callback: String, requestId: String, payload: some Encodable) async {
        do {
            let id = String(decoding: try JSONEncoder().encode(requestId), as: UTF8.self)
            let value = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
            let script = "window.__anglesiteWysiwygHost?.\(callback)?.(\(id), \(value))"
            _ = try await view.executeScriptAsync(script).get()
        } catch {
            await log("\(callback) reply for id=\(requestId) failed: \(error)")
        }
    }

    private func log(_ text: String, stream: LogCenter.Stream = .stderr) async {
        await logCenter.append(source: "bridge-webview2", stream: stream, text: text)
        // The test window has no Debug pane. Not `print`, whose text waits in a buffer.
        try? FileHandle.standardError.write(contentsOf: Data("bridge-webview2: \(text)\n".utf8))
    }
}
