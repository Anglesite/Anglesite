import AnglesiteBridgeCore
import AnglesiteCore
import AnglesiteShellCore
import Foundation
import WebView2Core
import WinSDK
import WinUI
import WindowsFoundation

/// The preview: a WebView2 with the page bridge. It is the Windows twin of `AnglesiteBridge`'s
/// WKWebView stack and of `AnglesiteLinux`'s `PreviewWebView`. The message schema and its routing are in
/// the portable `WYSIWYGOpsDispatcher`; this type only carries a page's message there and the answer back.
///
/// It injects no engine bundle yet, because the block editor comes next (#569).
@MainActor
final class PreviewWebView {
    /// The view to put in the window.
    let view = WebView2()

    /// A page opened, or didn't: its address, and whether the preview can go back and forward.
    var pageChanged: () -> Void = {}
    /// The page got the keys of a command.
    var perform: (ShellCommand) -> Void = { _ in }

    /// Which page of the site shows. ``pageChanged`` comes after a change.
    private(set) var location: PreviewLocation
    private(set) var canGoBack = false
    private(set) var canGoForward = false

    private let handlers: WYSIWYGOpsDispatcher.Handlers
    private let logCenter: LogCenter
    private var site: URL?
    private var appearance = PreviewAppearance.system
    private var zoom = 1.0
    private var zoomScript: String?
    private var isZooming = false
    /// What the control said when it started the browser: 0, or a Windows error code.
    private var startResult: HRESULT = 0

    init(route: String?, handlers: WYSIWYGOpsDispatcher.Handlers = .init(), logCenter: LogCenter = .shared) {
        location = PreviewLocation(route: route)
        (self.handlers, self.logCenter) = (handlers, logCenter)
        try? AutomationProperties.setName(view, "Preview")
        view.webMessageReceived.addHandler { [weak self] _, args in
            guard let json = args?.webMessageAsJson else { return }
            // The JSON crosses into the task, not the decoded `Any`, which isn't `Sendable`.
            Task { @MainActor in await self?.receive(json) }
        }
        view.coreWebView2Initialized.addHandler { [weak self] _, args in
            let result = args?.exception ?? 0
            ui { self?.startResult = result }
        }
    }

    // MARK: Pages

    /// Shows the site whose preview is at `url`, at the page of ``location``.
    ///
    /// - Returns: `false` when the browser didn't start. The log has the reason.
    func show(site url: URL) async -> Bool {
        site = url
        guard let browser = await startBrowser() else { return false }
        navigate(browser, to: location.url(base: url))
        return true
    }

    /// Shows a page of the site, or keeps it for the time when the preview is there.
    func open(route: String) {
        let again = location.request(route, base: site, shown: shown)
        guard let site, let browser = view.coreWebView2 else { return }
        navigate(browser, to: again ?? location.url(base: site))
    }

    func back() { try? view.coreWebView2?.goBack() }
    func forward() { try? view.coreWebView2?.goForward() }
    func reload() { try? view.coreWebView2?.reload() }

    /// The address that shows now.
    var shown: URL? { view.coreWebView2.flatMap { URL(string: $0.source) } }

    private func navigate(_ browser: CoreWebView2, to url: URL) {
        if let shown, PreviewNavigation.isShowing(url, in: shown) { return }
        try? browser.navigate(url.absoluteString)
    }

    private func loaded(_ succeeded: Bool) async {
        let page = shown
        if succeeded {
            if case .page(let route) = location.landing(at: page, base: site) { _ = location.follow(to: route, base: site) }
        } else {
            location.loadDidFail(cancelled: false)
        }
        await log("\(page?.absoluteString ?? "") \(succeeded ? "opened" : "did not open")", level: succeeded ? .info : .warn)
        pageChanged()
    }

    // MARK: View

