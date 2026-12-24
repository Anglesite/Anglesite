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

    @Test("two writers of one site never commit at once, and settled(in:) waits for both (#2679)")
    func serializedAcrossWriters() async {
        let recorder = Recorder()
        let site = URL(fileURLWithPath: "/tmp/site-\(UUID().uuidString)")
        let commit: SettingsCommitter.Commit = { _, paths, message in
            await recorder.record(paths, message)
            return "abc"
        }
        let settings = SettingsCommitter(sourceDirectory: site, commit: commit)
        for number in 1...3 {
            settings(["anglesite.json"], "settings \(number)")
            SettingsCommitter.commitChanged(["src/a.css"], in: site, message: "design \(number)", commit: commit)
        }
        await SettingsCommitter.settled(in: site)

        #expect(await recorder.requests.count == 6)
        #expect(await !recorder.overlapped)
    }

    /// `git_index_add_all` reads `[slug]` as a pattern, so on Apple platforms the path is escaped.
    @Test("a dynamic route's file is committed, and so is putting it back (#2679)")
    func dynamicRoute() async throws {
        let repo = try repo()
        let path = "src/pages/[slug].astro"
        try Repo.write("one\n", repo.host, path)
        await SettingsCommitter.run([path], in: repo.host, message: "anglesite: apply copy suggestion")
        #expect(try Repo.git(["show", "HEAD:\(path)"], in: repo.host) == "one")

        let host = repo.host
        _ = await NativeContentOperations(siteDirectory: { _ in host })
            .restoreContent(siteID: "s", relativePath: path, contents: "two\n")
        #expect(try Repo.git(["show", "HEAD:\(path)"], in: repo.host) == "two")
    }

    @Test("a file saved in the code editor is published alone, and one outside the site is left alone (#2679)")
    func editedFile() async throws {
        let repo = try repo()
        let path = "src/pages/[slug].astro"
        try Repo.write("<h1>New</h1>\n", repo.host, path)
        try Repo.write("half-written\n", repo.host, "src/pages/other.astro")

        await SettingsCommitter.commitEditedFile(repo.host.appendingPathComponent(path), in: repo.host).value

        _ = try repo.prepare()
        #expect(repo.text(repo.publish, path) == "<h1>New</h1>\n")
        #expect(repo.text(repo.publish, "src/pages/other.astro") == nil)

        // A folder whose name only starts like the site's isn't inside it.
        let recorder = Recorder()
        for outside in [repo.host.path + "-copy/index.astro", repo.host.path, "/tmp/index.astro"] {
            await SettingsCommitter.commitEditedFile(URL(fileURLWithPath: outside), in: repo.host) { _, paths, message in
                await recorder.record(paths, message)
                return "abc"
            }.value
        }
        #expect(await recorder.requests.isEmpty)
    }

    @Test("a commit in progress keeps the app from being ended, and quitting waits for it (#2679)")
    func commitOutlivesTheSave() async {
        let controller = SuddenTerminationController(disable: {}, enable: {})
        let site = URL(fileURLWithPath: "/tmp/site-\(UUID().uuidString)")
        let (gate, opener) = AsyncStream<Void>.makeStream()
        let work = SettingsCommitter.commitEditedFile(
            site.appendingPathComponent("index.astro"), in: site, suddenTermination: controller
        ) { _, _, _ in
            for await _ in gate {}
            return "abc"
        }
        #expect(controller.activeLeaseCount == 1, "taken before the save returns")
        let quit = Task {
            await SettingsCommitter.allSettled()
            return controller.activeLeaseCount
        }
        for _ in 0..<50 { await Task.yield() }
        #expect(controller.activeLeaseCount == 1)

        opener.finish()
        await work.value
        #expect(controller.activeLeaseCount == 0)
        #expect(await quit.value == 0)
    }

    @Test("a picture added to the site is published, and one taken out again isn't (#2679)")
    func mediaFiles() async throws {
        let repo = try repo()
        let path = "public/images/shop.png"
        try Repo.write("picture", repo.host, path)
        await SettingsCommitter.commitChanged([path], in: repo.host, message: "anglesite: update media files").value
        _ = try repo.prepare()
        #expect(repo.text(repo.publish, path) == "picture")

        try FileManager.default.removeItem(at: repo.host.appendingPathComponent(path))
        await SettingsCommitter.commitChanged([path], in: repo.host, message: "anglesite: update media files").value
        _ = try repo.prepare()
        #expect(repo.text(repo.publish, path) == nil)
        #expect(try Repo.git(["status", "--porcelain"], in: repo.host) == "")
    }

    @Test("a removed file that can't be committed is logged, but not one the site's history never had (#2679)")
    func failedRemovalIsLogged() async throws {
        let repo = try repo()
        let log = LogCenter()
        let path = "public/images/shop.png"
        try Repo.write("picture", repo.host, path)
        await SettingsCommitter.commitChanged([path], in: repo.host, message: "add", logCenter: log).value
        try FileManager.default.removeItem(at: repo.host.appendingPathComponent(path))

        await SettingsCommitter.commitChanged(
            ["public/images/never.png"], in: repo.host, message: "remove", commit: { _, _, _ in nil }, logCenter: log
        ).value
        #expect(await log.snapshot().isEmpty)

        await SettingsCommitter.commitChanged(
            [path], in: repo.host, message: "remove", commit: { _, _, _ in nil }, logCenter: log
        ).value
        #expect(await log.snapshot().map(\.text).count { $0.contains(path) } == 1)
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
