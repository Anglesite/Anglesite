import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One design system in the freedesignmd.com catalog, as listed by
/// ``FreedesignmdCatalog/parseSystemList(llmsText:)`` or
/// ``FreedesignmdCatalog/parseSystemList(html:)``.
public struct FreedesignmdSystem: Sendable, Equatable, Identifiable {
    /// URL slug on freedesignmd.com (`/system/<slug>`) — the stable key for follow-up
    /// fetches and identity.
    public let slug: String
    /// Human-readable system name as the catalog lists it.
    public let name: String
    /// The one-line description the catalog gives beside the name, when it gives one
    /// (`llms.txt` does; the `/systems` page's JSON-LD doesn't).
    public let summary: String?
    /// `Identifiable` conformance keyed on ``slug`` — the catalog's own stable identifier,
    /// so SwiftUI lists don't churn when names are re-rendered.
    public var id: String { slug }
    /// Creates a catalog entry from its slug, display name and, optionally, its description.
    public init(slug: String, name: String, summary: String? = nil) {
        self.slug = slug
        self.name = name
        self.summary = summary
    }
}

/// A catalog entry paired with the description fetched from its detail page — the shape a
/// picker UI needs once the user focuses one system.
public struct FreedesignmdSystemDetail: Sendable, Equatable {
    /// The catalog entry this detail belongs to.
    public let system: FreedesignmdSystem
    /// The system page's meta description, per ``FreedesignmdCatalog/parseDescription(html:)``.
    public let description: String
    /// Pairs a catalog entry with its fetched description.
    public init(system: FreedesignmdSystem, description: String) { self.system = system; self.description = description }
}

/// Failures from the ``FreedesignmdCatalog`` fetch/parse pipeline. Split so callers can
/// distinguish a network/HTTP problem (retryable) from the site's markup no longer matching
/// the parser (a code-level breakage worth surfacing differently).
public enum FreedesignmdCatalogError: Error, Sendable, Equatable {
    /// The HTTP request failed or returned a non-2xx/undecodable response; the payload
    /// describes which URL misbehaved.
    case fetchFailed(String)
    /// The page fetched fine but yielded zero systems — freedesignmd.com's server-rendered
    /// JSON-LD markup has likely changed shape and the parsing regex needs updating.
    case parseFailed
}

/// Browses the freedesignmd.com catalog deterministically. The site has no JSON API, but its
/// `llms.txt` lists every design system on one Markdown line each, with its name, its
/// `/system/<slug>.md` file and a description. This parses those lines directly rather than doing
/// LLM-mediated page extraction (unlike the plugin's WebFetch-based `freedesignmd` skill). The
/// `/systems` page's server-rendered JSON-LD `ItemList`, which an older version of the site had,
/// is still read when `llms.txt` can't be.
public enum FreedesignmdCatalog {
    static let llmsTxtURL = URL(string: "https://freedesignmd.com/llms.txt")!
    static let systemsURL = URL(string: "https://freedesignmd.com/systems")!
    static func systemURL(slug: String) -> URL { URL(string: "https://freedesignmd.com/system/\(slug)")! }

    /// The address of a system's raw `DESIGN.md` (`freedesignmd/v2` schema), the file the system
    /// page's Download link serves; `nil` for a slug that is not lowercase letters, digits and
    /// hyphens, the only form the catalog lists.
    static func markdownURL(slug: String) -> URL? {
        guard !slug.isEmpty, slug.allSatisfy({ ($0.isASCII && ($0.isLowercase || $0.isNumber)) || $0 == "-" }) else {
            return nil
        }
        return URL(string: "https://freedesignmd.com/system/\(slug).md")
    }

    /// The largest `DESIGN.md` ``fetchDesignMarkdown(slug:session:)`` accepts. The catalog's
    /// files are a few kilobytes; anything far larger is not one.
    static let maxDesignMarkdownBytes = 256 * 1024

    private static let listItemPattern = #""url":"https://freedesignmd\.com/system/([a-z0-9-]+)","name":"([^"]+)""#
    /// `- [Name](https://freedesignmd.com/system/<slug>.md): description`, one per line; the
    /// description is optional. Links to anything but a system's `.md` file (components, landing
    /// pages, guides) don't match.
    private static let llmsTxtLinePattern =
        #"^- \[([^\]]+)\]\(https://freedesignmd\.com/system/([^)/]+)\.md\)(?::[ \t]*(.*))?$"#

    /// Extracts the systems from the site's `llms.txt`: every line that links to a
    /// `/system/<slug>.md` file. A slug that isn't lowercase letters, digits and hyphens (see
    /// `markdownURL(slug:)`) is skipped, as is a repeat of one already listed. Returns `[]` when
    /// no line matches; the fetch wrapper decides what empty means.
    public static func parseSystemList(llmsText: String) -> [FreedesignmdSystem] {
        guard let re = try? NSRegularExpression(pattern: llmsTxtLinePattern) else { return [] }
        var seen: Set<String> = []
        var systems: [FreedesignmdSystem] = []
        // Normalise CRLF first: on Linux "\r\n" is one Character and wouldn't split on "\n".
        let lines = llmsText.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n")
        for rawLine in lines {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            let ns = line as NSString
            guard let match = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let name = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let slug = ns.substring(with: match.range(at: 2))
            guard !name.isEmpty, markdownURL(slug: slug) != nil, seen.insert(slug).inserted else { continue }
            let descriptionRange = match.range(at: 3)
            let summary = descriptionRange.location == NSNotFound
                ? nil : ns.substring(with: descriptionRange).trimmingCharacters(in: .whitespaces)
            systems.append(FreedesignmdSystem(slug: slug, name: name, summary: summary?.isEmpty == false ? summary : nil))
        }
        return systems
    }
    private static let descriptionPattern = #"name="description" content="([^"]*)""#

