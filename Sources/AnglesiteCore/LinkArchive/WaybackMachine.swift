import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A public web archive that can save a page and find a saved copy of one. Tests use a fake.
public protocol WebArchiving: Sendable {
    /// Whether the archive answers at all. `false` also when this Mac is offline.
    func isUp() async -> Bool

    /// The good copy of `url` that is nearest to `day` (`YYYY-MM-DD`).
    ///
    /// - Returns: `nil` when the archive has none.
    /// - Throws: ``WebArchiveError`` when the archive gave no answer.
    func copy(of url: String, nearest day: String) async throws -> WebArchiveCopy?

    /// Asks the archive to save `url` as it is now.
    ///
    /// - Returns: `false` when the archive can't save this page, for example because its site
    ///   doesn't permit it.
    /// - Throws: ``WebArchiveError`` when the archive takes no requests now.
    func save(_ url: String) async throws -> Bool
}

/// One copy of a page.
public struct WebArchiveCopy: Codable, Sendable, Equatable {
    /// The copy's address.
    public let url: String
    /// The day it was made, `YYYY-MM-DD`.
    public let day: String

    /// Memberwise.
    public init(url: String, day: String) {
        self.url = url
        self.day = day
    }
}

/// The archive gave no useful answer, so the request should be made again later.
public struct WebArchiveError: Error, Equatable, CustomStringConvertible {
    /// The HTTP status, or `nil` when there was no answer.
    public let status: Int?

    /// Memberwise.
    public init(status: Int?) {
        self.status = status
    }

    /// Whether the archive takes no requests from anybody without an account, or no more from here
    /// for now. Any other error can come from the one page that was asked about.
    var isAboutAllRequests: Bool { status == 401 || status == 429 }

    /// For the log.
    public var description: String {
        status.map { "the Internet Archive answered HTTP \($0)" } ?? "the Internet Archive didn't answer"
    }
}

/// The Internet Archive's Wayback Machine, used without an account (#2807).
///
/// - Copies come from the availability API, <https://archive.org/help/wayback_api.php>.
/// - Saving is Save Page Now's plain `GET https://web.archive.org/save/<address>`. It waits until the
///   page is saved, hence the long timeout. Its form with options (`POST`) needs an account's keys.
///
/// Whoever calls this keeps the pace: see ``LinkArchiveKeeper``.
public struct WaybackMachine: WebArchiving {
    /// Says which program is asking, as the archive wants of automated visitors.
    static let userAgent = "Anglesite (+https://github.com/Anglesite/Anglesite)"
    static let saveTimeout: TimeInterval = 180
    static let lookupTimeout: TimeInterval = 30

    private let transport: CloudflareTransport

    /// - Parameter transport: Sends the requests, and must not follow a redirect: a finished save
    ///   answers with one to the copy, which nobody needs to download. Injectable for tests; `nil`
    ///   means a plain `URLSession` that follows none.
    public init(transport: CloudflareTransport? = nil) {
        self.transport = transport ?? MTAStsPolicyHostCommand.noRedirectTransport
    }

    private func answer(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        return try await transport(request)
    }

    public func isUp() async -> Bool {
        guard let url = URL(string: "https://web.archive.org/save/status/system"),
              let (_, http) = try? await answer(url, timeout: Self.lookupTimeout)
        else { return false }
        return http.statusCode < 500
    }

    public func copy(of url: String, nearest day: String) async throws -> WebArchiveCopy? {
        struct Answer: Decodable {
            struct Snapshots: Decodable { let closest: Closest? }
            struct Closest: Decodable {
                let available: Bool?
                let timestamp: String?
                let status: String?
            }
            let archived_snapshots: Snapshots
        }
        guard let lookup = Self.lookupURL(url, day: day) else { return nil }
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await answer(lookup, timeout: Self.lookupTimeout)
        } catch {
            try Task.checkCancellation()
            throw WebArchiveError(status: nil)
        }
        guard http.statusCode == 200, let found = try? JSONDecoder().decode(Answer.self, from: data) else {
            throw WebArchiveError(status: http.statusCode)
        }
        // A copy of an error page is no use to a visitor.
        guard let closest = found.archived_snapshots.closest, closest.available == true, closest.status == "200",
              let timestamp = closest.timestamp, timestamp.count == 14, timestamp.allSatisfy({ $0.isASCII && $0.isNumber })
        else { return nil }
        let digits = Array(timestamp)
        return WebArchiveCopy(
            // Built here and not taken from the answer, which can have `http:`.
            url: "https://web.archive.org/web/\(timestamp)/\(url)",
            day: "\(String(digits[0..<4]))-\(String(digits[4..<6]))-\(String(digits[6..<8]))")
    }

    static func lookupURL(_ url: String, day: String) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encoded = url.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let timestamp = day.filter(\.isNumber)
        return URL(string: "https://archive.org/wayback/available?url=\(encoded)&timestamp=\(timestamp)")
    }

    public func save(_ url: String) async throws -> Bool {
        guard let request = URL(string: "https://web.archive.org/save/\(url)") else { return false }
        let http: HTTPURLResponse
        do {
            (_, http) = try await answer(request, timeout: Self.saveTimeout)
        } catch let error as URLError where error.code == .timedOut {
            return false  // this page is too slow to save
        } catch {
            try Task.checkCancellation()
            throw WebArchiveError(status: nil)
        }
        // The archive's word for a site that doesn't permit copies.
        if http.value(forHTTPHeaderField: "X-Archive-Wayback-Runtime-Error") != nil { return false }
        switch http.statusCode {
        case 200..<400: return true
        // 401: saving needs an account. 429: too many requests.
        case 401, 429, 500..<520: throw WebArchiveError(status: http.statusCode)
        default: return false
        }
    }
}
