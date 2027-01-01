import AnglesiteSiteModel
import AnglesiteTestSupport
import Foundation
import Synchronization
import Testing
@testable import AnglesiteCore

extension TeamGitTests {
/// The first copy of a shared site on a person's computer.
@Suite("SharedSiteJoiner")
struct SharedSiteJoinerTests {
    private static let ana = SharedCopyAuthor(name: "Ana Díaz", email: "42+ana@users.noreply.github.com")
    private static let files = [".site-config": "SITE_NAME=Our Club\n", "package.json": "{}\n", "src/pages/index.md": "# Hi\n"]

    private func join(
        _ site: SharedSiteUpdaterTests.Site, name: String = "Our Club", engine: any SharedCopyEngine = SharedCopyEngines.live
    ) async throws -> AnglesitePackage {
        try await SharedSiteJoiner(engine: engine).join(
            site.folder.appendingPathComponent("shared.git").absoluteString, name: name, author: Self.ana,
            into: site.folder.appendingPathComponent("Sites"), onStep: { _ in })
    }

    /// What is in the person's folder.
    private func joined(_ site: SharedSiteUpdaterTests.Site) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: site.folder.appendingPathComponent("Sites").path)) ?? []).sorted()
    }

    @Test("the new site has the files, its name, and the person who publishes from here")
    func join() async throws {
        let site = try await SharedSiteUpdaterTests.Site(Self.files)
        defer { site.remove() }
        let package = try await join(site)
        #expect(joined(site) == ["our-club.anglesite"])
        #expect(try package.readMarker().displayName == "Our Club")
        #expect(try String(contentsOf: package.sourceURL.appendingPathComponent("src/pages/index.md"), encoding: .utf8) == "# Hi\n")
        #expect(SharedSiteUpdater.isShared(configDirectory: package.configURL))
        let state = try #require(try SharedSiteState.load(from: package.configURL))
        #expect(state == SharedSiteState(version: try #require(try await site.copy.get()).id, author: Self.ana))
    }

    @Test("the joined site gets what a teammate publishes after that")
    func laterChanges() async throws {
        let site = try await SharedSiteUpdaterTests.Site(Self.files)
        defer { site.remove() }
        let package = try await join(site)
        try site.publish(["src/pages/index.md": "# Hello\n"])
        let updater = SharedSiteUpdater(
            copy: SharedCopy(directory: package.sourceURL), configDirectory: package.configURL, templateDirectory: site.template, appVersion: "2.0.0")
        #expect(try await updater.update { false } != nil)
        #expect(try String(contentsOf: package.sourceURL.appendingPathComponent("src/pages/index.md"), encoding: .utf8) == "# Hello\n")
    }

    @Test("a second site with the same name gets a number, and the first stays as it is")
    func sameName() async throws {
        let site = try await SharedSiteUpdaterTests.Site(Self.files)
        defer { site.remove() }
        _ = try await join(site)
        _ = try await join(site, name: "Our club!")
        #expect(joined(site) == ["our-club-2.anglesite", "our-club.anglesite"])
    }

    @Test("a repository that isn't a site, or is empty, makes no site")
    func notASite() async throws {
        let site = try await SharedSiteUpdaterTests.Site(["package.json": "{}\n"])
        defer { site.remove() }
        await #expect(throws: SharedSiteJoiner.Problem.notASite) { try await join(site) }
        _ = try SharedSiteUpdaterTests.Site.git(["update-ref", "-d", "refs/heads/main"], site.folder.appendingPathComponent("shared.git"))
        await #expect(throws: SharedSiteJoiner.Problem.notASite) { try await join(site) }
        #expect(joined(site) == [])
    }

    @Test("a site with names that Windows can't have, or with a link, makes no site and says which files")
    func refusedFiles() async throws {
        let site = try await SharedSiteUpdaterTests.Site(Self.files)
        defer { site.remove() }
        try FileManager.default.createSymbolicLink(
            atPath: site.teammate.appendingPathComponent("link").path, withDestinationPath: "package.json")
        try site.publish([:])
        // Straight into Git's list of files, because Windows can't make a file with this name.
        let git = SharedSiteUpdaterTests.Site.git
        let blob = try git(["rev-parse", "HEAD:package.json"], site.teammate)
        _ = try git(["-c", "core.protectNTFS=false", "update-index", "--add", "--cacheinfo", "100644,\(blob),public/a:b.txt"], site.teammate)
        _ = try git(["-c", "core.protectNTFS=false", "commit", "-q", "-m", "name"], site.teammate)
        _ = try git(["push", "-q", "origin", "main"], site.teammate)
        await #expect(throws: SharedSiteJoiner.Problem.files(["link", "public/a:b.txt"])) { try await join(site) }
        // The names are checked before any file is made, because Windows can't make each of them.
        let noFiles = SharedCopyTests.Accident(engine: SharedCopyEngines.live, canWriteFiles: false)
        await #expect(throws: SharedSiteJoiner.Problem.files(["link", "public/a:b.txt"])) { try await join(site, engine: noFiles) }
        #expect(joined(site) == [])
    }

    @Test("a cancel ends the download, and leaves no site")
    func cancel() async throws {
        let site = try await SharedSiteUpdaterTests.Site(Self.files)
        defer { site.remove() }
        let sites = site.folder.appendingPathComponent("Sites"), steps = Mutex<[SharedSiteJoiner.Step]>([])
        let download = SharedCopyTests.Accident(engine: SharedCopyEngines.live, clone: { directory in
            try PublishCheckoutTests.Fixture.write(String(repeating: "a", count: 700), directory, ".git/objects/pack/tmp_pack_1")
            try await Task.sleep(for: .seconds(3600))  // sleep-is-subject: only the cancel ends it
        })
        let joiner = SharedSiteJoiner(engine: download, pause: .milliseconds(1))
        let join = Task {
            try await joiner.join("https://example.invalid/site.git", name: "Our Club", author: Self.ana, into: sites) { step in
                steps.withLock { $0.append(step) }
            }
        }
        try await waitUntil("the download reports its size") { steps.withLock { $0.contains(.downloading(received: 700)) } }
        join.cancel()
        await #expect(throws: CancellationError.self) { try await join.value }
        #expect(joined(site) == [])
        #expect(steps.withLock { !$0.contains(.checking) })
    }
}
}
