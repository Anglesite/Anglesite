import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Puts the live site back to an earlier published version (#2213, design doc §3).
///
/// It never rolls back to the old version itself: that is refused once a secret has changed, and
/// with `force` it brings back revoked keys and blocks every later secret edit. Instead it makes a
/// **new** version from the chosen one and deploys that:
/// 1. reads the chosen version's details and modules from Cloudflare;
/// 2. opens an assets upload session with the manifest recorded for it at publish (slice 1). If
///    Cloudflare asks for any file, it no longer holds that version's pages, and this stops
///    (``EarlierVersionRebuild`` then builds the version again, #2483);
/// 3. uploads a version with the same code, settings and bindings, leaving secrets out and keeping
///    today's with `keep_bindings`;
/// 4. reads the new version back and compares it with the chosen one. Only an exact match is
///    deployed, so a setting the copy can't carry never goes live silently;
/// 5. deploys it at 100% and records a `wentBack` entry in the publish history.
///
/// The live site changes; the site's files (`Source/`) don't (design doc §3, #72). Pausing
/// background publishing around this is the caller's job (§4).
///
/// Measured end to end on 2026-12-08 against a Worker deployed by the then pinned Wrangler with
/// `run_worker_first` routes, `nodejs_compat`, a KV binding, a plain-text variable and a secret
/// (design doc, "Spike: going back on a configured site").
public struct PublishGoBack: Sendable {
    /// Why going back didn't happen, in the terms the owner sees (design doc §5). Details go to
    /// the log under the request's `logSource`.
    public enum Failure: Error, Equatable, Sendable {
        /// The entry can't be gone back to: it has no verified file list, or the site's
        /// Cloudflare account or Worker isn't known. The Earlier Versions list doesn't offer it.
        case notRestorable
        /// Cloudflare no longer keeps that version ("That version is no longer kept.").
        case versionNoLongerKept
        /// Cloudflare no longer holds some of the version's files.
        case filesNoLongerKept
        /// Cloudflare refused the new version: the site's settings have changed since then
        /// (a Durable Object change, a storage binding that's gone).
        case settingsChanged
        /// The version has to be built again (#2483), and the site can't be built right now: its
        /// preview isn't running, or a backup or a site check is using it.
        case rebuildNotReady
        /// The version was built again, and the pre-deploy check refused it.
        case rebuildRefused
        /// Building the version again, or publishing that build, failed.
        case rebuildFailed
        /// The Cloudflare sign-in expired or lacks a permission.
        case signInNeeded
        /// No connection.
        case offline
        /// Anything else, including a copy that didn't match. An internal error: the live site is
        /// unchanged, and the details are in the log.
        case failed

        /// Whether Cloudflare no longer has what was published, which building the version again
        /// puts right.
        public var isMissingFromCloudflare: Bool { self == .versionNoLongerKept || self == .filesNoLongerKept }
    }

    /// One go-back.
    public struct Request: Sendable {
        public var configDirectory: URL
        /// The site's `Source/`.
        public var siteDirectory: URL
        public var accountID: String?
        public var apiToken: String
        /// The history entry to go back to.
        public var entry: PublishHistoryEntry
        /// The `workers/message` for the deployment, e.g. "Went back to the
        /// version from Tuesday, December 1 at 3:12 PM". Words are the app's (it's localized).
        public var message: String
        public var logSource: String

        public init(
            configDirectory: URL, siteDirectory: URL, accountID: String?, apiToken: String, entry: PublishHistoryEntry,
            message: String, logSource: String
        ) {
            self.configDirectory = configDirectory
            self.siteDirectory = siteDirectory
            self.accountID = accountID
            self.apiToken = apiToken
            self.entry = entry
            self.message = message
            self.logSource = logSource
        }
    }

    /// Cloudflare's code for "a secret has changed since this version was active", which only a
    /// rollback can get. Going back never rolls back, so it means the app sent the wrong request.
    static let secretChangedCode = 10220
    /// Secret bindings: never sent, kept from today's version with `keep_bindings`.
    static let secretBindingTypes: Set<String> = ["secret_text", "secret_key"]

    private let client: HTTPCloudflareClient
    private let logCenter: LogCenter

    public init(client: HTTPCloudflareClient = HTTPCloudflareClient(), logCenter: LogCenter = .shared) {
        self.client = client
        self.logCenter = logCenter
    }

    /// Goes back to `request.entry`, returning the recorded `wentBack` entry.
    public func goBack(_ request: Request) async -> Result<PublishHistoryEntry, Failure> {
        let store = PublishHistoryStore(configDirectory: request.configDirectory)
        guard let accountID = request.accountID,
              let scriptName = CloudflareConfigFile.workerName(
                  configDirectory: request.configDirectory, siteDirectory: request.siteDirectory),
              let manifest = await store.manifest(for: request.entry)
        else {
            await log(request, "couldn't go back: this version has no recorded file list, or the site's Cloudflare account isn't known")
            return .failure(.notRestorable)
        }
        let chosen = request.entry.versionID
        do {
            guard let detail = try await client.workerVersion(
                      accountID: accountID, scriptName: scriptName, versionID: chosen, apiToken: request.apiToken),
                  let content = try await client.workerVersionContent(
                      accountID: accountID, scriptName: scriptName, versionID: chosen, apiToken: request.apiToken)
            else {
                guard try await client.workerScriptExists(
                    accountID: accountID, scriptName: scriptName, apiToken: request.apiToken)
                else {
                    await log(request, "couldn't go back: Cloudflare has no Worker named \(scriptName) (renamed or deleted?)")
                    return .failure(.notRestorable)
                }
                await log(request, "couldn't go back: Cloudflare no longer keeps version \(chosen)")
                return .failure(.versionNoLongerKept)
            }

            let session = try await client.openAssetsUploadSession(
                accountID: accountID, scriptName: scriptName, manifest: manifest, apiToken: request.apiToken)
            if session.needsFiles {
                await log(request, "couldn't go back: Cloudflare no longer holds some of version \(chosen)'s files")
                return .failure(.filesNoLongerKept)
            }

            // Published with `cf` and a Durable Object, so this version must declare its classes too.
            var heldClasses: [WorkerDurableObjectClass] = []
            if let script = CloudflareConfigFile.read(configDirectory: request.configDirectory),
               CloudflareConfigFile.declaresDurableObjects(script) {
                heldClasses = try await client.durableObjectClasses(
                    accountID: accountID, scriptName: scriptName, apiToken: request.apiToken)
            }

            guard let metadata = Self.uploadMetadata(
                version: detail, entrypoint: content.entrypoint, assetsJWT: session.jwt,
                message: Self.versionMessage(copying: chosen), heldClasses: heldClasses)
            else {
                await log(request, "internal error: couldn't read version \(chosen)'s settings from Cloudflare's answer")
                return .failure(.failed)
            }

            let created: String
            do {
                created = try await client.uploadWorkerVersion(
                    accountID: accountID, scriptName: scriptName, metadata: metadata, parts: content.parts,
                    apiToken: request.apiToken)
            } catch let refusal as CloudflareCallFailure where Self.isSettingsRefusal(refusal) {
                await log(request, "couldn't go back: Cloudflare refused a new version built from \(chosen): \(refusal)")
                return .failure(.settingsChanged)
            }

            guard let copy = try await client.workerVersion(
                accountID: accountID, scriptName: scriptName, versionID: created, apiToken: request.apiToken)
            else {
                await log(request, "internal error: the new version \(created) can't be read back; it wasn't put live")
                return .failure(.failed)
            }
            let expected = Self.comparableResources(of: detail)
            let actual = Self.comparableResources(of: copy)
            let differing = Self.differingKeys(expected, actual)
            let missingSecrets = Self.secretNames(of: detail).subtracting(Self.secretNames(of: copy))
            guard differing.isEmpty, missingSecrets.isEmpty else {
                // The new version stays on Cloudflare, unused; its message says it's a copy, not
                // that the site went back.
                await log(request, """
                    internal error: the new version \(created) doesn't match version \(chosen), so it wasn't put live \
                    (it stays on Cloudflare, unused).
                    differs in: \((differing + missingSecrets.sorted().map { "secret \($0) (no longer a secret today)" }).joined(separator: ", "))
                    expected: \(Self.describe(expected))
                    actual:   \(Self.describe(actual))
                    """)
                return .failure(.failed)
            }

            let deployment: WorkerDeploymentSummary
            do {
                deployment = try await client.deployWorkerVersion(
                    accountID: accountID, scriptName: scriptName, versionID: created, message: request.message,
                    apiToken: request.apiToken)
            } catch let refusal as CloudflareCallFailure where Self.isSettingsRefusal(refusal) {
                await log(request, "couldn't go back: Cloudflare refused to put version \(created) live: \(refusal)")
                return .failure(.settingsChanged)
            }

            // The version now live isn't the last publish, whose headers the domain check compares.
            do {
                try PublishedHeaders.record(nil, in: request.configDirectory)
            } catch {
                await log(request, "couldn't remove the last publish's security headers, so the domain check may compare the wrong ones: \(error)", level: .warn)
            }

            var entry = PublishHistoryEntry(
                versionID: created, deploymentID: deployment.deploymentID, publishedAt: deployment.createdOn,
                sourceCommit: request.entry.sourceCommit, origin: .wentBack)
            entry.restoredFrom = chosen
            entry.assetManifest = request.entry.assetManifest
            do {
                entry = try await store.append(entry, manifest: manifest)
            } catch {
                // The live site did go back; only the bookkeeping failed.
                await log(request, "went back to version \(chosen), but couldn't save it in the site's publish history: \(error)", level: .warn)
            }
            return .success(entry)
        } catch {
            return .failure(await failure(for: error, request))
        }
    }

    // MARK: Building the new version

    /// The new version's own `workers/message`. The owner's "Went back to…" goes on the
    /// deployment only, so a copy that is never put live doesn't claim the site went back.
    static func versionMessage(copying versionID: String) -> String {
        "Copy of version \(versionID), for going back"
    }

    /// The versions-upload `metadata` that reproduces `version` (a `GET …/versions/{id}` result).
    ///
    /// Each field maps one measured on 2026-12-08. Runtime assets settings come back with
    /// read-only fields (`static_routing`, `serve_directly`) and the route list as
    /// `raw_run_worker_first`, which an upload names `run_worker_first`; sending them back as
    /// read would silently drop the routes. Anything not mapped here shows up in the
    /// read-back comparison instead of going live.
    ///
    /// `heldClasses` are the Durable Object classes Cloudflare holds the Worker's objects for today,
    /// not the ones the chosen version had: a version that leaves one out is refused (#2081). An
    /// upload with this field hasn't been measured against Cloudflare yet.
    static func uploadMetadata(
        version: [String: JSONValue], entrypoint: String, assetsJWT: String, message: String,
        heldClasses: [WorkerDurableObjectClass] = []
    ) -> JSONValue? {
        guard case .object(let resources)? = version["resources"],
              case .array(let bindings)? = resources["bindings"]
        else { return nil }
        let runtime: [String: JSONValue] = { if case .object(let r)? = resources["script_runtime"] { r } else { [:] } }()

        var metadata: [String: JSONValue] = [
            "main_module": .string(entrypoint),
            "bindings": .array(bindings.filter { !isSecretBinding($0) }),
            // Keeps the secrets of the latest *uploaded* version, not the live one. Every version
            // since the last publish (including a copy left by a failed go-back) carries the same
            // secrets, so that's today's. A name that was plain text then and is a secret now is
            // sent and kept both, which Cloudflare refuses (settingsChanged); a name that was a
            // secret then and isn't now is caught after the upload (`secretNames`).
            "keep_bindings": .array(secretBindingTypes.sorted().map(JSONValue.string)),
            "annotations": .object(["workers/message": .string(message), "workers/tag": .string("anglesite")]),
        ]
        for key in ["compatibility_date", "compatibility_flags", "limits"] {
            if let value = runtime[key] { metadata[key] = value }
        }
        var assets: [String: JSONValue] = ["jwt": .string(assetsJWT)]
        if case .object(var config)? = runtime["assets"] {
            let routes = config.removeValue(forKey: "raw_run_worker_first")
            config["static_routing"] = nil
            config["serve_directly"] = nil
            if let routes { config["run_worker_first"] = routes }
            assets["config"] = .object(config)
        }
        metadata["assets"] = .object(assets)
        metadata["exports"] = WorkerDurableObjectClass.uploadExports(heldClasses)
        return .object(metadata)
    }

    /// What must be identical between the chosen version and the new one: code (the script's
    /// etag), runtime settings and bindings. Secrets and the declared Durable Object classes are left
    /// out (they're today's on purpose), as is where the version was deployed from.
    static func comparableResources(of version: [String: JSONValue]) -> JSONValue {
        guard case .object(var resources)? = version["resources"] else { return .null }
        resources["exports"] = nil
        if case .object(var runtime)? = resources["script_runtime"] {
            runtime["exports"] = nil
            runtime["migration_tag"] = nil
            resources["script_runtime"] = .object(runtime)
        }
        if case .object(var script)? = resources["script"] {
            script["last_deployed_from"] = nil
            resources["script"] = .object(script)
        }
        if case .array(let bindings)? = resources["bindings"] {
            let kept = bindings.filter { !isSecretBinding($0) }
            resources["bindings"] = .array(kept.sorted { describe($0) < describe($1) })
        }
        return .object(resources)
    }

    /// The names of `version`'s secret bindings.
    static func secretNames(of version: [String: JSONValue]) -> Set<String> {
        guard case .object(let resources)? = version["resources"], case .array(let bindings)? = resources["bindings"]
        else { return [] }
        return Set(bindings.compactMap { binding in
            guard isSecretBinding(binding), case .object(let object) = binding, case .string(let name)? = object["name"]
            else { return nil }
            return name
        })
    }

    /// Dotted paths (two levels deep, e.g. `script_runtime.usage_model`) where `a` and `b` differ,
    /// for a log line that names what the copy didn't carry.
    static func differingKeys(_ a: JSONValue, _ b: JSONValue, prefix: String = "", depth: Int = 2) -> [String] {
        guard a != b else { return [] }
        guard depth > 0, case .object(let left) = a, case .object(let right) = b else {
            return [prefix.isEmpty ? "(everything)" : prefix]
        }
        return Set(left.keys).union(right.keys).sorted().flatMap { key in
            differingKeys(left[key] ?? .null, right[key] ?? .null,
                          prefix: prefix.isEmpty ? key : "\(prefix).\(key)", depth: depth - 1)
        }
    }

    private static func isSecretBinding(_ binding: JSONValue) -> Bool {
        guard case .object(let object) = binding, case .string(let type)? = object["type"] else { return false }
        return secretBindingTypes.contains(type)
    }

    /// Stable JSON text, for comparing and logging.
    static func describe(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "?"
    }

    // MARK: Failures

    /// A refusal of the new version for what it contains: a 400 or 422 (a validation error, such
    /// as a binding to storage that's gone), never the secret-changed code a rollback would get.
    /// Other 4xx are about the request, not the site (429 rate limited, 409 a deployment already
    /// running, 401/403 the sign-in), so they don't tell the owner their settings changed.
    static func isSettingsRefusal(_ failure: CloudflareCallFailure) -> Bool {
        (failure.status == 400 || failure.status == 422) && !failure.codes.contains(secretChangedCode)
    }

    private func failure(for error: any Error, _ request: Request) async -> Failure {
        switch error {
        case let call as CloudflareCallFailure where call.status == 401 || call.status == 403:
            await log(request, "couldn't go back: Cloudflare refused the sign-in: \(call)")
            return .signInNeeded
        case CloudflareError.unauthorized:
            await log(request, "couldn't go back: Cloudflare refused the sign-in")
            return .signInNeeded
        case is URLError:
            await log(request, "couldn't go back: no connection to Cloudflare: \(error)")
            return .offline
        case let call as CloudflareCallFailure where call.codes.contains(Self.secretChangedCode):
            await log(request, "internal error: Cloudflare answered as if going back were a rollback: \(call)")
            return .failed
        default:
            await log(request, "internal error: going back failed: \(error)")
            return .failed
        }
    }

    private func log(_ request: Request, _ text: String, level: ConsoleLevel = .error) async {
        await logCenter.append(source: request.logSource, level: level, text: text)
    }
}
