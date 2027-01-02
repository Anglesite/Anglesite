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
    private let canOpen: @Sendable (URL) async -> Bool

    /// The most that is read of one picture. A picture can be larger than the new site publishes,
    /// because it is made smaller after the download.
    static let maximumBytes = 50 * 1024 * 1024
    /// How many downloads run at the same time.
    private static let downloadsAtOnce = 4

    /// - Parameters:
    ///   - session: Sends the requests. One without cookies and a cache when it is `nil`.
    ///   - looksUpNames: Whether to look up the name of each host too, and refuse one in the owner's own
    ///     network. For addresses that a website chose, and not the owner's file.
    public init(session: URLSession? = nil, looksUpNames: Bool = false) {
        canOpen = { url in looksUpNames ? await PageFinder.canOpen(url) : Self.isSafe(url) }
        if let session {
            self.session = session
        } else {
            // Ephemeral: no cookies, no credentials, no cache — a one-off fetch of images
            // referenced by an imported file, not a browsing session.
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = NetworkTimeouts.wxrAssetRequest
            config.timeoutIntervalForResource = NetworkTimeouts.wxrAssetResource
            self.session = URLSession(configuration: config, delegate: looksUpNames ? PageFinder.PublicRedirects() : SafeRedirects(), delegateQueue: nil)
        }
    }

    /// Downloads every URL in `urls` into `directory`, skipping exact duplicates.
    ///
    /// Refuses any URL whose scheme isn't `http`/`https`, or whose host is a literal
    /// loopback/private/link-local address or `localhost`, also after a redirect. A WXR file is a
    /// local, owner-picked artifact rather than something crawled from an untrusted remote site, but
    /// a tampered one could still reference an internal address to probe the machine's own network.
    /// This only rejects an address in the URL itself, and not a name that *resolves* to one.
    /// ``PageFinder/safeTransport`` does both, for a website that Anglesite goes through.
    ///
    /// - Parameters:
    ///   - urls: The URLs to fetch, in any order; duplicates are downloaded once.
    ///   - kind: What a URL that fails costs the new site.
    ///   - directory: Where to write each successfully downloaded file — created if missing.
    ///   - limit: The most bytes of all files together. What comes after that is a problem.
    /// - Returns: One ``CapturedAsset`` per successful download (`relativePath` is relative to
    ///   `directory`), and one ``ImportProblem`` per URL that was refused or failed to download. Both
    ///   are in the order of `urls`.
    public func download(urls: [String], kind: ImportProblem.Kind = .imageNotCopied, into directory: URL, limit: Int = .max) async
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
            var total = 0
            for await (index, result) in group {
                if case .success(let asset) = result {
                    let file = directory.appendingPathComponent(asset.relativePath)
                    total += (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
                }
                results[index] = result
                // The ones that run now still end.
                guard total < limit else { continue }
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
            case nil: problems.append(ImportProblem(sourceURL: url, message: "Not downloaded, because the site has too many files", kind: kind))
            }
        }
        return (assets, problems)
    }

    private struct Failure: Error {
        let message: String
    }

    private func download(_ url: String, cap: Int, into directory: URL) async -> Result<CapturedAsset, Failure> {
        guard let parsed = Self.secure(url), await canOpen(parsed) else {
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

    /// The address to ask for. An old site often still writes `http` for pictures that it also has at
    /// `https`, and macOS refuses a request without encryption to a website.
    private static func secure(_ url: String) -> URL? {
        guard let address = WebAddress(url), let host = address.hostAndPort, address.scheme == "http", address.port == nil,
              !host.hasPrefix("["), host.contains(where: \.isLetter) else { return URL(webAddress: url) }
        return URL(webAddress: "https" + address.href.dropFirst("http".count))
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
    /// `localhost` or an IP address in the owner's own network (``NetworkAddress``). The host is the one
    /// that a browser reads (``WebAddress``), so every way to write an IP address counts.
    static func isSafe(_ url: URL) -> Bool {
        guard let address = WebAddress(url.absoluteString), address.isWeb, let host = address.host else { return false }
        return NetworkAddress.isPublic(host: host)
    }
}
