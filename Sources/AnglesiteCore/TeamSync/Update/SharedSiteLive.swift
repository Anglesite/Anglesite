import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Whether what this person published is on the public site.
public enum SharedSiteLiveState: Sendable, Equatable {
    /// The host builds the site, or is going to.
    case building
    /// Visitors see it.
    case live
    /// The host couldn't build the site, so visitors still see the version before. The address is the
    /// host's report, which only a person with access to the host can open.
    case failed(report: URL?)
    /// It was sent, and nothing tells whether the host built it. The text is for the log.
    case unknown(String)
}

/// Reads on GitHub what Cloudflare says about its build of a version. Cloudflare writes it there as a
/// check, so a person needs no Cloudflare account to see it.
public struct SharedSiteBuilds: Sendable {
    /// What Cloudflare says about one version.
    public enum Result: Sendable, Equatable {
        /// It doesn't say anything yet, or it skipped this version for a newer one.
        case none
        case building
        case built
        case failed(report: URL?)
    }

    /// The sign-in can't read checks. A token needs the right "Checks: read" for a private repository.
    struct NotAllowed: Error {}

    /// The name of [Cloudflare's app on GitHub](https://developers.cloudflare.com/workers/ci-cd/builds/git-integration/github-integration/#check-run).
    private static let app = "cloudflare-workers-and-pages"

    private let repository: RemoteRepo
    private let token: @Sendable () -> String?
    private let transport: GitHubAPITokenVerifier.Transport

    /// - Parameters:
    ///   - repository: The shared copy, on GitHub.
    ///   - token: The person's GitHub sign-in.
    ///   - transport: Sends a request. `nil` uses the network.
    public init(repository: RemoteRepo, token: @escaping @Sendable () -> String?, transport: GitHubAPITokenVerifier.Transport? = nil) {
        self.repository = repository
        self.token = token
        self.transport = transport ?? GitHubAPITokenVerifier.defaultTransport
    }

