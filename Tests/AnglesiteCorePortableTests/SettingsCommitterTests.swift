import Foundation
import Testing
@testable import AnglesiteCore

/// Settings the app saves to `Source/` are committed, because a publish builds only committed
/// work (#2255, #2630).
@Suite("Saved settings reach the next publish (#2630)")
@MainActor
struct SettingsCommitterTests {
    typealias Repo = PublishCheckoutTests.Fixture

    /// One recorded commit request.
    struct Request: Equatable, Sendable {
        let paths: [String]
        let message: String
    }

    actor Recorder {
        private(set) var requests: [Request] = []
        private(set) var overlapped = false
        private var running = false

        func record(_ paths: [String], _ message: String) async {
            if running { overlapped = true }
            running = true
            for _ in 0..<20 { await Task.yield() }
            requests.append(Request(paths: paths, message: message))
            running = false
        }
    }

    /// A site repository whose commits need no identity from the machine.
    private func repo() throws -> Repo {
        let repo = try Repo()
        try Repo.git(["config", "user.name", "T"], in: repo.host)
        try Repo.git(["config", "user.email", "t@example.com"], in: repo.host)
        return repo
    }

    @Test("a setting saved to an existing file and one saved to a new file are both in the published build")
    func committedSettingsReachTheCheckout() async throws {
        let repo = try repo()
        try Repo.write("SITE_NAME=Acme\n", repo.host, ".site-config")
        let committer = SettingsCommitter(sourceDirectory: repo.host)
        await committer([".site-config"], "anglesite: add settings").value

        try Repo.write("SITE_NAME=Acme\nLANG=fr\n", repo.host, ".site-config")
        try Repo.write(#"{"version":1,"typography":false}"#, repo.host, "anglesite.json")
        await committer([".site-config", "anglesite.json"], "anglesite: update settings").value

        let result = try repo.prepare()
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(repo.text(repo.publish, ".site-config")?.contains("LANG=fr") == true)
        #expect(repo.text(repo.publish, "anglesite.json")?.contains("typography") == true)
        #expect(try Repo.git(["log", "-1", "--format=%s"], in: repo.host) == "anglesite: update settings")
    }

    @Test("a commit takes only the files it names")
    func commitsOnlyNamedFiles() async throws {
        let repo = try repo()
        try Repo.write("LANG=fr\n", repo.host, ".site-config")
        try Repo.write("# Half-written\n", repo.host, "src/pages/about.md")

        await SettingsCommitter(sourceDirectory: repo.host)([".site-config"], "anglesite: update website language").value

        #expect(try Repo.git(["show", "--format=", "--name-only", "HEAD"], in: repo.host) == ".site-config")
    }

    @Test("quick changes are committed one at a time, in order, and settled() waits for all of them")
    func serialized() async {
        let recorder = Recorder()
        let committer = SettingsCommitter(sourceDirectory: URL(fileURLWithPath: "/tmp/site")) { _, paths, message in
            await recorder.record(paths, message)
            return "abc"
        }
        for number in 1...5 { committer(["anglesite.json"], "\(number)") }
        await committer.settled()

        #expect(await recorder.requests == (1...5).map { Request(paths: ["anglesite.json"], message: "\($0)") })
        #expect(await !recorder.overlapped)
    }

    @Test("a commit that fails is logged, and the next one still runs")
    func failureIsLogged() async {
        let log = LogCenter()
        let recorder = Recorder()
        let committer = SettingsCommitter(
            sourceDirectory: URL(fileURLWithPath: "/tmp/site"),
            commit: { _, paths, message in
                await recorder.record(paths, message)
                return message == "first" ? nil : "abc"
            }, logCenter: log)
        committer(["redirects.json"], "first")
        await committer(["utm-codes.json"], "second").value

        let lines = await log.snapshot().map(\.text)
        #expect(lines.count == 1)
        #expect(lines.first?.contains("redirects.json") == true)
        #expect(await recorder.requests.count == 2)
    }

    // MARK: - Integrations

    private static let plan = OperationPlan(
        integrationID: .giscus,
        steps: [
            .createFile(relativePath: "src/components/Comments.astro", contents: "C"),
            .createFile(relativePath: "src/pages/edited.astro", contents: "ours"),
            .injectAnchor(relativeFile: "src/layouts/Post.astro", anchor: "comments", id: "giscus",
                          snippet: "<Comments />", style: .html),
            .upsertConfig([ConfigKV(key: "GISCUS_REPO", value: "a/b")]),
        ],
        warnings: [])

    private func operations(_ source: URL, _ recorder: Recorder) -> IntegrationOperations {
        IntegrationOperations(
            sourceDirectory: { _ in source }, templateDirectory: { nil },
            commit: { _, paths, message in
                await recorder.record(paths, message)
                return "abc"
            })
    }

    @Test("adding an integration commits the files it wrote, not one the owner had edited")
    func integrationCommits() async throws {
        let repo = try repo()
        try Repo.write("<main/><!-- anglesite:comments -->\n", repo.host, "src/layouts/Post.astro")
        try Repo.write("the owner's\n", repo.host, "src/pages/edited.astro")
        let recorder = Recorder()

        let terminal = await operations(repo.host, recorder).apply(Self.plan, siteID: "s1")

        #expect(terminal == .done(integrationID: "giscus"))
        #expect(await recorder.requests == [Request(
            paths: ["src/components/Comments.astro", "src/layouts/Post.astro", ".site-config"],
            message: "anglesite: set up giscus")])
    }

    @Test("a file the setup creates and then adds to is committed too")
    func createdThenInjectedFileIsCommitted() async throws {
        let repo = try repo()
        let recorder = Recorder()
        let plan = OperationPlan(
            integrationID: .giscus,
            steps: [
                .createFile(relativePath: "src/pages/new.astro", contents: "<!-- anglesite:comments -->\n"),
                .injectAnchor(relativeFile: "src/pages/new.astro", anchor: "comments", id: "giscus",
                              snippet: "<Comments />", style: .html),
            ],
            warnings: [])

        _ = await operations(repo.host, recorder).apply(plan, siteID: "s1")

        #expect(await recorder.requests.map(\.paths) == [["src/pages/new.astro"]])
    }

    @Test("a setup that stops partway commits nothing")
    func failedIntegrationCommitsNothing() async throws {
        let repo = try repo() // no src/layouts/Post.astro to add to
        let recorder = Recorder()

        let terminal = await operations(repo.host, recorder).apply(Self.plan, siteID: "s1")

        guard case .failed = terminal else { Issue.record("expected a failure, got \(terminal)"); return }
        #expect(await recorder.requests.isEmpty)
    }

    // MARK: - Site name

    @Test("renaming an unpublished site commits SITE_NAME; the same name again commits nothing")
    func renameCommits() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("rename-\(UUID().uuidString)")
        let source = base.appendingPathComponent("Source"), config = base.appendingPathComponent("Config")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try Repo.write("SITE_NAME=Untitled\nCF_PROJECT_NAME=untitled\n", source, ".site-config")

        func rename() -> Bool {
            UntitledSitePropagation.propagateIfUntitled(
                newDisplayName: "Acme Bakery", siteDirectory: source, configDirectory: config)
        }
        #expect(rename())
        #expect(!rename())
        #expect(try String(contentsOf: source.appendingPathComponent(".site-config"), encoding: .utf8)
            .contains("SITE_NAME=Acme Bakery"))
    }
}
