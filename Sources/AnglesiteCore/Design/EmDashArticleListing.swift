import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Why an EmDash site's articles couldn't be read for their Standard.site records.
public enum EmDashArticleListingError: Error, Equatable, LocalizedError, Sendable {
    /// The site's URL can't carry the listing's path.
    case invalidSiteURL
    /// The listing answered a status other than 200.
    case httpStatus(Int)
    /// The answer came from another site than the one asked.
    case redirected
    /// The answer isn't a listing this build reads.
    case unreadable
    /// The listing never reached its last page.
    case endless
    /// A page of the listing is larger than the app reads.
    case tooLarge(bytes: Int)

    /// Text for the debug pane.
    public var errorDescription: String? {
        switch self {
        case .invalidSiteURL: "the site's address is invalid"
        case .httpStatus(let status): "the site answered HTTP \(status)"
        case .redirected: "the site's address leads to another site"
        case .unreadable: "the site's answer wasn't a list of articles"
        case .endless: "the site's list of articles never ended"
        case .tooLarge(let bytes): "the site's list of articles is too large (\(bytes) bytes)"
        }
    }
}

/// Reads an EmDash site's published articles from the site itself, for the
/// `site.standard.document` records ``StandardSitePublishCommand`` writes.
///
/// EmDash keeps the articles, so ``StandardSiteDocumentPlan`` finds none in `Source/`. The site
/// lists them at ``path`` (`Resources/Template/emdash/src/pages/articles/standard-site.json.ts`):
/// public text only, so no token is needed.
///
/// All or nothing: a listing that can't be read to its last page throws. A partial list would
/// make the articles it lacks look deleted, and their records would be taken down.
public enum EmDashArticleListing {
    /// Where the site lists its articles.
    public static let path = "/articles/standard-site.json"
    /// The listing shape this build reads (`STANDARD_SITE_LISTING_VERSION` in the template).
    static let version = 1
    /// The most pages read: 100,000 articles at the template's page size. Only a listing whose
    /// cursor goes round in circles gets there.
    static let maximumPages = 2000

    private struct Page: Decodable {
        let version: Int
        let articles: [Article]
        let next: String?
    }

    private struct Article: Decodable {
        let path: String
        let title: String?
        let description: String?
        let tags: [String]
        let publishedAt: String
        let updatedAt: String?
        let textContent: String
    }

    /// Every published article as a document plan entry, sorted by path.
    ///
    /// - Parameters:
    ///   - siteURL: The site's public URL.
    ///   - transport: Fetches one page.
    /// - Returns: One entry per article. An empty array means that the site has no articles.
    /// - Throws: ``EmDashArticleListingError``, or the transport's error.
    public static func entries(
        siteURL: URL, transport: POSSEHTTPTransport
    ) async throws -> [StandardSiteDocumentPlan.Entry] {
        var entries: [StandardSiteDocumentPlan.Entry] = []
        var cursor: String?
        for _ in 0..<maximumPages {
            let page = try await fetchPage(siteURL: siteURL, cursor: cursor, transport: transport)
            entries.append(contentsOf: try page.articles.map(entry))
            guard let next = page.next, !next.isEmpty else {
                return entries.sorted { $0.path < $1.path }
            }
            guard next != cursor else { throw EmDashArticleListingError.endless }
            cursor = next
        }
        throw EmDashArticleListingError.endless
    }

    private static func fetchPage(
        siteURL: URL, cursor: String?, transport: POSSEHTTPTransport
    ) async throws -> Page {
        guard var components = URLComponents(url: siteURL, resolvingAgainstBaseURL: true) else {
            throw EmDashArticleListingError.invalidSiteURL
        }
        components.path = path
        components.queryItems = cursor.map { [URLQueryItem(name: "cursor", value: $0)] }
        // `URLComponents` leaves "+" as it is, and the site reads it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacing("+", with: "%2B")
        components.fragment = nil
        guard let url = components.url else { throw EmDashArticleListingError.invalidSiteURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await transport(request)
        guard isSameSite(response.url, as: url) else { throw EmDashArticleListingError.redirected }
        guard response.statusCode == 200 else {
            throw EmDashArticleListingError.httpStatus(response.statusCode)
        }
        guard let page = try? JSONDecoder().decode(Page.self, from: data), page.version == version else {
            throw EmDashArticleListingError.unreadable
        }
        return page
    }

    /// Whether `answered` is the site that was asked. A redirect between a domain and its `www`
    /// name stays on the owner's site.
    private static func isSameSite(_ answered: URL?, as asked: URL) -> Bool {
        guard let answered else { return true }
        return bareHost(answered) == bareHost(asked)
    }

    private static func bareHost(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func entry(_ article: Article) throws -> StandardSiteDocumentPlan.Entry {
        guard article.path.hasPrefix("/"), let publishedAt = date(article.publishedAt) else {
            throw EmDashArticleListingError.unreadable
        }
        return StandardSiteDocumentPlan.Entry(
            sourceFile: article.path,
            path: article.path,
            title: article.title ?? StandardSiteDocumentPlan.fallbackTitle(article.path),
            description: article.description,
            tags: article.tags,
            publishedAt: publishedAt,
            updatedAt: article.updatedAt.flatMap(date),
            textContent: article.textContent)
    }

    /// Parses JavaScript's `toISOString()` form, with or without the fraction.
    private static func date(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: string) ?? ISO8601DateFormatter().date(from: string)
    }

    private static let maximumPageBytes = 32 * 1024 * 1024 // 32 MB: 50 articles with their text
    private static let session = CappedHTTPTransport.session(
        requestTimeout: NetworkTimeouts.emdashArticleListingRequest,
        resourceTimeout: NetworkTimeouts.emdashArticleListingResource)

    /// Production transport: time-bounded and size-capped, because Publish Site waits for this
    /// pass.
    public static let defaultTransport: POSSEHTTPTransport = { request in
        try await CappedHTTPTransport.fetch(
            request, session: session, cap: maximumPageBytes,
            tooLarge: { EmDashArticleListingError.tooLarge(bytes: $0) })
    }
}
