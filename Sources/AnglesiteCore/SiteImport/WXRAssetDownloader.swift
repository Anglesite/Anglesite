import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// (AnglesiteCore is in the Linux portable target set — see LinkMetadataFetcher.swift).
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Downloads the remote images and files a WXR import's post/page content references (#1636, #1615).
///
/// Every other rung's images already have their bytes on disk because a live crawl fetched them
/// during capture — WXR is a one-shot file with no crawl, so nothing has fetched anything yet.
/// This writes raw bytes to disk and returns ``CapturedAsset`` records in exactly the shape
/// ``AssetLocalizer`` already consumes, so format-sniffing validation stays in that one place
/// instead of being duplicated here — this only fetches and writes.
public struct WXRAssetDownloader: Sendable {
    private let session: URLSession

    /// The most that is read of one picture. A picture can be larger than the new site publishes,
    /// because it is made smaller after the download.
    static let maximumBytes = 50 * 1024 * 1024
    /// How many downloads run at the same time.
    private static let downloadsAtOnce = 4

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            // Ephemeral: no cookies, no credentials, no cache — a one-off fetch of images
            // referenced by an imported file, not a browsing session.
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = NetworkTimeouts.wxrAssetRequest
            config.timeoutIntervalForResource = NetworkTimeouts.wxrAssetResource
            self.session = URLSession(configuration: config, delegate: SafeRedirects(), delegateQueue: nil)
        }
    }

    /// Downloads every URL in `urls` into `directory`, skipping exact duplicates.
    ///
    /// Refuses any URL whose scheme isn't `http`/`https`, or whose host is a literal
    /// loopback/private/link-local address or `localhost`, also after a redirect. A WXR file is a
    /// local, owner-picked artifact rather than something crawled from an untrusted remote site, but
    /// a tampered one could still reference an internal address to probe the machine's own network —
    /// and unlike the (not yet built) live-crawl rungs, there's no earlier network-gating step here to
    /// have already caught that. This is a narrower check than the crawl-stage design's planned
    /// DNS-resolution-based guard (`scripts/embeds/net-guard.ts`'s Swift port) — it only rejects
    /// the address appearing as a literal IP in the URL itself, not a hostname that *resolves* to
    /// one — which is why it belongs here rather than claiming to replace that guard.
    ///
    /// - Parameters:
    ///   - urls: The URLs to fetch, in any order; duplicates are downloaded once.
    ///   - kind: What a URL that fails costs the new site.
    ///   - directory: Where to write each successfully downloaded file — created if missing.
    /// - Returns: One ``CapturedAsset`` per successful download (`relativePath` is relative to
    ///   `directory`), and one ``ImportProblem`` per URL that was refused or failed to download. Both
    ///   are in the order of `urls`.
    public func download(urls: [String], kind: ImportProblem.Kind = .imageNotCopied, into directory: URL) async
        -> (assets: [CapturedAsset], problems: [ImportProblem]) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var seen: Set<String> = []
        let distinct = urls.filter { seen.insert($0).inserted }
        var results: [Int: Result<CapturedAsset, Failure>] = [:]
        await withTaskGroup(of: (Int, Result<CapturedAsset, Failure>).self) { group in
            // Only a picture gets smaller after the download.
            let cap = kind == .fileNotCopied ? ImportedFile.maximumBytes : Self.maximumBytes
            func start(_ index: Int) {
                guard distinct.indices.contains(index) else { return }
                group.addTask { (index, await self.download(distinct[index], cap: cap, into: directory)) }
            }
            (0..<Self.downloadsAtOnce).forEach(start)
            var next = Self.downloadsAtOnce
            for await (index, result) in group {
                results[index] = result
                start(next)
                next += 1
            }
        }
        var assets: [CapturedAsset] = []
        var problems: [ImportProblem] = []
        for (index, url) in distinct.enumerated() {
            switch results[index] {
            case .success(let asset)?: assets.append(asset)
            case .failure(let failure)?: problems.append(ImportProblem(sourceURL: url, message: failure.message, kind: kind))
            case nil: break
            }
        }
        return (assets, problems)
    }

    private struct Failure: Error {
        let message: String
    }

    private func download(_ url: String, cap: Int, into directory: URL) async -> Result<CapturedAsset, Failure> {
        guard let parsed = URL(webAddress: url), Self.isSafe(parsed) else {
            return .failure(Failure(message: "Download was refused (unsafe scheme or address)"))
        }
        do {
            let (data, http) = try await CappedHTTPTransport.fetch(
                URLRequest(url: parsed), session: session, cap: cap,
                tooLarge: { Failure(message: "Download was refused (\($0) bytes)") })
            guard (200...299).contains(http.statusCode) else {
                return .failure(Failure(message: "Download failed (status \(http.statusCode))"))
            }
            let relativePath = ImportSnapshot.htmlKey(url) + ".bin"
            try data.write(to: directory.appendingPathComponent(relativePath))
            return .success(CapturedAsset(sourceURL: url, relativePath: relativePath))
        } catch let failure as Failure {
            return .failure(failure)
        } catch {
            return .failure(Failure(message: "Download failed: \(error.localizedDescription)"))
        }
    }

    /// Follows a redirect only to an address that ``WXRAssetDownloader`` would also download itself.
    final class SafeRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(request.url.map(WXRAssetDownloader.isSafe) == true ? request : nil)
        }
    }

    /// `true` when `url` is safe to fetch: `http`/`https` scheme, and a host that isn't
    /// `localhost` or a loopback/private/link-local IPv4 or IPv6 address. The host is the one that a
    /// browser reads (``WebAddress``), so every way to write an IP address counts.
    static func isSafe(_ url: URL) -> Bool {
        guard let address = WebAddress(url.absoluteString), address.isWeb, let host = address.host else { return false }
        return !isPrivateOrLoopback(host)
    }

    private static func isPrivateOrLoopback(_ host: String) -> Bool {
        if host.hasPrefix("["), host.hasSuffix("]") { return isPrivateOrLoopback(ipv6: String(host.dropFirst().dropLast())) }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        if name == "localhost" || name.hasSuffix(".localhost") { return true }
        let octets = name.split(separator: ".").compactMap { UInt8($0) }
        return octets.count == 4 && isPrivateOrLoopback(octets)
    }

    private static func isPrivateOrLoopback(_ octets: [UInt8]) -> Bool {
        switch (octets[0], octets[1]) {
        case (127, _): true           // 127.0.0.0/8 loopback
        case (10, _): true            // 10.0.0.0/8
        case (192, 168): true         // 192.168.0.0/16
        case (172, 16...31): true     // 172.16.0.0/12
        case (169, 254): true         // 169.254.0.0/16 link-local
        case (0, _): true             // 0.0.0.0/8
        default: false
        }
    }

    /// `text` is in the shortest form, as ``WebAddress`` writes it.
    private static func isPrivateOrLoopback(ipv6 text: String) -> Bool {
        if text == "::1" || text == "::" { return true }
        if text.hasPrefix("::ffff:") {                              // ::ffff:0:0/96, an IPv4 address
            let pieces = text.dropFirst("::ffff:".count).split(separator: ":").compactMap { UInt16($0, radix: 16) }
            guard pieces.count == 2 else { return false }
            return isPrivateOrLoopback(pieces.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
        }
        guard let first = UInt16(text.prefix { $0 != ":" }, radix: 16) else { return false }
        return first & 0xFFC0 == 0xFE80 || first & 0xFE00 == 0xFC00 // fe80::/10 link-local, fc00::/7 unique local
    }
}
