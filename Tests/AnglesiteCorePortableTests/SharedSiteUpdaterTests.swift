import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

extension TeamGitTests {
/// How a teammate's publish gets into the site that is open on this computer.
@Suite("SharedSiteUpdater")
struct SharedSiteUpdaterTests {
    /// This person's site, and a teammate who publishes with Git.
    struct Site {
        let folder: URL
        let source: URL
        let config: URL
        let teammate: URL
        let template: URL
        let copy: SharedCopy
        var appVersion = "2.0.0"

        init(_ files: [String: String]) async throws {
            folder = try makeTempDir(prefix: "shared-site")
            source = folder.appendingPathComponent("Source")
            config = folder.appendingPathComponent("Config")
            teammate = folder.appendingPathComponent("teammate")
            template = folder.appendingPathComponent("template")
            try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
            try PublishCheckoutTests.Fixture.write("app", template, "scripts/build.ts")
            let shared = folder.appendingPathComponent("shared.git")
            _ = try Self.git(["init", "-q", "--bare", "-b", "main", shared.path], folder)
            for (path, text) in files { try PublishCheckoutTests.Fixture.write(text, teammate, path) }
            _ = try Self.git(["init", "-q", "-b", "main"], teammate)
            _ = try Self.git(["remote", "add", "origin", shared.path], teammate)
            try Self.publish("first", in: teammate)
            copy = try await SharedCopy.make(from: shared.absoluteString, at: source)
            try SharedSiteState(version: #require(try await copy.get()).id).save(to: config)
        }

        static let git = PublishCheckoutTests.Fixture.git

        static func publish(_ message: String, in teammate: URL) throws {
            _ = try git(["-c", "core.autocrlf=false", "add", "-A"], teammate)
            _ = try git(["commit", "-q", "-m", message], teammate)
            _ = try git(["push", "-q", "origin", "main"], teammate)
        }

        /// The teammate publishes these files; `nil` deletes one.
        func publish(_ files: [String: String?], _ message: String = "change") throws {
            for (path, text) in files where text == nil { try FileManager.default.removeItem(at: teammate.appendingPathComponent(path)) }
            for (path, text) in files { if let text { try PublishCheckoutTests.Fixture.write(text, teammate, path) } }
            try Self.publish(message, in: teammate)
        }

        func write(_ text: String, _ path: String) throws { try PublishCheckoutTests.Fixture.write(text, source, path) }

        /// This person saves an edit, as the app does.
        func save(_ text: String, _ path: String) throws {
            try write(text, path)
            _ = try Self.git(["add", "-A"], source)
            _ = try Self.git(["commit", "-q", "-m", "mine"], source)
        }

        func text(_ path: String) -> String? { try? String(contentsOf: source.appendingPathComponent(path), encoding: .utf8) }
        func status() throws -> String { try Self.git(["status", "--porcelain"], source) }
        func state() throws -> SharedSiteState { try #require(try SharedSiteState.load(from: config)) }

        var updater: SharedSiteUpdater {
            SharedSiteUpdater(copy: copy, configDirectory: config, templateDirectory: template, appVersion: appVersion)
        }

        func update(isEditing: Bool = false) async throws -> SharedSiteUpdater.Update? { try await updater.update { isEditing } }

        func remove() { try? FileManager.default.removeItem(at: folder) }
    }

    private static let page = "# Events\n\nWe meet at the park.\n\nBring water.\n"

    @Test("a teammate's publish goes next to this person's own work, also work that isn't saved in the history")
    func bothChanged() async throws {
        let site = try await Site(["a.md": Self.page, "b.md": "b\n", "gone/c.md": "c\n"])
        defer { site.remove() }
        try site.save(Self.page.replacingOccurrences(of: "Bring water.", with: "Bring lights."), "a.md")
        try site.write("mine, not saved\n", "b.md")
        try site.publish(["new/ü.md": "new\n"], "Add a page")
        try site.publish(["a.md": Self.page.replacingOccurrences(of: "at the park", with: "at the library"), "gone/c.md": nil], "Change the events")

        let update = try #require(try await site.update())
        #expect(update.paths == ["a.md", "gone/c.md", "new/ü.md"])
        #expect(update.openPaths.isEmpty && !update.needsNewerApp && !update.packagesChanged)
        #expect(update.publishes.map(\.message) == ["Change the events", "Add a page"])
        #expect(update.newestPaths == ["a.md", "gone/c.md"])
        #expect(site.text("a.md") == "# Events\n\nWe meet at the library.\n\nBring lights.\n")
        #expect(site.text("new/ü.md") == "new\n")
        #expect(!FileManager.default.fileExists(atPath: site.source.appendingPathComponent("gone").path))
        // The changes are in the history, and the other file is as it was.
        #expect(try site.status() == "M b.md" && site.text("b.md") == "mine, not saved\n")
        // Nothing new, nothing to do.
        let version = try await site.copy.saved()
        #expect(try await site.update() == SharedSiteUpdater.Update())
        #expect(try await site.copy.saved() == version)
    }

    @Test("the same sentence stays as this person wrote it, with a question that waits until they answer")
    func question() async throws {
        let site = try await Site(["a.md": Self.page])
        defer { site.remove() }
        try site.save(Self.page.replacingOccurrences(of: "at the park", with: "at the station"), "a.md")
        try site.publish(["a.md": Self.page.replacingOccurrences(of: "at the park.", with: "at the library.\n\nCome early.")])
        #expect(try await site.update()?.openPaths == ["a.md"])
        #expect(site.text("a.md") == "# Events\n\nWe meet at the station.\n\nCome early.\n\nBring water.\n")

        // What this person deletes after that stays deleted, and the next publish of a teammate comes in.
        try site.save("# Events\n\nWe meet at the station.\n\nBring water.\n", "a.md")
        try site.publish(["a.md": "# Events\n\nWe meet at the library.\n\nCome early.\n\nBring water and a snack.\n"])
        #expect(try await site.update()?.openPaths == ["a.md"])
        #expect(site.text("a.md") == "# Events\n\nWe meet at the station.\n\nBring water and a snack.\n")

        // Typing the same text is an answer.
        try site.save("# Events\n\nWe meet at the library.\n\nBring water and a snack.\n", "a.md")
        let update = try #require(try await site.update())
        #expect(update.openPaths.isEmpty && update.paths.isEmpty)
        #expect(site.text("a.md") == "# Events\n\nWe meet at the library.\n\nBring water and a snack.\n")
    }

    @Test("two photos under one name: this person's stays, and the question stays through the next publish")
    func photo() async throws {
        let site = try await Site(["a.jpg": "\0old", "b.jpg": "\0old"])
        defer { site.remove() }
        try site.save("\0mine", "a.jpg")
        try site.publish(["a.jpg": "\0theirs", "b.jpg": "\0new"])
        #expect(try await site.update()?.openPaths == ["a.jpg"])
        #expect(site.text("a.jpg") == "\0mine" && site.text("b.jpg") == "\0new")
        try site.publish(["b.jpg": "\0newer"])
        #expect(try await site.update()?.openPaths == ["a.jpg"])
        // The teammate goes back to the old photo, so only this person changed it.
        try site.publish(["a.jpg": "\0old"])
        #expect(try await site.update()?.openPaths == [])
        #expect(site.text("a.jpg") == "\0mine")
    }

    @Test("the app's own files come from the shared copy, and a package of this person stays")
    func appOwned() async throws {
        func package(_ packages: String) -> String { "{\n  \"dependencies\": {\n    \(packages)\n  }\n}\n" }
        let site = try await Site([
            "scripts/build.ts": "1", "package.json": package("\"astro\": \"1\""), "package-lock.json": "{\"v\": 1}",
            ".site-config": "ANGLESITE_VERSION=1.0.0\n",
        ])
        defer { site.remove() }
        try DependencyBaseline.save(["astro": "1", "other": "4"], to: site.config)
        try site.write(package("\"swup\": \"5\",\n    \"astro\": \"1\""), "package.json")
        try site.write("{\"v\": \"mine\"}", "package-lock.json")
        try site.save("mine", "scripts/build.ts")
        try site.publish([
            "scripts/build.ts": "3", "package.json": package("\"astro\": \"2\""), "package-lock.json": "{\"v\": 2}",
            ".site-config": "ANGLESITE_VERSION=2.10.0\n",
        ])

        let update = try #require(try await site.update())
        #expect(update.openPaths.isEmpty && update.packagesChanged)
        #expect(update.needsNewerApp)
        #expect(SharedSiteUpdater.isKeptByNewerApp(sourceDirectory: site.source, configDirectory: site.config, appVersion: "2.9.0"))
        #expect(!SharedSiteUpdater.isKeptByNewerApp(sourceDirectory: site.source, configDirectory: site.config, appVersion: "2.10.0"))
        #expect(site.text("scripts/build.ts") == "3")
        let packages = try PackageJSONDependencies.extract(from: #require(site.text("package.json")))
        #expect(packages == ["astro": "2", "swup": "5"])
        #expect(site.text("package-lock.json") == nil, "the preview makes it again")
        #expect(DependencyBaseline.load(from: site.config) == ["astro": "2", "other": "4"])
    }

    @Test("a file takes the place of a folder, a name gets other capital letters, and a program stays one")
    func names() async throws {
        let site = try await Site(["menu/a.md": "a\n", "About.md": "about\n", "x": "x\n", "run.sh": "1\n"])
        defer { site.remove() }
        try site.publish(["menu/a.md": nil, "About.md": nil, "x": nil])
        // In two steps, because on some computers both names are one file.
        try FileManager.default.removeItem(at: site.teammate.appendingPathComponent("menu"))
        try PublishCheckoutTests.Fixture.write("menu\n", site.teammate, "menu")
        try PublishCheckoutTests.Fixture.write("about us\n", site.teammate, "about.md")
        try PublishCheckoutTests.Fixture.write("y\n", site.teammate, "x/y.md")
        #if !os(Windows)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: site.teammate.appendingPathComponent("run.sh").path)
        #endif
        try Site.publish("names", in: site.teammate)
        try site.save("About, by me\n", "About.md")

        #expect(try await site.update()?.openPaths == ["about.md"])
        let files = try Site.git(["ls-tree", "-r", "--name-only", "HEAD"], site.source).split(separator: "\n").map(String.init)
        #expect(files == ["about.md", "menu", "run.sh", "x/y.md"])
        #expect(try site.text("about.md") == "About, by me\n" && site.status().isEmpty)
        #expect(site.text("menu") == "menu\n" && site.text("x/y.md") == "y\n")
        #if !os(Windows)
        #expect(FileManager.default.isExecutableFile(atPath: site.source.appendingPathComponent("run.sh").path))
        #endif
    }

    @Test("when a file can't be written, all files are as they were")
    func failure() async throws {
        let site = try await Site(["a.md": "a\n", "b.md": "b\n"])
        defer { site.remove() }
        try site.publish(["a.md": "new\n", "b.md": nil, "menu": "menu\n"])
        // A folder of this person's, which isn't in the history, has the name of the new file.
        try site.write("mine\n", "menu/mine.txt")
        let state = try site.state(), version = try await site.copy.saved()
        await #expect(throws: (any Error).self) { try await site.update() }
        #expect(site.text("a.md") == "a\n" && site.text("b.md") == "b\n" && site.text("menu/mine.txt") == "mine\n")
        #expect(try site.state() == state)
        #expect(try await site.copy.saved() == version)
        #expect(try site.status() == "?? menu/")
    }

    @Test("a link is never taken from the shared copy, and no name leads out of the site")
    func links() async throws {
        let site = try await Site(["a.md": "a\n", "target": "../../secret"])
        defer { site.remove() }
        let blob = try Site.git(["rev-parse", "HEAD:target"], site.teammate)
        _ = try Site.git(["update-index", "--add", "--cacheinfo", "120000,\(blob),link"], site.teammate)
        _ = try Site.git(["commit", "-q", "-m", "link"], site.teammate)
        _ = try Site.git(["push", "-q", "origin", "main"], site.teammate)
        await #expect(throws: SharedCopyFailure.self) { try await site.update() }
        #expect(site.text("link") == nil)
        for path in ["../a", "a/../b", ".git/config", "a/.GIT/config", ".g\u{200C}it/config", "GIT~1/config", "/a", "a//b", ""] {
            #expect(!SharedSiteUpdater.isSafe(path), "\(path)")
        }
        #expect(SharedSiteUpdater.isSafe("src/pages/é .github/a.md") && SharedSiteUpdater.isSafe(".github/a.yml"))
    }

    @Test("while the person types, nothing changes")
    func typing() async throws {
        let site = try await Site(["a.md": "a\n"])
        defer { site.remove() }
        try site.publish(["a.md": "new\n"])
        #expect(try await site.update(isEditing: true) == nil)
        #expect(site.text("a.md") == "a\n")
        #expect(try await site.update()?.paths == ["a.md"])
    }

    @Test("a check that nobody asked for never waits for a question about the sign-in")
    func signInQuestion() async throws {
        let site = try await Site(["a.md": "one\n"])
        defer { site.remove() }
        try site.publish(["a.md": "two\n"])
        let asking = SharedCopyTests.Accident(engine: site.copy.engine, asksForSignIn: true)
        let updater = SharedSiteUpdater(
            copy: SharedCopy(directory: site.source, engine: asking), configDirectory: site.config, templateDirectory: site.template)
        await #expect(throws: SharedCopyFailure(reason: "no question now")) {
            try await updater.update(unless: { false }, ownerIsPresent: false)
        }
        #expect(site.text("a.md") == "one\n")
        #expect(try await updater.update(unless: { false })?.paths == ["a.md"])
        #expect(site.text("a.md") == "two\n")
    }

    @Test("a site whose history is in Config, as in iCloud Drive, is updated too")
    func historyInConfig() async throws {
        let site = try await Site(["a.md": "a\n"])
        defer { site.remove() }
        let history = site.config.appendingPathComponent("repo.nosync")
        try FileManager.default.moveItem(at: site.source.appendingPathComponent(".git"), to: history)
        try PublishCheckoutTests.Fixture.write("gitdir: ../Config/repo.nosync\n", site.source, ".git")
        try site.publish(["a.md": "new\n"])
        #expect(try await site.update()?.paths == ["a.md"])
        #expect(try site.text("a.md") == "new\n" && site.status().isEmpty)
    }

    @Test("a site that one person edits has no shared copy")
    func notShared() async throws {
        let config = try makeTempDir(prefix: "one-person")
        defer { try? FileManager.default.removeItem(at: config) }
        #expect(!SharedSiteUpdater.isShared(configDirectory: config))
        #expect(try SharedSiteState.load(from: config) == nil)
    }
}
}
