import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// (AnglesiteCore is in the Linux portable target set).
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Why a metadata fetch failed — surfaced as a quiet inline note in the compose sheet, never a
/// blocking error (spec §6: capture always proceeds with the bare URL).
public struct LinkMetadataFetchError: Error, Sendable, Equatable {
    public let reason: String
    public init(reason: String) { self.reason = reason }
}

/// Fetches a web page and scrapes ``LinkMetadata`` out of its head via ``LinkMetadataParser``.
/// Host-side URLSession (the app sandbox already holds `com.apple.security.network.client`) so
/// capture works with no site runtime running — the launcher flow's requirement (spec §3.1).
/// Stateless, so a `Sendable` struct; `session` is injectable for `URLProtocol`-stubbed tests.
public struct LinkMetadataFetcher: Sendable {
    /// Read cap: link metadata lives in the document head; bounding what we hand the parser
    /// keeps memory flat on hostile or enormous pages.
    public static let maximumBodyBytes = 2 * 1024 * 1024

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            // Ephemeral: no cookies, no credentials, no cache — this is a metadata peek at an
            // arbitrary URL, not a browsing session.
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = NetworkTimeouts.linkMetadataRequest
            config.timeoutIntervalForResource = NetworkTimeouts.linkMetadataResource
            self.session = URLSession(configuration: config)
        }
    }

    public func fetch(url: URL) async throws -> LinkMetadata {
        var request = URLRequest(url: url)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LinkMetadataFetchError(reason: "Not an HTTP response")
        }
        guard (200...299).contains(http.statusCode) else {
            throw LinkMetadataFetchError(reason: "The page responded with HTTP \(http.statusCode)")
        }
        if let mime = http.mimeType, !mime.localizedCaseInsensitiveContains("html") {
            throw LinkMetadataFetchError(reason: "That link isn't a web page (\(mime))")
        }
        let html = WebText.html(data.prefix(Self.maximumBodyBytes), response: http)
        var metadata = LinkMetadataParser.parse(html: html)
        // Resolve `og:image` here rather than in the parser: relative and protocol-relative values
        // are common and only mean something next to the URL the bytes actually came from — which
        // is the *final* URL after redirects, not necessarily the one the caller passed (#1451).
        metadata.imageURL = Self.resolvedImageURL(metadata.imageURL, relativeTo: http.url ?? url)
        return metadata
    }

    /// `raw` resolved against `pageURL` and narrowed to http(s), or nil.
    ///
    /// The scheme gate is the point of this being a separate step: `og:image` is page-controlled
    /// text, so a `data:`/`javascript:`/`file:` value must never reach the downloader — and a
    /// scheme-relative `//cdn/card.png` has to inherit the page's scheme rather than resolve
    /// against nothing. Pure, so the whole table is unit-testable without a network.
    static func resolvedImageURL(_ raw: String?, relativeTo pageURL: URL) -> String? {
        guard let raw, !raw.isEmpty,
              let resolved = URL(string: raw, relativeTo: pageURL)?.absoluteURL,
              let scheme = resolved.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              resolved.host?.isEmpty == false
        else { return nil }
        return resolved.absoluteString
    }
}
