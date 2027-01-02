import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Composes the URL the live-preview WKWebView should load when a page route is requested
/// (e.g. by `PreviewSiteIntent`). Pure and `AnglesiteCore`-scoped so it's unit-testable on CI —
/// the App-target glue that calls it (`PreviewModel`) is not.
public enum PreviewNavigation {
    /// The absolute preview URL for `route` against the dev-server `base`.
    /// `route` is treated as a site-absolute path; `base`'s scheme/host/port are preserved, and so
    /// is its path: a Control Worker serves each site's preview below `/__anglesite/preview/<siteID>`.
    /// An empty route or `"/"` returns `base` (the site root). A query string or fragment in
    /// `route` (e.g. `/about?preview=1#top`) is carried over to the result rather than being
    /// percent-encoded into the path.
    public static func targetURL(base: URL, route: String) -> URL {
        let trimmed = route.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/" else { return base }
        let normalized = trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
        guard var comps = URLComponents(url: base, resolvingAgainstBaseURL: false),
              let routeComps = URLComponents(string: normalized) else { return base }
        let basePath = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        comps.path = basePath + routeComps.path
        comps.query = routeComps.query
        comps.fragment = routeComps.fragment
        return comps.url ?? base
    }

    /// Query-parameter key the app appends to force `EsiInclude`'s dev-preview shim into the
    /// "unprocessed" state (spec §4a) — must match `esi-dev-shim.ts`'s `esiPreviewIsUnprocessed`.
    public static let esiPreviewQueryKey = "esiPreview"

    /// The value paired with ``esiPreviewQueryKey`` to request the "unprocessed" state — must
    /// also match `esi-dev-shim.ts`, which string-compares it when deciding whether to leave
    /// `<esi:include>` tags unexpanded.
    public static let esiPreviewUnprocessedValue = "unprocessed"

    /// Appends (or replaces) the `esiPreview=unprocessed` query item on `url` when `unprocessed`
    /// is `true`; returns `url` unchanged when `false`. Existing query items are preserved.
    public static func applyingEsiPreviewMode(_ url: URL, unprocessed: Bool) -> URL {
        guard unprocessed else { return url }
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = (comps.queryItems ?? []).filter { $0.name != esiPreviewQueryKey }
        items.append(URLQueryItem(name: esiPreviewQueryKey, value: esiPreviewUnprocessedValue))
        comps.queryItems = items
        return comps.url ?? url
    }

    // MARK: - Which page is open

    /// The site's route that `url` shows, percent-encoded as in `url`, or `nil` when `url` is not in
    /// the preview that `base` serves. The reverse of ``targetURL(base:route:)``, without the query
    /// and the fragment: they don't change which page it is.
    public static func route(of url: URL, base: URL) -> String? {
        guard let shown = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let root = URLComponents(url: base, resolvingAgainstBaseURL: false),
              shown.scheme == root.scheme, shown.host == root.host, shown.port == root.port
        else { return nil }
        let prefix = root.percentEncodedPath.hasSuffix("/")
            ? String(root.percentEncodedPath.dropLast()) : root.percentEncodedPath
        guard shown.percentEncodedPath.hasPrefix(prefix) else { return nil }
        let route = String(shown.percentEncodedPath.dropFirst(prefix.count))
        if route.isEmpty { return "/" }
        return route.hasPrefix("/") ? route : nil
    }

    /// Whether two routes name the same page. A slash at the end and percent-encoding make no
    /// difference: the content graph has `/visit`, a link can have `/visit/`.
    public static func isSamePage(_ route: String, _ other: String) -> Bool {
        pageKey(route) == pageKey(other)
    }

    private static func pageKey(_ route: String) -> String {
        let decoded = route.removingPercentEncoding ?? route
        return decoded.hasSuffix("/") ? String(decoded.dropLast()) : decoded
    }

    /// Whether a web view that shows `shown` needs no load for `target`: it is the same page, in the
    /// same ESI preview mode, and `target` asks for no query or place of its own. So the app can
    /// follow a link that the owner clicked, and the page doesn't load a second time.
    public static func isShowing(_ target: URL, in shown: URL) -> Bool {
        guard let wanted = URLComponents(url: target, resolvingAgainstBaseURL: false),
              let current = URLComponents(url: shown, resolvingAgainstBaseURL: false),
              wanted.scheme == current.scheme, wanted.host == current.host, wanted.port == current.port,
              isSamePage(wanted.percentEncodedPath, current.percentEncodedPath), wanted.fragment == nil
        else { return false }
        let esi = { (parts: URLComponents) in (parts.queryItems ?? []).filter { $0.name == esiPreviewQueryKey } }
        return (wanted.queryItems ?? []).count == esi(wanted).count && esi(wanted) == esi(current)
    }

    /// Waits until the preview has a page, at most ten seconds. It finds a new file by itself.
    ///
    /// - Parameters:
    ///   - url: The page in the preview.
    ///   - ask: Gives the status that the preview answers with. `nil` is no answer.
    public static func waits(for url: URL, ask: @Sendable (URL) async -> Int? = { await status(of: $0) }) async {
        let clock = ContinuousClock()
        let end = clock.now + .seconds(10)
        while clock.now < end, !Task.isCancelled {
            if let status = await ask(url), status != 404 { return }
            try? await clock.sleep(for: .milliseconds(200))
        }
    }

    /// The status of the preview's answer.
    public static func status(of url: URL) async -> Int? {
        #if canImport(Darwin)
        (try? await URLSession.shared.data(from: url).1 as? HTTPURLResponse)?.statusCode
        #else
        try? await LocalHTTP.answer(to: URLRequest(url: url, timeoutInterval: 5)).status
        #endif
    }
}
