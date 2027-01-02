import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The company or the program that a website runs on (#1615). It decides how the owner takes the
/// content out of it.
public enum WebsiteHost: String, Sendable, CaseIterable {
    case wordPressCom, wordPress, squarespace, wix, goDaddy, webflow, shopify, blogger, ghost, substack
    /// Another one, or one that the home page doesn't show.
    case other

    /// What the host calls itself, or `nil` for ``other``.
    public var name: String? {
        switch self {
        case .wordPressCom: "WordPress.com"
        case .wordPress: "WordPress"
        case .squarespace: "Squarespace"
        case .wix: "Wix"
        case .goDaddy: "GoDaddy"
        case .webflow: "Webflow"
        case .shopify: "Shopify"
        case .blogger: "Blogger"
        case .ghost: "Ghost"
        case .substack: "Substack"
        case .other: nil
        }
    }

    /// Whether the host makes a file that ``WXRParser`` reads.
    public var hasExportFile: Bool { [.wordPressCom, .wordPress, .squarespace].contains(self) }

    /// Whether the rules of the host let a program read the pages of a website one after the other. The
    /// others name that in their terms, or nobody read their terms yet: see the table in
    /// `docs/superpowers/specs/2026-12-31-website-import-capture-design.md`.
    public var allowsAutomaticCopy: Bool { [.wordPressCom, .wordPress, .blogger, .other].contains(self) }

    /// The host's own page about its export file.
    public var exportHelp: URL? {
        switch self {
        case .wordPressCom: URL(string: "https://wordpress.com/support/export/")
        case .wordPress: URL(string: "https://wordpress.org/documentation/article/tools-export-screen/")
        case .squarespace: URL(string: "https://support.squarespace.com/hc/en-us/articles/206566687-Exporting-your-site")
        default: nil
        }
    }

    /// Finds the host in the home page of a website.
    ///
    /// - Parameters:
    ///   - url: The address of the home page, after redirects.
    ///   - html: The home page.
    ///   - headers: The header fields of the answer, with lowercase names.
    public static func detect(url: URL, html: String, headers: [String: String] = [:]) -> WebsiteHost {
        let address = url.host?.lowercased() ?? ""
        let domains: [(String, WebsiteHost)] = [
            (".wordpress.com", .wordPressCom), (".squarespace.com", .squarespace), (".wixsite.com", .wix), (".godaddysites.com", .goDaddy),
            (".webflow.io", .webflow), (".myshopify.com", .shopify), (".blogspot.com", .blogger), (".ghost.io", .ghost), (".substack.com", .substack),
        ]
        if let match = domains.first(where: { address.hasSuffix($0.0) }) { return match.1 }

        // The page's own word for it, which most programs write.
        let generator = html.matches(of: #/<meta\b[^>]*>/#.ignoresCase()).map { $0.output.lowercased() }
            .filter { $0.contains(#/name\s*=\s*["']?generator/#) }.joined(separator: " ")
        let generators: [(String, WebsiteHost)] = [
            ("wix.com", .wix), ("go daddy", .goDaddy), ("godaddy", .goDaddy), ("webflow", .webflow), ("blogger", .blogger), ("ghost", .ghost),
            ("wordpress.com", .wordPressCom), ("wordpress", .wordPress),
        ]
        if let match = generators.first(where: { generator.contains($0.0) }) {
            return match.1 == .wordPress && isWordPressCom(headers) ? .wordPressCom : match.1
        }

        // The addresses of scripts and styles. Another website can also show a picture or a link from a
        // host, so these are only the parts that each page of the host has.
        let marks: [(String, WebsiteHost)] = [
            ("static.squarespace_context", .squarespace), ("<!-- this is squarespace. -->", .squarespace), ("assets.squarespace.com", .squarespace),
            ("static.parastorage.com", .wix), ("cdn.shopify.com/shopifycloud", .shopify), ("shopify.theme", .shopify),
            ("data-wf-site=", .webflow), ("img1.wsimg.com/blobby", .goDaddy), ("substackcdn.com/bundle", .substack),
            ("/wp-content/", .wordPress), ("/wp-includes/", .wordPress), ("/wp-json/", .wordPress),
        ]
        let page = html.lowercased()
        guard let match = marks.first(where: { page.contains($0.0) }) else {
            return headers["link"]?.contains("api.w.org") == true ? .wordPress : .other
        }
        return match.1 == .wordPress && isWordPressCom(headers) ? .wordPressCom : match.1
    }

    private static func isWordPressCom(_ headers: [String: String]) -> Bool {
        headers["host-header"]?.lowercased().contains("wordpress.com") == true
    }
}

/// A website that its owner wants to move: its address, and what it runs on.
public struct OldWebsite: Sendable, Equatable {
    /// The address of the home page, after redirects.
    public var url: URL
    public var host: WebsiteHost
    /// The HTML of the home page.
    public var homePage: String

    public init(url: URL, host: WebsiteHost, homePage: String = "") {
        self.url = url
        self.host = host
        self.homePage = homePage
    }

    /// Whether the address is on this website, with or without `www.`.
    public func contains(_ address: String) -> Bool {
        func name(_ host: String?) -> Substring? {
            host.map { $0.lowercased() }.map { $0.hasPrefix("www.") ? $0.dropFirst(4) : $0[...] }
        }
        guard let other = name(URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines))?.host) else { return false }
        return other == name(url.host)
    }

    /// Why a website can't be found.
    public enum Problem: Error, Equatable {
        /// The text isn't the address of a public website.
        case notAnAddress
        /// Nothing answers there, or it answers with an error.
        case noAnswer(String)
    }

    /// Sends a request. It must not follow a redirect to a private address.
    public typealias Transport = @Sendable (URLRequest, _ cap: Int) async throws -> (Data, HTTPURLResponse)

    /// The web address in what the owner typed, which can be without `https://`.
    public static func address(from text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.firstMatch(of: #/^[A-Za-z][A-Za-z0-9+.-]*:\/\//#) == nil { text = "https://" + text }
        guard !text.contains(where: \.isWhitespace), var parts = URLComponents(string: text), parts.user == nil, parts.password == nil,
              let host = parts.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        if parts.scheme?.lowercased() == "http" { parts.scheme = "https" }
        parts.path = "/"
        parts.query = nil
        parts.fragment = nil
        guard let url = parts.url, url.scheme == "https", WXRAssetDownloader.isSafe(url) else { return nil }
        return url
    }

    /// Opens the home page one time, as a browser does, and finds the host.
    ///
    /// - Parameters:
    ///   - text: What the owner typed.
    ///   - transport: Sends the request. ``standardTransport`` when it is `nil`.
    /// - Throws: ``Problem``.
    public static func find(_ text: String, transport: Transport? = nil) async throws -> OldWebsite {
        guard let address = address(from: text) else { throw Problem.notAnAddress }
        let transport = transport ?? standardTransport
        let (data, answer): (Data, HTTPURLResponse)
        do {
            (data, answer) = try await transport(request(address), 5 * 1024 * 1024)
        } catch {
            throw Problem.noAnswer(error.localizedDescription)
        }
        let headers = Dictionary(
            answer.allHeaderFields.map { ("\($0.key)".lowercased(), "\($0.value)") }, uniquingKeysWith: { first, _ in first })
        let url = answer.url ?? address
        let html = String(decoding: data, as: UTF8.self)
        let host = WebsiteHost.detect(url: url, html: html, headers: headers)
        // A page that says "no" can still show who answers.
        guard (200...299).contains(answer.statusCode) || host != .other else { throw Problem.noAnswer("status \(answer.statusCode)") }
        return OldWebsite(url: url, host: host, homePage: html)
    }

    /// The paths of the pages in the public site map, which a host makes for search engines.
    ///
    /// - Returns: `nil` when there is no site map, or when a part of it can't be read: a page that is only
    ///   in that part would look like one that is switched off.
    public func publicPaths(transport: Transport? = nil) async -> Set<String>? {
        let transport = transport ?? Self.standardTransport
        guard var next = URL(string: "/sitemap.xml", relativeTo: url).map({ [$0.absoluteURL] }) else { return nil }
        var paths: Set<String> = []
        var read = 0
        while let map = next.popLast() {
            read += 1
            guard read <= 50, WXRAssetDownloader.isSafe(map), map.host == url.host,
                  let (data, answer) = try? await transport(Self.request(map), 20 * 1024 * 1024), (200...299).contains(answer.statusCode)
            else { return nil }
            let (isIndex, texts) = Self.readSiteMap(String(decoding: data, as: UTF8.self))
            let addresses = texts.compactMap { URL(string: $0) }
            if isIndex { next += addresses } else { paths.formUnion(addresses.map(SwitchedOffPage.path(of:))) }
        }
        return paths.isEmpty ? nil : paths
    }

    /// The addresses in a site map, which are those of other site maps when it is an index.
    static func readSiteMap(_ text: String) -> (isIndex: Bool, addresses: [String]) {
        let addresses = text.matches(of: #/<loc>\s*(?:<!\[CDATA\[)?\s*([^<\]]+?)\s*(?:\]\]>)?\s*<\/loc>/#)
            .map { decodeHTMLEntities(String($0.output.1)) }
        return (text.contains("<sitemapindex"), addresses)
    }

    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(WaybackMachine.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    /// No cookies, no cache, and no redirect to a private address.
    public static let standardTransport: Transport = { request, cap in
        let session = URLSession(
            configuration: CappedHTTPTransport.configuration(
                requestTimeout: NetworkTimeouts.wxrAssetRequest, resourceTimeout: NetworkTimeouts.wxrAssetResource),
            delegate: WXRAssetDownloader.SafeRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await CappedHTTPTransport.fetch(request, session: session, cap: cap) { _ in URLError(.dataLengthExceedsMaximum) }
    }
}

/// A page or a post that is in the export file and not in the public site map. Squarespace gives a page
/// that its owner switched off the same status as an open one, so only the owner can say what it is.
public struct SwitchedOffPage: Sendable, Equatable, Identifiable {
    /// The address without the scheme and `www.`, which tells the pages of the site apart.
    public var id: String
    /// The title, or the address of a page without one.
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    /// Whether the files are from Squarespace, which is the only host that puts these pages in its file with
    /// no mark. Its pictures are always at its own addresses.
    public static func isPossible(in exports: [(channel: WXRChannel, entries: [WXREntry])]) -> Bool {
        let addresses = ["squarespace-cdn.com/", "static1.squarespace.com/"]
        return exports.contains { export in
            export.channel.link?.contains(".squarespace.com") == true || export.entries.contains { entry in
                addresses.contains { entry.attachmentURL?.contains($0) == true || entry.contentEncoded.contains($0) }
            }
        }
    }

    /// Compares an export with the public site map.
    ///
    /// - Parameters:
    ///   - exports: The files of one site.
    ///   - publicPaths: The pages in the site map. See ``OldWebsite/publicPaths(transport:)``.
    ///   - homePage: The HTML of the home page, which shows whether the page at `/home` is that one.
    /// - Returns: The pages that aren't public, or `nil` when the site map has no page of the export, so
    ///   that the two can't be compared.
    public static func find(
        in exports: [(channel: WXRChannel, entries: [WXREntry])], publicPaths: Set<String>, homePage: String = ""
    ) -> [SwitchedOffPage]? {
        var pages: [SwitchedOffPage] = []
        var seen: Set<String> = []
        var matches = 0
        for export in exports {
            for entry in export.entries where entry.status == "publish" && !entry.hasPassword && ["post", "page"].contains(entry.postType) {
                let address = WXRRung.address(of: entry, in: export.channel)
                let id = WXRRung.addressKey(address)
                guard seen.insert(id).inserted, let url = URL(string: address) else { continue }
                let path = path(of: url)
                if publicPaths.contains(path) {
                    matches += 1
                } else if path != "/", path != "/home" || !isShown(entry.contentEncoded, on: homePage) {
                    // Squarespace has the home page at both addresses, and the site map can have only one. But
                    // `/home` can also be an old home page that is switched off.
                    let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    pages.append(SwitchedOffPage(id: id, title: title.isEmpty ? path : title))
                }
            }
        }
        return matches == 0 ? nil : pages
    }

    /// Whether the public page shows at least half of the text. With no text there is nothing that shows it.
    private static func isShown(_ html: String, on page: String) -> Bool {
        let parts = texts(in: html).filter { $0.count >= 20 }.prefix(40)
        let shown = texts(in: page).joined(separator: "\n")
        let found = parts.filter { shown.contains($0) }.count
        return found > 0 && found * 2 >= parts.count
    }

    /// The pieces of text between the tags, without scripts and styles.
    private static func texts(in html: String) -> [String] {
        html.split(separator: "<").compactMap { part in
            guard let end = part.firstIndex(of: ">") else { return nil }
            let tag = part[..<end].lowercased()
            guard !tag.hasPrefix("script"), !tag.hasPrefix("style") else { return nil }
            let words = decodeHTMLEntities(String(part[part.index(after: end)...])).split(whereSeparator: \.isWhitespace)
            return words.isEmpty ? nil : words.joined(separator: " ").lowercased()
        }
    }

    /// The path in the one way that the two lists are compared.
    static func path(of url: URL) -> String {
        "/" + url.path.lowercased().split(separator: "/").joined(separator: "/")
    }
}
