import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization

/// A copy of the site that the owner shared with a link (#2781).
public struct SharedDraft: Sendable, Equatable, Identifiable {
    /// Cloudflare's ID for the Worker Preview.
    public let id: String
    /// Where the draft is. `nil` when Cloudflare gives it no `workers.dev` address.
    public let url: URL?
    public let sharedAt: Date

    public init(id: String, url: URL?, sharedAt: Date) {
        self.id = id
        self.url = url
        self.sharedAt = sharedAt
    }

    init(_ preview: WorkerPreview) {
        self.init(id: preview.id, url: Self.link(in: preview.urls), sharedAt: preview.createdOn)
    }

    /// The first `workers.dev` address in `urls`. Cloudflare tells search engines to leave previews
    /// at those addresses out; it doesn't do that on an owner's own domain.
    static func link(in urls: [String]) -> URL? {
        urls.compactMap { URL(string: $0) }.first {
            $0.scheme == "https" && $0.host?.lowercased().hasSuffix(".workers.dev") == true
        }
    }
}

/// Shares a copy of a site with a link before it is published (#2781): builds the site, uploads the
/// result as a preview of the site's own Worker, and lists and deletes the drafts that exist.
///
/// The build and the pre-deploy check are the ones of a publish, because ``DeployCommand`` runs them
/// and nothing here can skip them. A draft is as public as the live site to anyone with its link, so
/// the check for private data has the same work to do.
///
/// The live site can't change through here:
/// - the upload is `cf previews deploy`, which makes no version of the Worker, and never `cf deploy`;
/// - the draft has its own `cloudflare.config.ts` with a name and dates. It has no code, bindings or
///   secrets, so nobody can reach the live site's data through a draft;
/// - nothing is recorded about a publish: no history, no routes and no address.
public struct DraftSharing: Sendable {
    /// The site to share a draft of.
    public struct Site: Sendable {
        public var id: String
        /// The site's `Source/`.
        public var sourceDirectory: URL
        public var configDirectory: URL

        public init(id: String, sourceDirectory: URL, configDirectory: URL) {
            self.id = id
            self.sourceDirectory = sourceDirectory
            self.configDirectory = configDirectory
        }
    }

    /// Why a draft wasn't shared, listed or deleted. A `detail` is technical text, for Show Details.
    public enum Failure: Error, Equatable, Sendable {
        /// EmDash renders the site's articles on request, so a copy of its files has none of them.
        case emDashSite
        /// The site publishes to a host that has no drafts.
        case notOnCloudflare
        /// The site has no Worker yet, or Cloudflare no longer has it. `cf` would make one, and the
        /// first publish would then find its own name taken (``DeployCommand/Result/workerNameConflict(name:)``).
        case notPublished
        /// The site can't be built right now: its preview isn't running, or a publish, a backup or a
        /// site check is using it.
        case notReady
        /// The owner's open changes couldn't be saved, so the draft wouldn't have them.
        case unsavedChanges
        /// The pre-deploy check refused the site. Nothing was uploaded.
        case blocked([PreDeployCheck.ScanFailure])
        /// The site didn't build. Nothing was uploaded.
        case buildFailed(detail: String)
        /// The site's `workers.dev` address is off, so its drafts have no address.
        case noLink
        /// The owner stopped it. Nothing was uploaded.
        case canceled
        /// There is no Cloudflare sign-in, or it expired or lacks a permission.
        case signInNeeded
        /// No connection.
        case offline
        case failed(detail: String)
    }

    private let tokenSource: CloudflareDeployTarget.TokenSource
    private let client: HTTPCloudflareClient
    private let templateDirectory: @Sendable () -> URL?
    private let logCenter: LogCenter

    /// - Parameters:
    ///   - tokenSource: The sign-in that the site publishes with.
    ///   - client: The Cloudflare API.
    ///   - templateDirectory: The app's template, as `DeployCommand` takes it.
    ///   - logCenter: Where the reason for a failure goes.
    public init(
        tokenSource: @escaping CloudflareDeployTarget.TokenSource,
        client: HTTPCloudflareClient = HTTPCloudflareClient(),
        templateDirectory: @escaping @Sendable () -> URL? = { TemplateRuntime.resolve().url },
        logCenter: LogCenter = .shared
    ) {
        self.tokenSource = tokenSource
        self.client = client
        self.templateDirectory = templateDirectory
        self.logCenter = logCenter
    }

    // MARK: - Drafts

    /// The drafts of `site` that exist, newest first.
    public func drafts(of site: Site) async -> Result<[SharedDraft], Failure> {
        do {
            let worker = try await self.worker(of: site)
            let previews = try await client.workerPreviews(
                accountID: worker.accountID, workerName: worker.name, apiToken: worker.apiToken)
            return .success(previews.map { SharedDraft($0) })
        } catch {
            return .failure(await failure(for: error, doing: "list the drafts", site))
        }
    }