    /// - Parameter version: A version that was published.
    /// - Returns: What Cloudflare says about it.
    /// - Throws: An error without a connection, or when GitHub doesn't let this person read it.
    public func result(of version: SharedCopyVersion) async throws -> Result {
        let path = "repos/\(repository.owner)/\(repository.name)/commits/\(version.id)/check-runs"
        var address = URLComponents(url: URL(string: "https://api.github.com")!.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        address.queryItems = [URLQueryItem(name: "per_page", value: "100")]
        var request = URLRequest(url: address.url!)
        if let token = token() { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        // Without this, an answer from before the build can come from the cache.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await transport(request)
        // GitHub also answers 403 when there are too many requests, and that one goes away.
        if response.statusCode == 403, response.value(forHTTPHeaderField: "x-ratelimit-remaining") != "0" { throw NotAllowed() }
        if [401, 404].contains(response.statusCode) { throw NotAllowed() }
        guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
        let runs = try JSONDecoder().decode(Reply.self, from: data).check_runs.filter { $0.app?.slug == Self.app }
        // A site can have more than one Worker.
        if let failed = runs.first(where: { ["failure", "timed_out", "action_required", "startup_failure"].contains($0.conclusion ?? "") }) {
            return .failed(report: failed.report)
        }
        if runs.contains(where: { $0.status != "completed" }) { return .building }
        return runs.contains { $0.conclusion == "success" } ? .built : .none
    }

    private struct Reply: Decodable {
        struct Run: Decodable {
            struct App: Decodable { let slug: String? }

            let status: String?
            let conclusion: String?
            let details_url: String?
            let app: App?

            /// Only an address at Cloudflare, because the app shows it as Cloudflare's report.
            var report: URL? {
                guard let url = details_url.flatMap(URL.init(string:)), url.scheme == "https",
                      let host = url.host?.lowercased(), host == "cloudflare.com" || host.hasSuffix(".cloudflare.com") else { return nil }
                return url
            }
        }

        let check_runs: [Run]
    }
}

/// Follows what this person published until visitors see it.
///
/// It also counts a later version: Cloudflare skips a build that waits when a newer one waits too, and
/// the newer version has the older change in it.
public struct SharedSiteLiveWatch: Sendable {
    /// Cloudflare starts a build in seconds, and a build takes some minutes. After this time it looks
    /// less often.
    static let soon: Duration = .seconds(15), later: Duration = .seconds(300), soonCount = 80
    /// The most later versions that are read each time.
    private static let laterVersions = 4

    private let copy: SharedCopy
    private let configDirectory: URL
    private let result: @Sendable (SharedCopyVersion) async throws -> SharedSiteBuilds.Result
    private let sleep: @Sendable (Duration) async throws -> Void

    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/`.
    ///   - configDirectory: The site's `Config/`.
    ///   - result: What the host says about a version, such as ``SharedSiteBuilds/result(of:)``.
    public init(sourceDirectory: URL, configDirectory: URL, result: @escaping @Sendable (SharedCopyVersion) async throws -> SharedSiteBuilds.Result) {
        self.init(copy: SharedCopy(directory: sourceDirectory), configDirectory: configDirectory, result: result)
    }

    init(
        copy: SharedCopy, configDirectory: URL, result: @escaping @Sendable (SharedCopyVersion) async throws -> SharedSiteBuilds.Result,
        sleep: (@Sendable (Duration) async throws -> Void)? = nil
    ) {
        self.copy = copy
        self.configDirectory = configDirectory
        self.result = result
        self.sleep = sleep ?? { try await Task.sleep(for: $0) }
    }

    /// Looks until the last publish from this computer is live, or the task is cancelled. It returns at
    /// once when there is nothing to follow.
    ///
    /// - Parameter onChange: Gets each new state.
    public func run(onChange: @Sendable (SharedSiteLiveState) async -> Void) async {
        var shown: SharedSiteLiveState?, count = 0
        while !Task.isCancelled, let sent = (try? SharedSiteState.load(from: configDirectory))?.sent.flatMap(SharedCopyVersion.init) {
            var state: SharedSiteLiveState?
            do {
                state = try await look(at: sent)
                // A build that doesn't start: the site's host isn't connected, or builds another branch.
                if state == nil { state = count < Self.soonCount ? .building : .unknown("Cloudflare says nothing about version \(sent.id.prefix(7))") }
            } catch is SharedSiteBuilds.NotAllowed {
                await onChange(.unknown("this GitHub sign-in can't read the result of Cloudflare's build"))
                return
            } catch {
                // No connection for now. What shows is still the newest that is known.
                state = shown ?? .building
            }
            guard !Task.isCancelled else { return }
            if let state, state != shown {
                shown = state
                await onChange(state)
            }
            if shown == .live {
                await forget(sent)
                return
            }
            count += 1
            // A failed build can be started again, and the next publish can repair it.
            guard (try? await sleep(count < Self.soonCount ? Self.soon : Self.later)) != nil else { return }
        }
    }

    /// - Returns: The state; `nil` when the host says nothing about the version or a later one.
    private func look(at sent: SharedCopyVersion) async throws -> SharedSiteLiveState? {
        var versions = [sent]
        if let newest = try? await copy.newestHere(), newest != sent, let later = try? await copy.publishes(after: sent, upTo: newest, limit: Self.laterVersions) {
            versions = later.map(\.version) + versions
        }
        var isBuilding = false, failure: SharedSiteLiveState?
        for version in versions {
            switch try await result(version) {
            case .built: return .live
            case .building: isBuilding = true
            case .failed(let report): failure = failure ?? .failed(report: report)
            case .none: break
            }
        }
        return isBuilding ? .building : failure
    }

    /// Nothing is left to follow, unless there was another publish meanwhile.
    private func forget(_ sent: SharedCopyVersion) async {
        try? await SiteHistoryQueue.run(in: copy.directory) {
            guard var state = try SharedSiteState.load(from: configDirectory), state.sent == sent.id else { return }
            state.sent = nil
            try state.save(to: configDirectory)
        }
    }
}