    /// Shows the page in light or dark. Chromium then answers the page's `prefers-color-scheme` with it,
    /// so the site's own rules apply at once and nothing is added to the page.
    func set(appearance: PreviewAppearance) async {
        self.appearance = appearance
        guard let browser = view.coreWebView2 else { return }
        let value = appearance == .system ? "" : appearance.rawValue
        do {
            _ = try await browser.callDevToolsProtocolMethodAsync(
                "Emulation.setEmulatedMedia", #"{"features":[{"name":"prefers-color-scheme","value":"\#(value)"}]}"#).get()
        } catch {
            await log("the appearance did not change: \(error)")
        }
    }

    /// Makes the page larger or smaller. `nil` is its own size.
    func zoom(by factor: Double?) async {
        zoom = factor.map { min(max(zoom * $0, 0.25), 5) } ?? 1
        // A key that is held changes the size faster than the browser does. One change runs at a time, and
        // then the newest size, so that no script of an old size stays.
        guard let browser = view.coreWebView2, !isZooming else { return }
        isZooming = true
        defer { isZooming = false }
        var shown: Double?
        while shown != zoom {
            shown = zoom
            await apply(zoom: zoom, in: browser)
        }
    }

    private func apply(zoom: Double, in browser: CoreWebView2) async {
        // WinUI's web view has no zoom of its own. A style sheet outside the document changes no element,
        // so the editor never sees it.
        let script = """
            (() => {
              const sheet = window.__anglesiteZoom ??= new CSSStyleSheet();
              sheet.replaceSync(':root { zoom: \(zoom) }');
              if (!document.adoptedStyleSheets.includes(sheet)) document.adoptedStyleSheets.push(sheet);
            })()
            """
        do {
            if let old = zoomScript {
                zoomScript = nil
                try browser.removeScriptToExecuteOnDocumentCreated(old)
            }
            zoomScript = zoom == 1 ? nil : try await browser.addScriptToExecuteOnDocumentCreatedAsync(script).get()
            _ = try await browser.executeScriptAsync(script).get()
        } catch {
            await log("the size did not change: \(error)")
        }
    }

    // MARK: Browser

    /// Gives a page `window.webkit.messageHandlers.wysiwyg`, the one name that the page scripts use
    /// on every platform. WebView2's own channel is `window.chrome.webview`.
    private static let bridgeScript = """
        window.webkit = { messageHandlers: { \(WYSIWYGOpsDispatcher.scriptMessageNamespace): {
          postMessage: (body) => window.chrome.webview.postMessage(body)
        } } };
        """

    /// Sends the keys of the app's commands to the app. A web view keeps all keys while the focus is in
    /// it, and WinUI's web view has no event for them.
    private static let keyScript: String = {
        let commands = ShellCommand.allCases.flatMap { command in
            command.shortcuts.map { shortcut -> [String: Any] in
                let held = shortcut.modifiers
                return [
                    "keys": shortcut.virtualKeys, "ctrl": held.contains(.control), "shift": held.contains(.shift),
                    "alt": held.contains(.alt), "command": command.rawValue,
                ]
            }
        }
        let json = (try? JSONSerialization.data(withJSONObject: commands, options: .sortedKeys)) ?? Data("[]".utf8)
        return """
            (() => {
              const commands = \(String(decoding: json, as: UTF8.self));
              window.addEventListener('keydown', (event) => {
                const wanted = commands.find((c) => c.keys.includes(event.keyCode)
                  && c.ctrl === event.ctrlKey && c.shift === event.shiftKey && c.alt === event.altKey);
                if (!wanted || event.defaultPrevented) return;
                event.preventDefault();
                window.chrome.webview.postMessage({ \(commandKey): wanted.command });
              });
            })();
            """
    }()
    private nonisolated static let commandKey = "anglesiteCommand"

    private func startBrowser() async -> CoreWebView2? {
        if let browser = view.coreWebView2 { return browser }
        do {
            // This call throws nothing when the browser can't start: only the event has the reason.
            try await view.ensureCoreWebView2Async().get()
            guard let browser = view.coreWebView2 else {
                await log("The web view did not start: Windows error 0x\(String(UInt32(bitPattern: startResult), radix: 16))")
                return nil
            }
            // The browser's own keys are the app's commands.
            browser.settings.areBrowserAcceleratorKeysEnabled = false
            browser.settings.isZoomControlEnabled = false
            browser.settings.isStatusBarEnabled = false
            for script in [Self.bridgeScript, Self.keyScript] {
                _ = try await browser.addScriptToExecuteOnDocumentCreatedAsync(script).get()
            }
            watch(browser)
            await set(appearance: appearance)
            return browser
        } catch {
            await log("The web view did not start: \(error)")
            return nil
        }
    }

    private func watch(_ browser: CoreWebView2) {
        browser.navigationCompleted.addHandler { [weak self] _, args in
            let succeeded = args?.isSuccess == true
            // A page that gives way to the next one has no result of its own.
            if args?.webErrorStatus == .operationCanceled { return }
            Task { @MainActor in await self?.loaded(succeeded) }
        }
        browser.historyChanged.addHandler { [weak self] browser, _ in
            let (back, forward) = (browser?.canGoBack == true, browser?.canGoForward == true)
            ui {
                guard let self else { return }
                (self.canGoBack, self.canGoForward) = (back, forward)
                self.pageChanged()
            }
        }
        // A link that wants a new window goes to the owner's browser.
        browser.newWindowRequested.addHandler { _, args in
            args?.handled = true
            if let url = args.flatMap({ URL(webAddress: $0.uri) }) { WindowsShell.openInBrowser(url) }
        }
    }

    // MARK: Messages

    private func receive(_ json: String) async {
        guard let body = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed) else {
            await log("undecodable script message: \(json)")
            return
        }
        if let name = (body as? [String: Any])?[Self.commandKey] as? String {
            if let command = ShellCommand(rawValue: name) { perform(command) }
            return
        }
        switch await WYSIWYGOpsDispatcher.dispatch(body: body, via: nil, handlers: handlers) {
        case .writingHelpReply(let requestId, let outcome):
            await reply("_handleWritingHelpReply", requestId: requestId, payload: outcome)
        case .log(let message, let isWarning):
            await log(message, level: isWarning ? .warn : .info)
        case .rejected(let reason):
            await log("rejected message: \(reason)")
        case let other:
            await log("no consumer yet for \(other)")
        }
    }

    /// Calls `window.__anglesiteWysiwygHost?.<callback>?.(<requestId>, <payload>)` in the page, as
    /// the other two adapters do.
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

    private func log(_ text: String, level: ConsoleLevel = .warn) async {
        await logCenter.append(source: "bridge-webview2", level: level, text: text)
    }
}