    /// Deletes a draft, so that its link stops working.
    ///
    /// - Returns: `nil` once it's gone.
    public func delete(_ id: SharedDraft.ID, of site: Site) async -> Failure? {
        do {
            let worker = try await self.worker(of: site)
            try await client.deleteWorkerPreview(
                accountID: worker.accountID, workerName: worker.name, id: id, apiToken: worker.apiToken)
            return nil
        } catch {
            return await failure(for: error, doing: "delete the draft", site)
        }
    }

    /// Builds the site's saved work, checks it, and uploads it as a new draft.
    ///
    /// The owner can stop it with ``PublishCancellation/current`` until the upload starts.
    ///
    /// - Parameters:
    ///   - site: The site to share.
    ///   - wellKnownClaims: The `/.well-known/` routes that the site's Worker serves, for the check
    ///     that a publish makes.
    ///   - executor: Runs the steps. A checkout that it made is removed afterwards.
    /// - Returns: The new draft, which always has a ``SharedDraft/url``.
    public func share(
        _ site: Site, wellKnownClaims: [WorkerRouteClaims.OwnedClaim], executor: any DeployExecutor
    ) async -> Result<SharedDraft, Failure> {
        let worker: Worker
        let config: String
        do {
            worker = try await self.worker(of: site)
            config = try Self.config(workerName: worker.name)
        } catch {
            return .failure(await failure(for: error, doing: "share a draft", site))
        }
        let target = Target(worker: worker, config: config, previewName: Self.newPreviewName())
        let result = await DeployCommand(target: target, executor: executor, templateDirectory: templateDirectory)
            .deploy(
                siteID: site.id, siteDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
                // What the last publish had: a draft removes no page from the live site.
                currentRoutes: DeployedRoutesSnapshot.load(from: site.configDirectory) ?? [],
                wellKnownDynamicClaims: wellKnownClaims)
        await (executor as? ContainerDeployExecutor)?.releaseWorkTree(source: site.logSource)

        if let draft = target.upload.draft, draft.url != nil { return .success(draft) }
        // A draft that nobody can open still counts toward Cloudflare's limit.
        if target.upload.started { await discard(target.previewName, of: worker, site) }
        if target.upload.draft != nil {
            await log(site, "the draft has no workers.dev address, so it was deleted")
            return .failure(.noLink)
        }
        switch result {
        case .blocked(let failures, _):
            return .failure(.blocked(failures))
        case .failed(let reason, let exitCode):
            await log(site, "couldn't share a draft: \(reason)")
            if reason == PublishCancellation.canceledReason || Task.isCancelled { return .failure(.canceled) }
            let detail = OwnerPhrasing.detail(reason: reason, exitCode: exitCode)
            return .failure(OwnerPhrasing.operationKind(for: reason) == .buildFailed
                ? .buildFailed(detail: detail) : .failed(detail: detail))
        case .succeeded, .workerNameConflict, .domainConfigDrift:
            await log(site, "internal error: sharing a draft ended as \(result)")
            return .failure(.failed(detail: "\(result)"))
        }
    }

    // MARK: Finding the site's Worker

    /// The site's own Worker, and how to reach it.
    struct Worker: Sendable {
        let name: String
        let accountID: String
        let apiToken: String
    }

    /// - Throws: A ``Failure``, or what a Cloudflare call threw (`failure(for:doing:_:)`).
    private func worker(of site: Site) async throws -> Worker {
        if SiteEditingSurfaces.forSourceDirectory(site.sourceDirectory).serverRenderedDeploy { throw Failure.emDashSite }
        guard await CloudflareDeployTarget.hasDeployedBefore(configDirectory: site.configDirectory),
              let name = CloudflareConfigFile.workerName(
                  configDirectory: site.configDirectory, siteDirectory: site.sourceDirectory)
        else { throw Failure.notPublished }
        let token: String?
        do {
            token = try await tokenSource()
        } catch CloudflareOAuthError.refreshUnavailable(let why) {
            await log(site, "couldn't renew the Cloudflare sign-in: \(why)")
            throw Failure.offline
        } catch {
            await log(site, "couldn't read the Cloudflare sign-in: \(error)")
            token = nil
        }
        guard let token, !token.isEmpty else { throw Failure.signInNeeded }
        let accountID = try await client.accountID(apiToken: token)
        // `cf previews deploy` makes a Worker that doesn't exist.
        guard try await client.workerScriptExists(accountID: accountID, scriptName: name, apiToken: token)
        else { throw Failure.notPublished }
        return Worker(name: name, accountID: accountID, apiToken: token)
    }

