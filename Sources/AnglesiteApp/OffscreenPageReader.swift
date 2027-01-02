import AnglesiteCore
import WebKit

/// Opens the pages of an old website in a web view that nobody sees, and takes their content out with
/// `JS/import-engine` after the scripts of the page ran (#1615).
///
/// The web view starts without cookies and a sign-in, says the name of Anglesite, and never leaves the
/// website. A check that wants a person isn't opened at all.
@MainActor
final class OffscreenPageReader: NSObject, PageReading, WKNavigationDelegate {
    private static let size = CGSize(width: 1440, height: 1000)
    /// How long one page may take to load, and the engine to read it.
    private static let limit: Duration = .seconds(45)

    private let website: OldWebsite
    private let script: String
    private let explain: PageFinder.VisitPage
    /// Apart from the page's own scripts, which can't change the engine.
    private let world = WKContentWorld.world(name: "anglesite-import")
    private var load: Once<Result<Void, any Error>>?
    private var shown: WKWebView?

    /// - Parameters:
    ///   - website: The old website.
    ///   - bundle: Has the engine.
    ///   - explain: Opens a page without its scripts, to find out why the web view didn't get it.
    /// - Returns: `nil` when the app was built without the engine.
    init?(website: OldWebsite, bundle: Bundle = .main, explain: PageFinder.VisitPage? = nil) {
        guard let script = OffscreenHTMLConverter.importEngineSource(bundle: bundle) else { return nil }
        self.website = website
        self.script = script
        self.explain = explain ?? PageFinder.plainVisit()
        super.init()
    }

    func read(_ page: URL) async throws -> PageCapture {
        guard await PageFinder.canOpen(page) else { throw URLError(.unsupportedURL) }
        // Each page gets a web view of its own. The last one can still be busy with a script, could open
        // something while this page loads, and has cookies that this page would get.
        let webView = makeWebView()
        shown = webView
        defer { close() }
        do {
            try await open(page, in: webView)
            return try await capture(in: webView)
        } catch is Refused {
            // The header fields say that the page isn't there, and its text can say why.
            _ = try await explain(page)
            throw URLError(.badServerResponse)
        }
    }

    private func close() {
        shown?.navigationDelegate = nil
        shown?.stopLoading()
        shown = nil
    }

    /// An answer that isn't a page, which ``explain`` has to look at.
    private struct Refused: Error {}

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.applicationNameForUserAgent = Self.applicationName
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // A web view in no window otherwise stops after a few seconds.
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.userContentController.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        let webView = WKWebView(frame: CGRect(origin: .zero, size: Self.size), configuration: configuration)
        webView.navigationDelegate = self
        return webView
    }

    /// The name that `robots.txt` has for the app, and where to read what it is.
    static let applicationName = "\(RobotsRules.product) (+https://github.com/Anglesite/Anglesite)"

    // MARK: - One page

    private func open(_ page: URL, in webView: WKWebView) async throws {
        let result: Result<Void, any Error> = await withCheckedContinuation { continuation in
            let load = Once(continuation, timeLimit: Self.limit, late: .failure(URLError(.timedOut)))
            self.load = load
            webView.load(URLRequest(url: page))
        }
        load = nil
        try result.get()
    }

    private func capture(in webView: WKWebView) async throws -> PageCapture {
        var json = await runEngine(in: webView)
        if json == nil {
            // A script can send the visitor to another page of the site, which ends the engine in this one.
            let end = ContinuousClock.now + Self.limit
            repeat { try await Task.sleep(for: .milliseconds(200)) } while webView.isLoading && ContinuousClock.now < end
            json = await runEngine(in: webView)
        }
        guard let json else { throw URLError(.timedOut) }
        return try JSONDecoder().decode(PageCapture.self, from: Data(json.utf8))
    }

    private func runEngine(in webView: WKWebView) async -> String? {
        await withCheckedContinuation { continuation in
            let answer = Once<String?>(continuation, timeLimit: Self.limit, late: nil)
            Task {
                let value = try? await webView.callAsyncJavaScript(
                    "return await window.__anglesiteImportCapture()", arguments: [:], in: nil, contentWorld: world) as? String
                answer.resume(value)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        load?.resume(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        fail(with: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        fail(with: error)
    }

    /// A script can send the visitor to another page while the first one loads. WebKit then cancels the first
    /// one, and the other one comes.
    private func fail(with error: any Error) {
        guard (error as? URLError)?.code != .cancelled else { return }
        load?.resume(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        load?.resume(.failure(URLError(.cannotParseResponse)))
    }

    /// Also a redirect comes here. One to another website ends the page, and so does one into the owner's
    /// own network.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let frame = action.targetFrame else { return .cancel } // A new window.
        guard let url = action.request.url else { return .allow }
        guard frame.isMainFrame else {
            // A part of the page, such as a map, can't open the owner's own network either.
            guard ["http", "https"].contains(url.scheme?.lowercased()) else { return .allow }
            return await PageFinder.canOpen(url) ? .allow : .cancel
        }
        guard website.contains(url.absoluteString) else {
            load?.resume(.failure(PageFinder.VisitError.left(.otherSite)))
            return .cancel
        }
        return await PageFinder.canOpen(url) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else { return .allow }
        guard let answer = response.response as? HTTPURLResponse else { return .cancel }
        do {
            try PageFinder.check(Data(), answer)
            return .allow
        } catch let error as PageFinder.VisitError where error != .left(.locked) {
            load?.resume(.failure(error))
        } catch {
            // The page can also be a check for robots, which only its text says.
            load?.resume(.failure(Refused()))
        }
        return .cancel
    }
}
