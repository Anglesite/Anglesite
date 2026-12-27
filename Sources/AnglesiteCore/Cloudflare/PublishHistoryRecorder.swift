import Foundation

/// Records each successful Cloudflare publish in the site's publish history (#2213, slice 1 of
/// `docs/specs/2026-12-01-going-back-to-an-earlier-published-version.md`).
///
/// `CloudflareDeployTarget.publish` uses it on both sides of `cf deploy`:
/// 1. ``message(for:configDirectory:serverRendered:)`` before: the summary `cf deploy
///    --message` attaches to the new version, from how the about-to-be-uploaded asset manifest
///    differs from the last recorded one ("Changed /, /menu/").
/// 2. ``record(_:)`` after: reads back the version and deployment Cloudflare made, checks the
///    recorded manifest against what Cloudflare now holds, and appends the entry.
///
/// Recording is best effort. A publish that succeeded stays a success whatever happens here; each
/// problem is logged under the publish's log source and the entry is recorded with what is known,
/// or not at all when the version can't be identified.
public struct PublishHistoryRecorder: Sendable {
    /// The Worker's newest deployment (see `HTTPCloudflareClient.latestDeployment`).
    public typealias LatestDeployment = @Sendable (
        _ accountID: String, _ scriptName: String, _ apiToken: String
    ) async throws -> WorkerDeploymentSummary?
    /// Whether an assets upload session for `manifest` asks for any file (see
    /// `HTTPCloudflareClient.assetsUploadSessionNeedsFiles`).
    public typealias SessionNeedsFiles = @Sendable (
        _ accountID: String, _ scriptName: String, _ manifest: AssetManifest, _ apiToken: String
    ) async throws -> Bool
    public typealias Sleep = @Sendable (_ seconds: Double) async -> Void

    /// What one publish contributes to its history entry.
    public struct Publish: Sendable {
        public var configDirectory: URL
        public var accountID: String?
        public var apiToken: String
        /// The manifest uploaded, as `scripts/asset-manifest.ts` recorded it, or `nil`.
        public var manifest: AssetManifest?
        public var sourceCommit: String?
        /// The version `cf deploy` reported making (``versionID(fromDeployOutput:)``).
        /// When known, only a deployment serving it counts as this publish's.
        public var versionID: String?
        public var origin: PublishHistoryEntry.Origin
        /// The `versionID` of the entry this publish built again (#2483), or `nil`.
        public var restoredFrom: String?
        /// When `cf deploy` started: a deployment older than this is a stale read.
        public var startedAt: Date
        /// The `LogCenter` source the publish logs under.
        public var logSource: String

        public init(
            configDirectory: URL, accountID: String?, apiToken: String, manifest: AssetManifest?,
            sourceCommit: String?, versionID: String? = nil, origin: PublishHistoryEntry.Origin,
            restoredFrom: String? = nil, startedAt: Date, logSource: String
        ) {
            self.configDirectory = configDirectory
            self.accountID = accountID
            self.apiToken = apiToken
            self.manifest = manifest
            self.sourceCommit = sourceCommit
            self.versionID = versionID
            self.origin = origin
            self.restoredFrom = restoredFrom
            self.startedAt = startedAt
            self.logSource = logSource
        }
    }

    /// The most pages a deploy message names before "and N more".
    static let messagePageLimit = 10
    /// Cloudflare's limit on a `workers/message` annotation, in bytes.
    static let messageByteLimit = 1000
    /// How many times a deployment list that doesn't show this publish yet, or can't be read, is
    /// read again.
    static let staleReadRetries = 3

    private let latestDeployment: LatestDeployment
    private let sessionNeedsFiles: SessionNeedsFiles
    private let sleep: Sleep
    private let logCenter: LogCenter

