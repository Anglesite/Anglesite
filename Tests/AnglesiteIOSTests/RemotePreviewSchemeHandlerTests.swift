#if canImport(WebKit)
import AnglesiteCore
import AnglesiteTestSupport
import Foundation
import Testing
import WebKit
@testable import AnglesiteIOS

/// The preview's pages from the owner's Mac (#1208 P4).
@MainActor
@Suite("RemotePreviewSchemeHandler", .timeLimit(.minutes(1)))
struct RemotePreviewSchemeHandlerTests {
    /// What WebKit would hand in, and what it would be told.
    private final class FakeTask: NSObject, WKURLSchemeTask {
        let request: URLRequest
        private(set) var response: URLResponse?
        private(set) var body = Data()
        private(set) var isFinished = false
        private(set) var error: (any Error)?

        init(_ url: String) { request = URLRequest(url: URL(string: url)!) }

        func didReceive(_ response: URLResponse) { self.response = response }
        func didReceive(_ data: Data) { body += data }
        func didFinish() { isFinished = true }
        func didFailWithError(_ error: any Error) { self.error = error }
    }

    private struct FakeMac: RemotePreviewLoading {
        func load(
            method: String, path: String, headers: [String: String], body: Data?
        ) async throws -> RemotePreviewResponse {
            let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
            continuation.yield(Data("\(method) ".utf8))
            continuation.yield(Data(path.utf8))
            continuation.finish()
            return RemotePreviewResponse(
                status: 404, headers: ["Content-Type": "text/html", "Content-Encoding": "gzip", "content-length": "3"],
                body: stream)
        }
    }

    @Test("answers with the Mac's page, and leaves out headers that no longer fit")
    func serves() async throws {
        let handler = RemotePreviewSchemeHandler { FakeMac() }
        let task = FakeTask("anglesite-p2p://site/caf%C3%A9/?draft=1")
        handler.webView(WKWebView(), start: task)
        try await waitUntil("the page is there") { task.isFinished }
        #expect(String(decoding: task.body, as: UTF8.self) == "GET /caf%C3%A9/?draft=1")
        let response = try #require(task.response as? HTTPURLResponse)
        #expect(response.statusCode == 404)
        #expect(response.value(forHTTPHeaderField: "Content-Type") == "text/html")
        #expect(response.value(forHTTPHeaderField: "Content-Encoding") == nil)
        #expect(response.value(forHTTPHeaderField: "Content-Length") == nil)
    }

    @Test("without a connection, the page fails to load")
    func noConnection() async throws {
        let handler = RemotePreviewSchemeHandler { nil }
        let task = FakeTask("anglesite-p2p://site/")
        handler.webView(WKWebView(), start: task)
        try await waitUntil("the load fails") { task.error != nil }
        #expect(!task.isFinished)
    }

    @Test("a stopped load is told nothing more")
    func stops() async throws {
        let (gate, open) = AsyncStream<Void>.makeStream()
        var isAsked = false
        let handler = RemotePreviewSchemeHandler {
            for await _ in gate { break }
            isAsked = true
            return FakeMac()
        }
        let task = FakeTask("anglesite-p2p://site/")
        handler.webView(WKWebView(), start: task)
        handler.webView(WKWebView(), stop: task)
        open.yield()
        try await waitUntil("the loader has answered") { isAsked }
        for _ in 0..<100 { await Task.yield() }
        #expect(task.response == nil)
        #expect(!task.isFinished)
        #expect(task.error == nil)
    }
}
#endif
