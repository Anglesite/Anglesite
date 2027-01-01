import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Discovers a target URL's declared Webmention receiver endpoint per the webmention.org spec:
/// fetch the target once, prefer an HTTP `Link` header with `rel=webmention` (or the legacy
/// `rel="http://webmention.org/"` form), falling back to the first `<link>` or `<a>` element (in
/// document order) with `rel=webmention` in the HTML body. A relative endpoint URL is resolved
/// against the *final* response URL (after redirects), not the originally-requested target —
/// required for pages like webmention.rocks' redirect test.
public enum WebmentionEndpointDiscovery {
    /// Performs one HTTP request and returns its body + response. Throws on connection failure.
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// `nil` means the target declares no Webmention endpoint — not an error condition.
    public static func discover(target: URL, transport: Transport) async throws -> URL? {
        var request = URLRequest(url: target)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (data, http) = try await transport(request)
        let finalURL = http.url ?? target

        if let linkHeader = http.value(forHTTPHeaderField: "Link"),
           let endpoint = endpoint(fromLinkHeader: linkHeader, relativeTo: finalURL) {
            return endpoint
        }
        return endpoint(fromHTML: WebText.html(data, response: http), relativeTo: finalURL)
    }

    // MARK: Link header

    static func endpoint(fromLinkHeader header: String, relativeTo baseURL: URL) -> URL? {
        for value in splitLinkHeaderValues(header) {
            guard let start = value.firstIndex(of: "<"),
                  let end = value.firstIndex(of: ">"),
                  start < end
            else { continue }
            let urlString = String(value[value.index(after: start)..<end])
            let params = String(value[value.index(after: end)...])
            guard let rel = attributeValue("rel", in: params), isWebmentionRel(rel) else { continue }
            return URL(string: urlString, relativeTo: baseURL)?.absoluteURL
        }
        return nil
    }

    /// Splits a `Link` header on top-level commas — commas inside `<...>` (the URL itself) don't
    /// separate link-values.
    private static func splitLinkHeaderValues(_ header: String) -> [String] {
        var values: [String] = []
        var depth = 0
        var current = ""
        for char in header {
            switch char {
            case "<":
                depth += 1
                current.append(char)
            case ">":
                depth -= 1
                current.append(char)
            case "," where depth == 0:
                values.append(current)
                current = ""
            default:
                current.append(char)
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { values.append(current) }
        return values
    }

    // MARK: HTML

    static func endpoint(fromHTML html: String, relativeTo baseURL: URL) -> URL? {
        for attrs in HTMLLinkAttributeScanning.tagAttributeStrings(in: html) {
            guard let rel = attributeValue("rel", in: attrs), isWebmentionRel(rel) else { continue }
            guard let href = attributeValue("href", in: attrs) else { continue }
            if let url = URL(string: href, relativeTo: baseURL)?.absoluteURL {
                return url
            }
        }
        return nil
    }

    // MARK: Shared attribute/rel helpers

    private static let legacyWebmentionRels: Set<String> = [
        "http://webmention.org/", "https://webmention.org/",
        "http://webmention.org", "https://webmention.org",
    ]

    private static func isWebmentionRel(_ rel: String) -> Bool {
        rel.split(whereSeparator: { $0.isWhitespace }).contains { token in
            token.caseInsensitiveCompare("webmention") == .orderedSame
                || legacyWebmentionRels.contains(String(token).lowercased())
        }
    }

    private static func attributeValue(_ name: String, in source: String) -> String? {
        HTMLLinkAttributeScanning.attributeValue(name, in: source)
    }
}
