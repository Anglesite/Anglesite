import Foundation
import Testing
@testable import AnglesiteCore

@Suite("PublishHistoryRecorder (#2213)")
struct PublishHistoryRecorderTests {
    private actor Calls {
        var deploymentReads = 0
        var sessions: [AssetManifest] = []
        var sleeps: [Double] = []
        func read() -> Int { deploymentReads += 1; return deploymentReads }
        func session(_ manifest: AssetManifest) { sessions.append(manifest) }
        func slept(_ seconds: Double) { sleeps.append(seconds) }
    }

    private struct Failure: Error {}

    private let started = Date(timeIntervalSince1970: 1_800_000_000)

    private func configDir(workerName: String? = "my-site") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PublishHistoryRecorderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let workerName {
            try WranglerConfigFile.write(
                "name = \"\(workerName)\"\nmain = \"dist/_worker.js\"\n\n[assets]\nname = \"ASSETS\"\n",
                configDirectory: dir)
        }
        return dir
    }

    private func recorder(
        _ calls: Calls, logs: LogCenter = LogCenter(),
        deployments: @escaping @Sendable (Int) throws -> WorkerDeploymentSummary?,
        needsFiles: Bool = false, sessionFails: Bool = false
    ) -> PublishHistoryRecorder {
        PublishHistoryRecorder(
            latestDeployment: { _, scriptName, _ in
                #expect(scriptName == "my-site")
                return try deployments(await calls.read())
            },
            sessionNeedsFiles: { _, _, manifest, _ in
                await calls.session(manifest)
                if sessionFails { throw Failure() }
                return needsFiles
            },
            sleep: { await calls.slept($0) },
            logCenter: logs)
    }

    private func deployment(_ n: Int, at date: Date) -> WorkerDeploymentSummary {
        WorkerDeploymentSummary(deploymentID: "d\(n)", versionID: "v\(n)", createdOn: date)
    }

    private let manifest: AssetManifest = [
        "/index.html": AssetManifestFile(hash: "home", size: 100),
        "/_astro/site.css": AssetManifestFile(hash: "css", size: 2000),
    ]

    private func publish(
        _ dir: URL, accountID: String? = "acct", manifest: AssetManifest? = nil, versionID: String? = nil
    ) -> PublishHistoryRecorder.Publish {
        .init(
            configDirectory: dir, accountID: accountID, apiToken: "token", manifest: manifest,
            sourceCommit: "abc123", versionID: versionID, origin: .edit, startedAt: started, logSource: "deploy:test")
    }

    private func stderr(_ logs: LogCenter) async -> String {
        await logs.snapshot().map(\.text).joined(separator: "\n")
    }

    @Test("a publish is recorded with its version, deployment, commit and manifest")
    func recordsPublish() async throws {
        let dir = try configDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let calls = Calls()
        let when = started.addingTimeInterval(20)
        let entry = try #require(await recorder(calls, deployments: { _ in deployment(1, at: when) })
            .record(publish(dir, manifest: manifest)))
        #expect(entry.versionID == "v1")
        #expect(entry.deploymentID == "d1")
        #expect(entry.publishedAt == when)
        #expect(entry.sourceCommit == "abc123")
        #expect(entry.origin == .edit)
        #expect(await calls.sessions == [manifest], "the manifest is checked against Cloudflare")
        let store = PublishHistoryStore(configDirectory: dir)
        #expect(await store.entries() == [entry])
        #expect(await store.manifest(for: entry) == manifest)
    }

    @Test("a deployment list that doesn't show this publish yet is read again")
    func staleReadRetries() async throws {
        let dir = try configDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let calls = Calls()
        let old = started.addingTimeInterval(-3600)
        let entry = await recorder(calls, deployments: { n in
            n < 3 ? deployment(0, at: old) : deployment(1, at: started.addingTimeInterval(5))
        }).record(publish(dir))
        #expect(entry?.versionID == "v1")
        #expect(await calls.sleeps == [1, 2])
    }

    @Test("a stale read of the previous publish, made just before this one, isn't recorded as this one")
    func previousPublishNotMistaken() async throws {
        let dir = try configDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let previous = deployment(0, at: started.addingTimeInterval(-10))
        try await PublishHistoryStore(configDirectory: dir).append(PublishHistoryEntry(
            versionID: previous.versionID, deploymentID: previous.deploymentID,
            publishedAt: previous.createdOn, sourceCommit: nil, origin: .edit))
        let reads: @Sendable (Int) -> WorkerDeploymentSummary = { n in
            n < 2 ? previous : deployment(1, at: started.addingTimeInterval(5))
        }

        // Without wrangler's version ID: the deployment the history already has is rejected.
        let calls = Calls()
        #expect(await recorder(calls, deployments: reads).record(publish(dir))?.versionID == "v1")
        #expect(await calls.deploymentReads == 2)
        #expect(await PublishHistoryStore(configDirectory: dir).entries().map(\.versionID) == ["v0", "v1"])
    }

    @Test("with wrangler's version ID, only a deployment serving it is this publish")
    func matchesWranglerVersion() async throws {
        let dir = try configDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let calls = Calls()
        // An unrecorded deployment from moments ago (e.g. published from a terminal) isn't enough.
        let entry = await recorder(calls, deployments: { n in
            n < 3 ? deployment(9, at: started) : deployment(1, at: started.addingTimeInterval(5))
        }).record(publish(dir, versionID: "v1"))
        #expect(entry?.versionID == "v1")
        #expect(await calls.deploymentReads == 3)
    }

    @Test("a deployments read that fails is retried like a stale one")
    func failedReadRetried() async throws {
        let dir = try configDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let calls = Calls()
        let entry = await recorder(calls, deployments: { n in
            if n == 1 { throw Failure() }
            return deployment(1, at: started)
        }).record(publish(dir))
        #expect(entry?.versionID == "v1")
        #expect(await calls.sleeps == [1])

        let logs = LogCenter()
        let failing = Calls()
        #expect(await recorder(failing, logs: logs, deployments: { _ in throw Failure() }).record(publish(dir)) == nil)
        #expect(await failing.deploymentReads == PublishHistoryRecorder.staleReadRetries + 1)
        #expect(await stderr(logs).contains("couldn't read this publish's version from Cloudflare"))
    }

    @Test("wrangler's version ID is read from its deploy output")
    func versionIDFromOutput() {
        let output = """
        Uploaded my-site (3.21 sec)
        Deployed my-site triggers (0.85 sec)
          https://my-site.example.workers.dev
        Current Version ID: 0b5f1a7e-1234-4cde-8f00-0123456789ab
        """
        #expect(PublishHistoryRecorder.versionID(fromWranglerOutput: output) == "0b5f1a7e-1234-4cde-8f00-0123456789ab")
        #expect(PublishHistoryRecorder.versionID(fromWranglerOutput: "Uploaded my-site") == nil)
    }

    @Test("cf's version ID is read from inside its | log gutter (#2081)")
    func versionIDFromCfOutput() {
        let output = """
        |  Deployed my-site triggers (0.85 sec)
        |    https://my-site.example.workers.dev
        |  Current Version ID: 0b5f1a7e-1234-4cde-8f00-0123456789ab
        """
        #expect(PublishHistoryRecorder.versionID(fromWranglerOutput: output) == "0b5f1a7e-1234-4cde-8f00-0123456789ab")
    }

    @Test("a publish Cloudflare never shows isn't recorded")
    func staleReadGivesUp() async throws {
        let dir = try configDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let calls = Calls()
        let logs = LogCenter()
        let entry = await recorder(calls, logs: logs, deployments: { _ in nil }).record(publish(dir))
        #expect(entry == nil)
        #expect(await calls.deploymentReads == PublishHistoryRecorder.staleReadRetries + 1)
        #expect(await stderr(logs).contains("doesn't show its version yet"))
        #expect(await PublishHistoryStore(configDirectory: dir).entries().isEmpty)
    }

    @Test("a manifest Cloudflare would ask files for is drift, and isn't kept")
    func driftDropsManifest() async throws {
        let dir = try configDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logs = LogCenter()
        let entry = try #require(await recorder(
            Calls(), logs: logs, deployments: { _ in deployment(1, at: started) }, needsFiles: true
        ).record(publish(dir, manifest: manifest)))
        #expect(entry.assetManifest == nil, "the version is recorded, but can't be gone back to")
        #expect(await stderr(logs).contains("internal error: manifest drift"))
    }

    @Test("a manifest that can't be checked isn't kept")
    func uncheckedManifest() async throws {
        let dir = try configDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entry = await recorder(
            Calls(), deployments: { _ in deployment(1, at: started) }, sessionFails: true
        ).record(publish(dir, manifest: manifest))
        #expect(entry?.versionID == "v1")
        #expect(entry?.assetManifest == nil)
    }

    @Test("nothing is recorded without the account, the Worker's name, or a readable deployment")
    func missingPrerequisites() async throws {
        let calls = Calls()
        let noWorker = try configDir(workerName: nil)
        let dir = try configDir()
        defer {
            try? FileManager.default.removeItem(at: noWorker)
            try? FileManager.default.removeItem(at: dir)
        }
        let rec = recorder(calls, deployments: { _ in deployment(1, at: started) })
        #expect(await rec.record(publish(dir, accountID: nil)) == nil)
        #expect(await rec.record(publish(noWorker)) == nil)
        #expect(await calls.deploymentReads == 0)
        let failing = recorder(calls, deployments: { _ in throw Failure() })
        #expect(await failing.record(publish(dir)) == nil)
    }

    @Test("the Worker's name is wrangler.toml's top-level name, not a table's")
    func workerName() throws {
        let dir = try configDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(PublishHistoryRecorder.workerName(configDirectory: dir) == "my-site")
        try WranglerConfigFile.write("main = \"x\"\n[assets]\nname = \"ASSETS\"\n", configDirectory: dir)
        #expect(PublishHistoryRecorder.workerName(configDirectory: dir) == nil)
    }

    @Test("the deploy message names the changed pages, against the last recorded manifest")
    func message() async throws {
        let dir = try configDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await PublishHistoryRecorder.message(for: nil, configDirectory: dir) == nil)
        #expect(await PublishHistoryRecorder.message(for: manifest, configDirectory: dir) == "Published with Anglesite")

        try await PublishHistoryStore(configDirectory: dir).append(
            PublishHistoryEntry(versionID: "v1", deploymentID: "d1", publishedAt: started, sourceCommit: nil, origin: .manual),
            manifest: manifest)
        #expect(await PublishHistoryRecorder.message(for: manifest, configDirectory: dir) == "No page changes")
        var next = manifest
        next["/index.html"] = AssetManifestFile(hash: "home2", size: 101)
        next["/menu/index.html"] = AssetManifestFile(hash: "menu", size: 10)
        #expect(await PublishHistoryRecorder.message(for: next, configDirectory: dir) == "Changed /, /menu/")
    }

    @Test("an EmDash site's deploy message names no pages (#2484)")
    func messageServerRendered() async throws {
        let dir = try configDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await PublishHistoryRecorder.message(for: nil, configDirectory: dir, serverRendered: true) == nil)
        #expect(await PublishHistoryRecorder.message(for: manifest, configDirectory: dir, serverRendered: true)
            == "Published with Anglesite")

        try await PublishHistoryStore(configDirectory: dir).append(
            PublishHistoryEntry(versionID: "v1", deploymentID: "d1", publishedAt: started, sourceCommit: nil, origin: .manual),
            manifest: manifest)
        #expect(await PublishHistoryRecorder.message(for: manifest, configDirectory: dir, serverRendered: true)
            == "Design or code changed")
        var next = manifest
        next["/404.html"] = AssetManifestFile(hash: "404", size: 10)
        #expect(await PublishHistoryRecorder.message(for: next, configDirectory: dir, serverRendered: true)
            == "Design or code changed")
    }

    @Test("a long list of pages is cut to ten and Cloudflare's 1000 bytes")
    func messageLimits() {
        let pages = (1...12).map { "/p\($0)/" }
        #expect(PublishHistoryRecorder.message(changedPages: pages)
            == "Changed " + pages.prefix(10).joined(separator: ", ") + " and 2 more")
        let long = (1...10).map { "/" + String(repeating: "x", count: 200) + "\($0)/" }
        #expect(PublishHistoryRecorder.message(changedPages: long).utf8.count == PublishHistoryRecorder.messageByteLimit)
    }

    @Test("the deploy message reaches wrangler as --tag and --message")
    func versionMessageArguments() {
        #expect(DeployVersionMessage.arguments(from: [:]).isEmpty)
        #expect(DeployVersionMessage.arguments(from: [DeployVersionMessage.environmentKey: "Changed /"])
            == ["--tag", "anglesite", "--message", "Changed /"])
    }

    @Test("the newest deployment serving all traffic is the live one")
    func latestDeployment() throws {
        let json = """
        {"deployments":[
          {"id":"d1","created_on":"2027-01-01T00:00:00Z","versions":[{"version_id":"v1","percentage":100}]},
          {"id":"d2","created_on":"2027-01-02T00:00:00.123456Z","versions":[{"version_id":"v2","percentage":100}]}
        ]}
        """
        let list = try JSONDecoder().decode(CFDeploymentList.self, from: Data(json.utf8))
        let latest = try #require(HTTPCloudflareClient.latest(of: list))
        #expect(latest.deploymentID == "d2")
        #expect(latest.versionID == "v2")

        let gradual = """
        {"deployments":[{"id":"d3","created_on":"2027-01-03T00:00:00Z","versions":[
          {"version_id":"v3","percentage":50},{"version_id":"v2","percentage":50}]}]}
        """
        #expect(HTTPCloudflareClient.latest(of: try JSONDecoder().decode(CFDeploymentList.self, from: Data(gradual.utf8))) == nil)
    }

    @Test("the asset-manifest script's output is read back as a manifest")
    func parseScriptOutput() {
        let output = """
        {"version":1,"directory":"dist","manifest":{"/index.html":{"hash":"abc","size":12}}}
        """
        #expect(ContainerDeployExecutor.parseAssetManifest(output) == ["/index.html": AssetManifestFile(hash: "abc", size: 12)])
        #expect(ContainerDeployExecutor.parseAssetManifest(#"{"version":2,"manifest":{}}"#) == nil)
        #expect(ContainerDeployExecutor.parseAssetManifest("not json") == nil)
    }
}
