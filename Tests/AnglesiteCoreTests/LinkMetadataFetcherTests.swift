import Foundation
import Testing
@testable import AnglesiteCore

/// Canned-response URLProtocol so the fetcher runs with no network — mirrors
/// `WorkerCatalogFetcherTests`' `WorkerCatalogStubURLProtocol`.
private final class LinkStubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var statusCode = 200
    nonisolated(unsafe) static var data = Data()
    nonisolated(unsafe) static var mimeType: String? = "text/html"
    nonisolated(unsafe) static var shouldFailToLoad = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if Self.shouldFailToLoad {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        var headers: [String: String] = [:]
        if let mime = Self.mimeType { headers["Content-Type"] = mime }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: Self.statusCode,
            httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkStubURLProtocol.self]
        return URLSession(configuration: config)
    }
}

@Suite("LinkMetadataFetcher", .serialized)  // stub state is static; keep cases sequential
struct LinkMetadataFetcherTests {
    private func reset(status: Int = 200, body: String = "", mime: String? = "text/html", fail: Bool = false) {
        LinkStubURLProtocol.statusCode = status
        LinkStubURLProtocol.data = Data(body.utf8)
        LinkStubURLProtocol.mimeType = mime
        LinkStubURLProtocol.shouldFailToLoad = fail
    }

    @Test("returns parsed metadata for an HTML page")
    func success() async throws {
        reset(body: #"<head><meta property="og:title" content="Hello"></head>"#)
        let fetcher = LinkMetadataFetcher(session: LinkStubURLProtocol.makeSession())
        let meta = try await fetcher.fetch(url: URL(string: "https://example.com/a")!)
        #expect(meta.title == "Hello")
    }

    @Test("non-2xx status throws")
    func httpError() async {
        reset(status: 404)
        let fetcher = LinkMetadataFetcher(session: LinkStubURLProtocol.makeSession())
        await #expect(throws: LinkMetadataFetchError.self) {
            _ = try await fetcher.fetch(url: URL(string: "https://example.com/missing")!)
        }
    }

    @Test("non-HTML content type throws")
    func nonHTML() async {
        reset(body: "%PDF-1.4", mime: "application/pdf")
        let fetcher = LinkMetadataFetcher(session: LinkStubURLProtocol.makeSession())
        await #expect(throws: LinkMetadataFetchError.self) {
            _ = try await fetcher.fetch(url: URL(string: "https://example.com/doc.pdf")!)
        }
    }

    @Test("transport failure propagates as an error")
    func transportFailure() async {
        reset(fail: true)
        let fetcher = LinkMetadataFetcher(session: LinkStubURLProtocol.makeSession())
        await #expect(throws: (any Error).self) {
            _ = try await fetcher.fetch(url: URL(string: "https://example.com/x")!)
        }
    }

    @Test("body beyond the byte cap is ignored, head metadata still parses")
    func byteCap() async throws {
        let head = #"<head><meta property="og:title" content="Capped"></head>"#
        reset(body: head + String(repeating: "x", count: LinkMetadataFetcher.maximumBodyBytes))
        let fetcher = LinkMetadataFetcher(session: LinkStubURLProtocol.makeSession())
        let meta = try await fetcher.fetch(url: URL(string: "https://example.com/big")!)
        #expect(meta.title == "Capped")
    }

    @Test("missing Content-Type still parses — servers that omit the header are common")
    func nilMIMEProceeds() async throws {
        reset(body: #"<head><meta property="og:title" content="No MIME"></head>"#, mime: nil)
        let fetcher = LinkMetadataFetcher(session: LinkStubURLProtocol.makeSession())
        let meta = try await fetcher.fetch(url: URL(string: "https://example.com/n")!)
        #expect(meta.title == "No MIME")
    }

    @Test("the title of an old page keeps its quotes and accents, whether the header or the page names the encoding", arguments: [
        ("text/html; charset=iso-8859-1", ""), ("text/html", "<meta charset=\"windows-1252\">"), ("text/html", ""),
    ])
    func oldEncoding(mime: String, meta: String) async throws {
        reset(mime: mime)
        // "“café”" in windows-1252.
        LinkStubURLProtocol.data = Data("<head>\(meta)<title>".utf8) + Data([0x93, 0x63, 0x61, 0x66, 0xE9, 0x94]) + Data("</title></head>".utf8)
        let fetcher = LinkMetadataFetcher(session: LinkStubURLProtocol.makeSession())
        let meta = try await fetcher.fetch(url: URL(string: "https://example.com/old")!)
        #expect(meta.title == "“café”")
    }

    @Test("og:image is resolved against the page URL and narrowed to http(s)")
    func imageResolution() {
        let page = URL(string: "https://example.com/blog/post/")!
        func resolved(_ raw: String?) -> String? {
            LinkMetadataFetcher.resolvedImageURL(raw, relativeTo: page)
        }
        #expect(resolved("https://cdn.example.com/card.jpg") == "https://cdn.example.com/card.jpg")
        #expect(resolved("/card.png") == "https://example.com/card.png")
        #expect(resolved("card.png") == "https://example.com/blog/post/card.png")
        // Scheme-relative inherits the page's scheme rather than resolving against nothing.
        #expect(resolved("//cdn.example.com/card.gif") == "https://cdn.example.com/card.gif")
        // `og:image` is page-controlled text: these must never reach the downloader.
        #expect(resolved("data:image/png;base64,AAAA") == nil)
        #expect(resolved("javascript:alert(1)") == nil)
        #expect(resolved("file:///etc/passwd") == nil)
        #expect(resolved(nil) == nil)
        #expect(resolved("") == nil)
    }

    @Test("fetched metadata carries an absolute og:image, resolved from a relative value")
    func fetchResolvesRelativeImage() async throws {
        reset(body: """
        <head><meta property="og:title" content="Hi">
        <meta property="og:image" content="/cards/hi.png"></head>
        """)
        let fetcher = LinkMetadataFetcher(session: LinkStubURLProtocol.makeSession())
        let meta = try await fetcher.fetch(url: URL(string: "https://example.com/deep/page")!)
        #expect(meta.imageURL == "https://example.com/cards/hi.png")
    }
}
