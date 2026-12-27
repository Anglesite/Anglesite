#if canImport(WebKit)
import AnglesiteCore
import WebKit

/// Serves the pages of a preview that comes from the owner's Mac (#1208 P4) to a `WKWebView`.
///
/// Redirects need nothing here: the Mac's helper follows them. A live reload has no way through this
/// (it needs a WebSocket), so the owner reloads the preview to see a change.
@MainActor
public final class RemotePreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    private let loader: @MainActor @Sendable () async -> (any RemotePreviewLoading)?
    private var loads: [ObjectIdentifier: Task<Void, Never>] = [:]

    /// - Parameter loader: The current connection's loader, or `nil` when there is none.
    public init(loader: @escaping @MainActor @Sendable () async -> (any RemotePreviewLoading)?) {
        self.loader = loader
    }

    /// See `WKURLSchemeHandler`.
    public func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask)
        loads[id] = Task {
            do {
                try await self.load(urlSchemeTask)
                // WebKit raises an exception if a stopped task is told anything more.
                if !Task.isCancelled { urlSchemeTask.didFinish() }
            } catch {
                if !Task.isCancelled { urlSchemeTask.didFailWithError(error) }
            }
            // A stopped task's entry is gone, and its place may belong to a new task.
            if !Task.isCancelled { self.loads[id] = nil }
        }
    }

    /// See `WKURLSchemeHandler`.
    public func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        loads.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }

    private func load(_ task: any WKURLSchemeTask) async throws {
        let request = task.request
        guard let url = request.url, let loader = await loader() else { throw URLError(.notConnectedToInternet) }
        let answer = try await loader.load(
            method: request.httpMethod ?? "GET", path: Self.path(of: url),
            headers: request.allHTTPHeaderFields ?? [:], body: request.httpBody)
        try Task.checkCancellation()
        guard let response = HTTPURLResponse(
            url: url, statusCode: answer.status, httpVersion: "HTTP/1.1",
            headerFields: Self.headers(answer.headers))
        else { throw URLError(.badServerResponse) }
        task.didReceive(response)
        for try await data in answer.body {
            try Task.checkCancellation()
            task.didReceive(data)
        }
        try Task.checkCancellation()
    }

    /// The path with its query, still percent-encoded.
    static func path(of url: URL) -> String {
        let path = url.path(percentEncoded: true)
        let query = url.query(percentEncoded: true).map { "?" + $0 } ?? ""
        return (path.isEmpty ? "/" : path) + query
    }

    /// The answer's headers without the two that no longer fit: the body arrives decompressed.
    static func headers(_ headers: [String: String]) -> [String: String] {
        headers.filter { !["content-encoding", "content-length"].contains($0.key.lowercased()) }
    }
}
#endif
