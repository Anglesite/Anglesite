import Foundation

/// The new address of each item that the import brings over, so that the links between posts and pages
/// stay in the new site and don't open the old one (#1615).
struct ImportedLinks: Sendable {
    private var addresses: [String: String] = [:]

    /// - Parameters:
    ///   - classified: The items of the new site. A draft has no address that a link can open.
    ///   - siteURL: The address of the old site. The new one always has a home page too.
    init(_ classified: [ClassifiedItem], siteURL: String = "") {
        for item in classified where !item.item.hadPassword {
            guard let url = URLComponents(string: item.item.sourceURL), let key = Self.key(url, query: url.query) else { continue }
            addresses[key] = addresses[key] ?? RedirectsEmitter.servedPath(for: item.destination)
        }
        if let home = URLComponents(string: siteURL).flatMap({ Self.key($0, query: nil) }), addresses[home] == nil { addresses[home] = "/" }
    }

    /// The Markdown with the links to these items changed to their new addresses.
    func rewriting(_ markdown: String) -> String {
        guard !addresses.isEmpty else { return markdown }
        // Turndown writes a parenthesis in an address with a backslash.
        return markdown.replacing(#/\]\(((?:\\.|[^()\s\\])+)(?=[\s)])/#) { link -> String in
            let old = String(link.output.1).replacing(#/\\(.)/#) { String($0.output.1) }
            guard let url = URLComponents(string: old), let new = address(of: url) else { return String(link.output.0) }
            return "](" + new + (url.percentEncodedFragment.map { "#" + $0 } ?? "")
        }
    }

    private func address(of url: URLComponents) -> String? {
        if let key = Self.key(url, query: url.query), let address = addresses[key] { return address }
        // A query such as `?utm_source=` doesn't change the page. With no path, it is the page: `/?p=12`.
        guard url.query != nil, url.path.count > 1, let key = Self.key(url, query: nil) else { return nil }
        return addresses[key]
    }

    private static func key(_ url: URLComponents, query: String?) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let path = url.path.split(separator: "/").joined(separator: "/")
        return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) + "/" + path + (query.map { "?" + $0 } ?? "")
    }
}
