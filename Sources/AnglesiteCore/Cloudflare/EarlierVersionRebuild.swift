import Foundation

/// Goes back to an earlier version whose files Cloudflare no longer has, by building the site again
/// from the commit that version was published from (#2483, design doc §3).
///
/// It is a publish like any other: ``DeployCommand`` builds the site and runs the pre-deploy check,
/// which nothing here can skip, and `cf deploy` puts the result live. Two things differ:
/// - what is built is a checkout of the earlier commit, never `Source/`, which stays as it is (#72);
/// - `currentPaths(siteDirectory:templateDirectory:)` stay as the site has them today, because the
///   build uses the packages installed today, and the Worker and its settings are today's too.
///
/// So the pages can differ a little from the ones first published. ``EarlierVersion/isRebuilt`` is
/// how the owner is told.
public struct EarlierVersionRebuild: Sendable {
    /// One rebuild.
    public struct Request: Sendable {
        public var siteID: String
        /// The site's `Source/`.
        public var siteDirectory: URL
        public var configDirectory: URL
        public var apiToken: String
        /// The history entry to go back to.
        public var entry: PublishHistoryEntry
        /// The new version's `workers/message`.
        public var message: String
        /// The `/.well-known/` routes that the site's Worker serves, which no file in the build may
        /// claim (``DeployCoordinator/publishedWellKnownClaims(settings:catalog:issuesEnabled:)``).
        public var wellKnownClaims: [WorkerRouteClaims.OwnedClaim]

        public init(
            siteID: String, siteDirectory: URL, configDirectory: URL, apiToken: String, entry: PublishHistoryEntry,
            message: String, wellKnownClaims: [WorkerRouteClaims.OwnedClaim]
        ) {
            self.siteID = siteID
            self.siteDirectory = siteDirectory
            self.configDirectory = configDirectory
            self.apiToken = apiToken
            self.entry = entry
            self.message = message
            self.wellKnownClaims = wellKnownClaims
        }
    }

    private let target: CloudflareDeployTarget
    private let templateDirectory: @Sendable () -> URL?
    private let logCenter: LogCenter

    /// - Parameters:
    ///   - target: The target the site publishes through.
    ///   - templateDirectory: The app's template, as `DeployCommand` takes it.
    ///   - logCenter: Where the reason for a failure goes.
    public init(
        target: CloudflareDeployTarget,
        templateDirectory: @escaping @Sendable () -> URL? = { TemplateRuntime.resolve().url },
        logCenter: LogCenter = .shared
    ) {
        self.target = target
        self.templateDirectory = templateDirectory
        self.logCenter = logCenter
    }

    /// The checkout to build `entry` from, or `nil` when its commit wasn't recorded.
    public func checkout(for entry: PublishHistoryEntry, siteDirectory: URL) -> PublishCheckout.Earlier? {
        guard let commit = entry.sourceCommit, !commit.isEmpty else { return nil }
        return .init(
            commit: commit,
            currentPaths: Self.currentPaths(siteDirectory: siteDirectory, templateDirectory: templateDirectory()))
    }

    /// What an earlier checkout takes from the site as it is today:
    /// - the packages' own files, and the settings of the tools in them;
    /// - the app's scripts, modules and Worker, whole directories, so that no old one is left beside
    ///   today's. The pre-deploy check is one of them, and `AppOwnedScriptsGate` verifies them;
    /// - on an EmDash site, the rest of the app's files, which are among the site's own.
    static func currentPaths(siteDirectory: URL, templateDirectory: URL?) -> [String] {
        let directories = ["scripts", "src/lib", "worker"]
        // Today's Worker imports its data files, and a site from before one has none.
        let files = StaticSiteWorker.dataFiles + [
            "package.json", "package-lock.json", "tsconfig.json",
            // The second is the one that an EmDash site's own extends.
            "astro.config.ts", "astro.anglesite.config.ts",
            "keystatic.config.ts", "vitest.config.ts", "vitest.astro.config.ts",
        ]
        let appOwned = templateDirectory.map {
            TemplateScriptsManifest.appOwnedFiles(templateRoot: $0, sourceDirectory: siteDirectory).map(\.sitePath)
        } ?? []
        return directories + files + appOwned.filter { path in
            !files.contains(path) && !directories.contains { path.hasPrefix($0 + "/") }
        }
    }

    /// Builds the version again, checks it, puts it live and records it as a go-back.
    ///
    /// - Parameters:
    ///   - request: The version to put back, and its site.
    ///   - executor: Runs the steps in ``checkout(for:siteDirectory:)``, which is removed afterwards.
    /// - Returns: `nil` once the version is live.
    public func run(_ request: Request, executor: any DeployExecutor) async -> PublishGoBack.Failure? {
        let publish = Target(
            inner: target, apiToken: request.apiToken,
            rendersOnServer: SiteEditingSurfaces.forSourceDirectory(request.siteDirectory).serverRenderedDeploy)
        let result = await DeployCommand(target: publish, executor: executor, templateDirectory: templateDirectory)
            .deploy(
                siteID: request.siteID, siteDirectory: request.siteDirectory, configDirectory: request.configDirectory,
                // What the last publish had, so that no page counts as removed.
                currentRoutes: DeployedRoutesSnapshot.load(from: request.configDirectory) ?? [],
                wellKnownDynamicClaims: request.wellKnownClaims,
                publishOrigin: .wentBack,
                earlierVersion: .init(versionID: request.entry.versionID, message: request.message))
        await (executor as? ContainerDeployExecutor)?.releaseWorkTree(source: "deploy:\(request.siteID)")
        switch result {
        case .succeeded:
            return nil
        case .blocked(let failures, _):
            for failure in failures {
                await log(request, "the earlier version didn't pass the pre-deploy check: \(failure.message)")
            }
            // The app put its own files back, so the next attempt can pass.
            return failures.contains { $0.category == .appOwnedScriptRestored } ? .rebuildFailed : .rebuildRefused
        case .failed(let reason, exitCode: 0):
            // `cf deploy` finished, so the version is live and in the history. Only its URL is unknown.
            await log(request, "the earlier version is live: \(reason)", level: .info)
            return nil
        case .failed(let reason, _):
            await log(request, "couldn't build the earlier version again: \(reason)")
            return .rebuildFailed
        case .workerNameConflict, .domainConfigDrift:
            await log(request, "internal error: building the earlier version again stopped at a check that it doesn't make")
            return .rebuildFailed
        }
    }

    private func log(_ request: Request, _ text: String, level: ConsoleLevel = .error) async {
        await logCenter.append(source: "deploy:\(request.siteID)", level: level, text: text)
    }

    /// The site's Cloudflare target, less what a first publish needs: ``PublishGoBack`` has just used
    /// the sign-in and found the Worker, whose resources and settings are the last publish's.
    private struct Target: DeployTarget {
        static let id = "cloudflare-earlier-version"

        let inner: CloudflareDeployTarget
        let apiToken: String
        let rendersOnServer: Bool

        func authorize(siteDirectory: URL, configDirectory: URL) async -> DeployTargetAuthorization {
            .ready(credential: apiToken)
        }

        func publish(context: DeployTargetContext) async -> DeployCommand.Result {
            await inner.publish(context: context, serverRendered: rendersOnServer)
        }
    }
}