    /// What the owner is told about `error`, whose text goes to the log.
    private func failure(for error: any Error, doing what: String, _ site: Site) async -> Failure {
        if let failure = error as? Failure { return failure }
        await log(site, "couldn't \(what): \(error)")
        switch error {
        case CloudflareError.unauthorized: return .signInNeeded
        case let call as CloudflareCallFailure where call.status == 401 || call.status == 403: return .signInNeeded
        case is CancellationError: return .canceled
        case let connection as URLError: return connection.code == .cancelled ? .canceled : .offline
        default: return .failed(detail: "\(error)")
        }
    }

    /// Best effort: Cloudflare deletes its oldest previews by itself.
    private func discard(_ previewName: String, of worker: Worker, _ site: Site) async {
        do {
            try await client.deleteWorkerPreview(
                accountID: worker.accountID, workerName: worker.name, id: previewName, apiToken: worker.apiToken)
        } catch {
            await log(site, "couldn't delete the draft \(previewName): \(error)", level: .warn)
        }
    }

    private func log(_ site: Site, _ text: String, level: ConsoleLevel = .error) async {
        await logCenter.append(source: site.logSource, level: level, text: text)
    }

    // MARK: What a draft is made of

    /// The draft's `cloudflare.config.ts`: the Worker of a site that has only files.
    static func config(workerName: String) throws -> String {
        guard let worker = try WorkerComposition.compose(siteName: workerName, workers: []).staticSiteWorker,
              worker.entrypoint == nil, worker.bindings == WorkerBindingSet()
        else { throw Failure.failed(detail: "a draft's Worker must have only files") }
        return try CloudflareConfigScript.render(worker)
    }

    /// A name that can't be guessed from the live site's address, because the name is in the draft's
    /// link and the link is all that keeps a draft unlisted. No vowels, so it spells no word. Its
    /// length leaves room for the longest Worker name in the same 63-character DNS label.
    static func newPreviewName() -> String {
        let letters = Array("bcdfghjkmnpqrstvwxz")
        let characters = letters + Array("23456789")
        return String([letters.randomElement()!] + (1..<10).map { _ in characters.randomElement()! })
    }

    /// The preview that `cf previews deploy` printed, or `nil` when the output has none.
    static func draft(fromUploadOutput output: String, sharedAt: Date = Date()) -> SharedDraft? {
        struct Printed: Decodable {
            let preview_id: String
            let preview_urls: [String]?
        }
        let lines = output.split(whereSeparator: \.isNewline)
        guard let start = lines.firstIndex(where: { $0.hasPrefix("{") }),
              let preview = try? JSONDecoder().decode(
                  Printed.self, from: Data(lines[start...].joined(separator: "\n").utf8))
        else { return nil }
        return SharedDraft(id: preview.preview_id, url: SharedDraft.link(in: preview.preview_urls ?? []), sharedAt: sharedAt)
    }

    // MARK: Uploading

    /// What became of the upload, which ``DeployCommand/Result`` has no place for.
    private final class Upload: Sendable {
        private struct State {
            var started = false
            var draft: SharedDraft?
        }
        private let state = Mutex(State())

        var started: Bool { state.withLock { $0.started } }
        var draft: SharedDraft? { state.withLock { $0.draft } }
        func start() { state.withLock { $0.started = true } }
        func finish(_ draft: SharedDraft) { state.withLock { $0.draft = draft } }
    }

    /// Uploads a preview where a publish would put the site live.
    private struct Target: DeployTarget {
        static let id = "cloudflare-draft"

        let worker: Worker
        let config: String
        let previewName: String
        let upload = Upload()

        func authorize(siteDirectory: URL, configDirectory: URL) async -> DeployTargetAuthorization {
            .ready(credential: worker.apiToken)
        }

        func publish(context: DeployTargetContext) async -> DeployCommand.Result {
            var environment = context.baseEnvironment
            environment["CLOUDFLARE_API_TOKEN"] = context.credential
            environment["CLOUDFLARE_ACCOUNT_ID"] = worker.accountID
            context.onProgress?(.deployDeploying)
            let started = Date()
            upload.start()
            guard let result = await context.executor.uploadDraft(
                config: config, previewName: previewName, environment: environment,
                source: "deploy:\(context.siteID)")
            else { return .failed(reason: "this site can't upload a draft from here", exitCode: nil) }
            guard result.exitCode == 0 else {
                return .failed(
                    reason: result.output.isEmpty ? "cf previews deploy failed" : result.output, exitCode: result.exitCode)
            }
            guard let draft = DraftSharing.draft(fromUploadOutput: result.output) else {
                return .failed(reason: "cf previews deploy printed no preview", exitCode: 0)
            }
            upload.finish(draft)
            guard let url = draft.url else { return .failed(reason: "the draft has no address", exitCode: 0) }
            return .succeeded(url: url, duration: Date().timeIntervalSince(started))
        }
    }
}

extension DraftSharing.Site {
    /// The site's deploy log, which the app shows for a publish.
    fileprivate var logSource: String { "deploy:\(id)" }
}
