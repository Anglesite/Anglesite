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
@MainActor
final class PreviewWebView: EditorPage {
    /// The view to put in the window.
    let view = WebView2()

    /// A page opened, or didn't: its address, and whether the preview can go back and forward.
    var pageChanged: () -> Void = {}
    /// The preview starts to leave its page.
    var willLeavePage: () -> Void = {}
    /// The page of this route is there, and its scripts are.
    var didShow: (_ route: String) async -> Void = { _ in }
    /// For when it shows something else than a page of the site.
    var didLeaveSite: () -> Void = {}
    /// The page got the keys of a command, whose name this is.
    var perform: (String) -> Void = { _ in }
    /// The editor's script in the page says something, as JSON.
    var receive: (_ json: String) async -> Void = { _ in }

    /// Which page of the site shows. ``pageChanged`` comes after a change.
    private(set) var location: PreviewLocation
    private(set) var canGoBack = false
    private(set) var canGoForward = false

    private let engine: String?
    private let logCenter: LogCenter
    private var site: URL?
    private var appearance = PreviewAppearance.system
    private var zoom = 1.0
    private var zoomScript: String?
    private var isZooming = false
    /// What the control said when it started the browser: 0, or a Windows error code.
    private var startResult: HRESULT = 0

    /// - Parameters:
    ///   - engine: The block editor's script (`ShellModel.engineSource`). Without it, the pages only show.
    ///   - logCenter: The log.
    init(engine: String?, logCenter: LogCenter = .shared) {
        location = PreviewLocation(route: nil)
        (self.engine, self.logCenter) = (engine, logCenter)
        try? AutomationProperties.setName(view, "Preview")
        view.webMessageReceived.addHandler { [weak self] _, args in
            guard let args else { return }
            let (source, json) = (args.source, args.webMessageAsJson)
            Task { @MainActor in await self?.take(json, from: source) }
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
            if case .page(let route) = location.landing(at: page, base: site) {
                _ = location.follow(to: route, base: site)
                Task { await didShow(route) }
            } else {
                didLeaveSite()
            }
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
        if (window === window.top) window.webkit = { messageHandlers: { \(WYSIWYGOpsDispatcher.scriptMessageNamespace): {
          postMessage: (body) => window.chrome.webview.postMessage(body)
        } } };
        """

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
            let keys = PageScript.keys(send: "((name) => window.chrome.webview.postMessage({ \(Self.commandKey): name }))")
            for script in [Self.bridgeScript, PageScript.rememberTexts, keys] + (engine.map { [PageScript.whenLoaded($0)] } ?? []) {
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
        browser.navigationStarting.addHandler { [weak self] _, _ in ui { self?.willLeavePage() } }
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

    /// Only the site's own pages can use the editor and most commands. A link can lead anywhere.
    private func take(_ json: String, from source: String) async {
        let (body, source) = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], URL(string: source))
        let name = body?[Self.commandKey] as? String
        let isOurs = if let site, let source { (source.scheme, source.host, source.port) == (site.scheme, site.host, site.port) } else { false }
        guard isOurs || name.map(PageScript.isForAnyPage) == true else {
            return await log("a page that isn't the site's sent a message, which the app ignores")
        }
        if let name { perform(name) } else { await receive(json) }
    }

    // MARK: Editor

    // All calls go through the developer protocol, so that they arrive in the order that they were made.

    func run(_ script: String) {
        guard let browser = view.coreWebView2 else { return }
        _ = try? browser.callDevToolsProtocolMethodAsync("Runtime.evaluate", PageScript.run(script))
    }

    func call(_ body: String, arguments: [String: Any], in world: WYSIWYGPageWorld) async throws -> Any? {
        let context = world == .isolated ? try await isolatedWorld() : nil
        return try PageScript.value(
            of: try await protocolCall("Runtime.evaluate", PageScript.call(body, arguments: arguments, context: context)))
    }

    func find(_ query: String, backwards: Bool, found: @escaping @MainActor (Bool) -> Void) {
        Task {
            // The parts are: the words, in any letter case, backwards, and on from the other end.
            let reply = try? await call(
                "return window.find(query, false, backwards, true)", arguments: ["query": query, "backwards": backwards], in: .page)
            found(reply as? Bool == true)
        }
    }

    func focus() { _ = try? view.focus(.programmatic) }

    /// Lets the page believe that it has the focus while a menu of the window has it. Otherwise the edit of
    /// a text ends when a menu opens, and its commands are for the whole block then.
    func keepFocus(_ keeps: Bool) {
        _ = try? view.coreWebView2?.callDevToolsProtocolMethodAsync(
            "Emulation.setFocusEmulationEnabled", PageScript.json(["enabled": keeps]))
    }

    func perform(_ command: BrowserCommand) {
        focus()
        let event: [String: Any] = ["type": "keyDown", "commands": [command.rawValue]]
        _ = try? view.coreWebView2?.callDevToolsProtocolMethodAsync("Input.dispatchKeyEvent", PageScript.json(event))
    }

    private func protocolCall(_ method: String, _ parameters: String) async throws -> String {
        guard let answer = try await view.coreWebView2?.callDevToolsProtocolMethodAsync(method, parameters).get() else {
            throw PageScript.Failure(description: "the web view is not there")
        }
        return answer
    }

    /// Makes a world for one call, because a page that gives way to the next one takes its worlds along.
    private func isolatedWorld() async throws -> Int {
        func object(_ json: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] ?? [:] }
        let tree = try object(await protocolCall("Page.getFrameTree", "{}"))["frameTree"] as? [String: Any]
        let frame = (tree?["frame"] as? [String: Any])?["id"] as? String ?? ""
        let world = try object(await protocolCall("Page.createIsolatedWorld", PageScript.json(["frameId": frame, "worldName": "Anglesite"])))
        guard let id = world["executionContextId"] as? Int else { throw PageScript.Failure(description: "no world for a script") }
        return id
    }

    private func log(_ text: String, level: ConsoleLevel = .warn) async {
        await logCenter.append(source: "bridge-webview2", level: level, text: text)
    }
}
