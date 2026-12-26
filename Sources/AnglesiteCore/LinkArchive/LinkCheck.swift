import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What one check of a link found (#2807).
public enum LinkCheckResult: Sendable, Equatable {
    /// The page answered.
    case alive
    /// The page is gone: its site said so (404 or 410), or the site's name doesn't exist any more.
    case gone
    /// No clear answer, for example a blocked visit, a slow server or a server error.
    case unclear
}

/// Checks whether pages on other sites are still there. Tests use a fake.
public protocol LinkChecking: Sendable {
    /// Checks each address. One that is missing from the answer wasn't checked, because the task
    /// was cancelled.
    func check(_ urls: [String]) async -> [String: LinkCheckResult]
}

/// Visits each page.
///
/// Not ``HTTPExternalLinkProbe``, the audit's probe, for two reasons. The audit reports a problem from
/// one visit, so it must not call a name that can't be found "gone": the Mac's own connection could be
/// the cause. Here that counts, because ``LinkArchiveKeeper`` first makes sure that this Mac is online
/// and wants three such answers over two weeks. And a "gone" answer here changes what visitors get, so
/// it is confirmed with a normal `GET`: some servers answer 404 to every `HEAD`.
public struct HTTPLinkCheck: LinkChecking {
    static let maxConcurrent = 4
    static let timeout: TimeInterval = 20

    private let transport: CloudflareTransport

    /// - Parameter transport: Injectable for tests; `nil` means a plain `URLSession` that follows
    ///   redirects.
    public init(transport: CloudflareTransport? = nil) {
        self.transport = transport ?? HTTPExternalLinkProbe.defaultTransport
    }

    public func check(_ urls: [String]) async -> [String: LinkCheckResult] {
        await withTaskGroup(of: (String, LinkCheckResult?).self) { group in
            var pending = Set(urls).sorted().makeIterator()
            for _ in 0..<Self.maxConcurrent {
                guard let url = pending.next() else { break }
                group.addTask { (url, await checkOne(url)) }
            }
            var results: [String: LinkCheckResult] = [:]
            while let (url, result) = await group.next() {
                results[url] = result
                if let next = pending.next() {
                    group.addTaskUnlessCancelled { (next, await checkOne(next)) }
                }
            }
            return results
        }
    }

    /// `nil` when cancelled.
    private func checkOne(_ address: String) async -> LinkCheckResult? {
        guard let url = URL(string: address) else { return .unclear }
        do {
            let head = try await status(url, method: "HEAD")
            if (200..<300).contains(head) { return .alive }
            guard [404, 410, 405, 501].contains(head) else { return .unclear }
            switch try await status(url, method: "GET") {
            case 200..<300: return .alive
            case 404, 410: return .gone
            default: return .unclear
            }
        } catch let error as URLError where error.code == .cannotFindHost {
            return .gone
        } catch {
            return Task.isCancelled ? nil : .unclear
        }
    }

    private func status(_ url: URL, method: String) async throws -> Int {
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.httpMethod = method
        if method == "GET" { request.setValue("bytes=0-0", forHTTPHeaderField: "Range") }
        return try await transport(request).1.statusCode
    }
}