    public init(
        latestDeployment: @escaping LatestDeployment,
        sessionNeedsFiles: @escaping SessionNeedsFiles,
        sleep: @escaping Sleep = { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) },
        logCenter: LogCenter = .shared
    ) {
        self.latestDeployment = latestDeployment
        self.sessionNeedsFiles = sessionNeedsFiles
        self.sleep = sleep
        self.logCenter = logCenter
    }

    /// Production wiring, through `HTTPCloudflareClient`.
    public static let live: PublishHistoryRecorder = {
        let client = HTTPCloudflareClient()
        return PublishHistoryRecorder(
            latestDeployment: { accountID, scriptName, token in
                try await client.latestDeployment(accountID: accountID, scriptName: scriptName, apiToken: token)
            },
            sessionNeedsFiles: { accountID, scriptName, manifest, token in
                try await client.assetsUploadSessionNeedsFiles(
                    accountID: accountID, scriptName: scriptName, manifest: manifest, apiToken: token)
            })
    }()

    // MARK: Before the deploy

    /// The plain-text summary for `cf deploy --message`, or `nil` when there's nothing to say
    /// (no manifest to compare). Pages are named by route; the owner-facing names come with the
    /// Earlier Versions window (slice 3). A `serverRendered` (EmDash) site's pages aren't in the
    /// manifest, so its summary names none and doesn't depend on the manifest (#2484).
    public static func message(
        for manifest: AssetManifest?, configDirectory: URL, serverRendered: Bool = false
    ) async -> String? {
        let store = PublishHistoryStore(configDirectory: configDirectory)
        if serverRendered {
            return await store.entries().isEmpty ? "Published with Anglesite" : "Design or code changed"
        }
        guard let manifest else { return nil }
        guard let previous = await store.entries().last(where: { $0.assetManifest != nil }),
              let before = await store.manifest(for: previous)
        else { return "Published with Anglesite" }
        return message(changedPages: PublishHistoryStore.changedPages(from: before, to: manifest))
    }

    static func message(changedPages: [String]) -> String {
        guard !changedPages.isEmpty else { return "No page changes" }
        let named = changedPages.prefix(messagePageLimit).joined(separator: ", ")
        let more = changedPages.count > messagePageLimit ? " and \(changedPages.count - messagePageLimit) more" : ""
        var text = "Changed \(named)\(more)"
        while text.utf8.count > messageByteLimit { text.removeLast() }
        return text
    }

    // MARK: After the deploy

    /// Reads back the version this publish made and appends it to the history.
    ///
    /// - Returns: The recorded entry, or `nil` when nothing was recorded.
    @discardableResult
    public func record(_ publish: Publish) async -> PublishHistoryEntry? {
        guard let accountID = publish.accountID else {
            await log(publish, "couldn't record this publish in the site's history: the Cloudflare account isn't known")
            return await recordUnseenGoBack(publish)
        }
        guard let scriptName = CloudflareConfigFile.workerName(configDirectory: publish.configDirectory) else {
            await log(publish, "couldn't record this publish in the site's history: Config/cloudflare.config.ts names no Worker")
            return await recordUnseenGoBack(publish)
        }

        let store = PublishHistoryStore(configDirectory: publish.configDirectory)
        let recordedDeployments = Set(await store.entries().map(\.deploymentID))
        var deployment: WorkerDeploymentSummary?
        var lastError: (any Error)?
        for attempt in 0...Self.staleReadRetries {
            if attempt > 0 { await sleep(Double(attempt)) }
            do {
                lastError = nil
                if let found = try await latestDeployment(accountID, scriptName, publish.apiToken),
                   Self.isThisPublish(found, publish, recordedDeployments: recordedDeployments) {
                    deployment = found
                    break
                }
            } catch {
                lastError = error
            }
        }
        guard let deployment else {
            if let lastError {
                await log(publish, "couldn't read this publish's version from Cloudflare: \(lastError)")
            } else {
                await log(publish, "couldn't record this publish in the site's history: Cloudflare doesn't show its version yet")
            }
            return await recordUnseenGoBack(publish)
        }

        var manifest = publish.manifest
        if let recorded = manifest {
            do {
                if try await sessionNeedsFiles(accountID, scriptName, recorded, publish.apiToken) {
                    // Cloudflare holds every file `cf` just uploaded, so asking for one means
                    // the recorded manifest isn't what `cf` sent.
                    await log(publish, "internal error: manifest drift. The recorded file list for this publish doesn't match what was uploaded, so this version can't be gone back to.")
                    manifest = nil
                }
            } catch {
                await log(publish, "couldn't check this publish's file list with Cloudflare, so this version can't be gone back to: \(error)")
                manifest = nil
            }
        }

        let entry = PublishHistoryEntry(
            versionID: deployment.versionID, deploymentID: deployment.deploymentID,
            publishedAt: deployment.createdOn, sourceCommit: publish.sourceCommit, origin: publish.origin,
            restoredFrom: publish.restoredFrom)
        do {
            return try await store.append(entry, manifest: manifest)
        } catch {
            await log(publish, "couldn't save the site's publish history: \(error)")
            return nil
        }
    }

    /// Records a go-back that is live but that Cloudflare doesn't show yet (#2483), with what is known
    /// without it. Without an entry, the app would show the newer version as the live one, and Resume
    /// Publishing would replace this one without asking. `nil` for any other publish: the site's
    /// files are what is live then, so a missing entry only shortens the list.
    ///
    /// The entry has no file list, which can't be checked with Cloudflare. Nobody goes back to a
    /// `wentBack` entry, so nothing needs one.
    private func recordUnseenGoBack(_ publish: Publish) async -> PublishHistoryEntry? {
        guard publish.restoredFrom != nil else { return nil }
        // Only has to be unlike the others: it isn't looked up in Cloudflare.
        let versionID = publish.versionID ?? "unknown-\(UUID().uuidString.lowercased())"
        let entry = PublishHistoryEntry(
            versionID: versionID, deploymentID: "unknown-\(versionID)", publishedAt: Date(),
            sourceCommit: publish.sourceCommit, origin: publish.origin, restoredFrom: publish.restoredFrom)
        do {
            return try await PublishHistoryStore(configDirectory: publish.configDirectory).append(entry)
        } catch {
            await log(publish, "couldn't save the site's publish history: \(error)")
            return nil
        }
    }

    /// Whether `deployment` is the one this publish made, rather than a stale read still showing
    /// the one before it. With `cf`'s version ID that's exact. Without it, the deployment must
    /// be one the history hasn't recorded, created no earlier than a minute before the deploy
    /// started (Cloudflare's clock and this Mac's can differ a little).
    static func isThisPublish(
        _ deployment: WorkerDeploymentSummary, _ publish: Publish, recordedDeployments: Set<String>
    ) -> Bool {
        if let versionID = publish.versionID { return deployment.versionID == versionID }
        return !recordedDeployments.contains(deployment.deploymentID)
            && deployment.createdOn >= publish.startedAt.addingTimeInterval(-60)
    }

    /// The version ID `cf deploy` prints (`Current Version ID: …`; 
    /// inside its `|` log gutter, #2081), or `nil`.
    public static func versionID(fromDeployOutput output: String) -> String? {
        let prefix = "Current Version ID:"
        for line in output.split(separator: "\n") {
            let trimmed = CloudflareDeployTarget.withoutLogGutter(line).trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(prefix) else { continue }
            let id = trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            return id.isEmpty ? nil : id
        }
        return nil
    }

    private func log(_ publish: Publish, _ text: String) async {
        await logCenter.append(source: publish.logSource, stream: .stderr, text: text)
    }
}
