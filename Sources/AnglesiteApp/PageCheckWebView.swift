import AppKit
import WebKit
import AnglesiteCore

/// Opens the site's pages one by one in a web view that nobody sees, and runs axe-core in each
/// (`Resources/PageCheck`). It opens them from the preview's server, so it needs no second browser,
/// and nothing of it goes into the owner's site.
///
/// The web view is as wide as a window on a Mac, so what only a phone shows, such as a menu behind a
/// button, isn't checked.
@MainActor
final class PageCheckWebView: NSObject, PageChecking, WKNavigationDelegate {
    private static let size = CGSize(width: 1280, height: 900)
    /// How long one page may take to load, and the check to run in it.
    private static let limit: Duration = .seconds(20)
    /// After this many pages in a row that don't open, the server is gone and the rest won't open either.
    private static let maxFailuresInARow = 3

    private let base: URL
    private let scripts: [WKUserScript]
    /// Apart from the page's own scripts: the page can't change axe-core, and axe-core can't change the page's.
    private let world: WKContentWorld
    private var load: Once<Bool>?

    /// `nil` when the app was built without the check.
    init?(base: URL, bundle: Bundle = .main) {
        guard let sources = Self.sources(bundle: bundle) else { return nil }
        let world = WKContentWorld.world(name: "anglesite-page-check")
        self.base = base
        self.world = world
        scripts = sources.map {
            WKUserScript(source: $0, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world)
        }
        super.init()
    }

    /// axe-core and then the script that runs it.
    static func sources(bundle: Bundle) -> [String]? {
        guard let folder = bundle.resourceURL?.appendingPathComponent("PageCheck") else { return nil }
        let sources = ["axe.min.js", "page-check.js"].compactMap {
            try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8)
        }
        return sources.count == 2 ? sources : nil
    }

    func check(routes: [String]) async throws -> [PageCheck.Page] {
        let webView = makeWebView()
        defer {
            webView.navigationDelegate = nil
            webView.stopLoading()
        }
        var pages: [PageCheck.Page] = []
        var failuresInARow = 0
        for route in routes {
            try Task.checkCancellation()
            if let page = await check(route, in: webView) {
                pages.append(page)
                failuresInARow = 0
            } else {
                failuresInARow += 1
                if failuresInARow == Self.maxFailuresInARow { break }
            }
        }
        return pages
    }

    private func check(_ route: String, in webView: WKWebView) async -> PageCheck.Page? {
        webView.appearance = PreviewAppearance.light.nsAppearance
        guard await open(PreviewNavigation.targetURL(base: base, route: route), in: webView),
              // A page that sends its visitors to another website has nothing to check.
              let shown = webView.url, PreviewNavigation.route(of: shown, base: base) != nil,
              let light = await report(contrastOnly: false, in: webView)
        else { return nil }
        webView.appearance = PreviewAppearance.dark.nsAppearance
        return PageCheck.Page(route: route, light: light, dark: await report(contrastOnly: true, in: webView))
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // The owner's own visit to the preview can have put a page in dark mode, or closed a banner.
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        // A web view in no window otherwise stops after a few seconds.
        configuration.preferences.inactiveSchedulingPolicy = .none
        for script in scripts { configuration.userContentController.addUserScript(script) }
        let webView = WKWebView(frame: CGRect(origin: .zero, size: Self.size), configuration: configuration)
        webView.navigationDelegate = self
        return webView
    }

    // MARK: - One page

    private func open(_ url: URL, in webView: WKWebView) async -> Bool {
        let isOpen = await withCheckedContinuation { continuation in
            let load = Once(continuation, timeLimit: Self.limit, late: false)
            self.load = load
            webView.load(URLRequest(url: url))
        }
        load = nil
        if !isOpen { webView.stopLoading() }
        return isOpen
    }

    private func report(contrastOnly: Bool, in webView: WKWebView) async -> PageCheck.Report? {
        let json: String? = await withCheckedContinuation { continuation in
            let answer = Once<String?>(continuation, timeLimit: Self.limit, late: nil)
            Task {
                let value = try? await webView.callAsyncJavaScript(
                    "return await window.__anglesitePageCheck(contrastOnly)",
                    arguments: ["contrastOnly": contrastOnly], in: nil, contentWorld: world) as? String
                answer.resume(value)
            }
        }
        return json.flatMap { try? JSONDecoder().decode(PageCheck.Report.self, from: Data($0.utf8)) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        load?.resume(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        load?.resume(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        load?.resume(false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        load?.resume(false)
    }

    /// An error page is not the page that visitors get.
    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        let status = (navigationResponse.response as? HTTPURLResponse)?.statusCode ?? 200
        return navigationResponse.isForMainFrame && status >= 400 ? .cancel : .allow
    }
}

/// Resumes a continuation with the first answer, or with `late` when none comes in time: WebKit gives
/// no answer at all for a page whose scripts never end.
@MainActor
private final class Once<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>, timeLimit: Duration, late: Value) {
        self.continuation = continuation
        Task {
            try? await Task.sleep(for: timeLimit)
            resume(late)
        }
    }

    func resume(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