    /// Extracts the systems from a `/systems` page's server-rendered JSON-LD `ItemList`.
    /// A tolerant regex rather than a JSON decode: the JSON-LD block is embedded in HTML and
    /// its surrounding structure shifts between deploys, while the `url`/`name` pair shape
    /// has stayed stable. Returns `[]` rather than throwing — the fetch wrapper decides
    /// whether empty means ``FreedesignmdCatalogError/parseFailed``.
    public static func parseSystemList(html: String) -> [FreedesignmdSystem] {
        guard let re = try? NSRegularExpression(pattern: listItemPattern) else { return [] }
        let ns = html as NSString
        return re.matches(in: html, range: NSRange(location: 0, length: ns.length)).map {
            FreedesignmdSystem(slug: ns.substring(with: $0.range(at: 1)), name: ns.substring(with: $0.range(at: 2)))
        }
    }

    /// Extracts a system page's `<meta name="description">` content, or `nil` when absent.
    /// The meta description is the one piece of prose the site server-renders per system,
    /// which is why it stands in for a richer detail payload here.
    public static func parseDescription(html: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: descriptionPattern) else { return nil }
        let ns = html as NSString
        guard let match = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    /// Fetches the catalog's systems from `llms.txt`, or, when that can't be fetched or lists
    /// none, from the `/systems` page's JSON-LD `ItemList`.
    ///
    /// - Throws: The `/systems` page's error when both fail:
    ///   ``FreedesignmdCatalogError/fetchFailed(_:)`` for a network or HTTP failure,
    ///   ``FreedesignmdCatalogError/parseFailed`` when it lists no systems.
    ///
    /// - Important: As of 2026-12-22 the `/systems` page no longer has the JSON-LD block, so
    ///   `llms.txt` is the source that works; the page is kept only as a fallback. The JSON-LD
    ///   used to list just the first ~50 entries.
    public static func fetchSystemList(session: URLSession = .shared) async throws -> [FreedesignmdSystem] {
        if let result = try? await session.data(from: llmsTxtURL),
           let http = result.1 as? HTTPURLResponse, http.statusCode == 200,
           let text = String(data: result.0, encoding: .utf8) {
            let systems = parseSystemList(llmsText: text)
            if !systems.isEmpty { return systems }
        }
        let (data, response) = try await session.data(from: systemsURL)
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
              let html = String(data: data, encoding: .utf8)
        else { throw FreedesignmdCatalogError.fetchFailed("bad response from \(systemsURL)") }
        let systems = parseSystemList(html: html)
        guard !systems.isEmpty else { throw FreedesignmdCatalogError.parseFailed }
        return systems
    }

    /// Fetches a system's detail page and returns its meta description. Unlike
    /// ``fetchSystemList(session:)``, a missing description is `nil`, not an error — a
    /// system without one is a valid catalog entry, whereas an empty system list means the
    /// markup broke.
    ///
    /// - Throws: ``FreedesignmdCatalogError/fetchFailed(_:)`` on a network/HTTP failure.
    public static func fetchDescription(slug: String, session: URLSession = .shared) async throws -> String? {
        let (data, response) = try await session.data(from: systemURL(slug: slug))
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
              let html = String(data: data, encoding: .utf8)
        else { throw FreedesignmdCatalogError.fetchFailed("bad response for \(slug)") }
        return parseDescription(html: html)
    }

    /// Fetches a system's raw `DESIGN.md`, for ``DesignDocumentParser`` and
    /// ``DesignDocumentTokenMapping`` to turn into the site's tokens (#2555).
    ///
    /// - Parameters:
    ///   - slug: The system's slug, as ``FreedesignmdSystem/slug``.
    ///   - session: The session to fetch with; tests pass a stubbed one.
    /// - Returns: The file's text.
    /// - Throws: ``FreedesignmdCatalogError/fetchFailed(_:)`` for a slug the catalog would never
    ///   list, a network failure, a status other than 200, a body over 256 KB, or one that is not
    ///   UTF-8 text.
    public static func fetchDesignMarkdown(slug: String, session: URLSession = .shared) async throws -> String {
        guard let url = markdownURL(slug: slug) else {
            throw FreedesignmdCatalogError.fetchFailed("not a design system slug: \(slug)")
        }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              data.count <= maxDesignMarkdownBytes,
              let markdown = String(data: data, encoding: .utf8)
        else { throw FreedesignmdCatalogError.fetchFailed("bad design file for \(slug)") }
        return markdown
    }

    /// Deterministic pre-filter: scores each system by how many whitespace-separated keywords from
    /// `businessType` appear as a substring of its name (case-insensitive), descending. Ties keep
    /// original catalog order (Swift's `sorted` is stable). Falls back to the original order when
    /// `businessType` is empty or nothing matches.
    public static func rank(_ systems: [FreedesignmdSystem], byKeywordsIn businessType: String) -> [FreedesignmdSystem] {
        let keywords = businessType.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !keywords.isEmpty else { return systems }
        func score(_ system: FreedesignmdSystem) -> Int {
            let name = system.name.lowercased()
            return keywords.reduce(0) { $0 + (name.contains($1) ? 1 : 0) }
        }
        return systems.enumerated()
            .sorted { a, b in
                let (sa, sb) = (score(a.element), score(b.element))
                return sa == sb ? a.offset < b.offset : sa > sb
            }
            .map(\.element)
    }
}
