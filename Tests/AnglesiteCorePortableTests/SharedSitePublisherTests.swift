import AnglesiteTestSupport
import Foundation
import Synchronization
import Testing
@testable import AnglesiteCore

extension TeamGitTests {
/// How one person's work goes to the team. The shared copy is a folder here, which refuses a second
/// writer only with the `git` program, so the tests let the teammate publish between two steps.
@Suite("SharedSitePublisher")
struct SharedSitePublisherTests {
    private typealias Site = SharedSiteUpdaterTests.Site
    private static let ana = SharedCopyAuthor(name: "Ana", email: "ana@example.invalid")

    private static func publisher(
        _ site: Site, check: @escaping @Sendable () async -> SourcePublishGate.Outcome = { .passed(warnings: []) }
    ) -> SharedSitePublisher {
        SharedSitePublisher(updater: site.updater, check: check, restoreAppFiles: {})
    }

    private static func newest(_ site: Site, _ arguments: String...) throws -> String {
        try Site.git(arguments + ["main"], site.folder.appendingPathComponent("shared.git"))
    }

    @Test("a publish is one change with the person's name, and then nothing is left to publish")
    func publish() async throws {
        let site = try await Site(["src/pages/events.astro": "1\n", "public/a.jpg": "\0", "src/styles/a.css": "a"])
        defer { site.remove() }
        try site.save("2\n", "src/pages/events.astro")
        try site.save("3\n", "src/pages/events.astro")
        try site.save("\0b", "public/b.jpg")
        try site.write("not saved\n", "src/styles/a.css")
        let publisher = Self.publisher(site)
        #expect(try await publisher.review().items == [.page("Events", .changed), .media(1)])

        let steps = Mutex<[SharedSitePublisher.Step]>([])
        let outcome = try await publisher.publish(message: "New dates", fallbackAuthor: Self.ana, onStep: { step in steps.withLock { $0.append(step) } })
        guard case .sent(let version) = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(steps.withLock { $0 } == [.gettingChanges, .checking, .sending])
        #expect(try Self.newest(site, "log", "-1", "--format=%an: %s") == "Ana: New dates")
        #expect(try Self.newest(site, "rev-list", "--count") == "2")
        #expect(try site.state().version == version.id)
        #expect(try await publisher.review().isEmpty)
        #expect(try await publisher.publish(message: "Again", fallbackAuthor: Self.ana) == .nothingToSend)
        #expect(try await site.update() == SharedSiteUpdater.Update(), "the own publish isn't news")
    }

    @Test("when a teammate publishes during the check, both changes are public, and both were checked")
    func sameMoment() async throws {
        let site = try await Site(["a.md": "a\n", "b.md": "b\n"])
        defer { site.remove() }
        try site.save("mine\n", "a.md")
        let checks = Mutex<[String]>([])
        let publisher = Self.publisher(site) {
            let isFirst = checks.withLock { checks in
                checks.append(site.text("b.md") ?? "")
                return checks.count == 1
            }
            if isFirst { try? site.publish(["b.md": "theirs\n"]) }
            return .passed(warnings: [])
        }
        let outcome = try await publisher.publish(message: "Mine", fallbackAuthor: Self.ana)
        guard case .sent = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(checks.withLock { $0 } == ["b\n", "theirs\n"])
        #expect(try Site.git(["show", "main:a.md"], site.folder.appendingPathComponent("shared.git")) == "mine")
        #expect(try Site.git(["show", "main:b.md"], site.folder.appendingPathComponent("shared.git")) == "theirs")
    }

    @Test("work that is saved during the check isn't sent without a check")
    func savedMeanwhile() async throws {
        let site = try await Site(["a.md": "a\n"])
        defer { site.remove() }
        try site.save("1\n", "a.md")
        let checked = Mutex<[String]>([])
        let publisher = Self.publisher(site) {
            let isFirst = checked.withLock { checked in
                checked.append(site.text("a.md") ?? "")
                return checked.count == 1
            }
            if isFirst { try? site.save("2\n", "a.md") }
            return .passed(warnings: [])
        }
        _ = try await publisher.publish(message: "Mine", fallbackAuthor: Self.ana)
        #expect(checked.withLock { $0 } == ["1\n", "2\n"])
        #expect(try Site.git(["show", "main:a.md"], site.folder.appendingPathComponent("shared.git")) == "2")
    }

    @Test("a question, a finding, a check that can't run, or a newer app stops it, and nothing leaves this computer")
    func stops() async throws {
        var site = try await Site(["a.md": "a\n", ".site-config": "ANGLESITE_VERSION=2.0.0\n"])
        defer { site.remove() }
        let before = try Self.newest(site, "rev-parse")
        try site.save("mine\n", "a.md")
        let finding = PreDeployCheck.ScanFailure(category: .exposedToken, message: "a key")
        #expect(try await Self.publisher(site) { .blocked(failures: [finding], warnings: []) }
            .publish(message: "", fallbackAuthor: Self.ana) == .blocked(failures: [finding], warnings: []))
        #expect(try await Self.publisher(site) { .error(reason: "no") }.publish(message: "", fallbackAuthor: Self.ana) == .notChecked(reason: "no"))
        #if !os(Windows)
        try site.save("x", "what?.md")
        let outcome = try await Self.publisher(site).publish(message: "", fallbackAuthor: Self.ana)
        guard case .blocked(let failures, _) = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(failures.map(\.category) == [.sharedFile] && failures.map(\.file) == ["what?.md"])
        _ = try Site.git(["rm", "-q", "what?.md"], site.source)
        _ = try Site.git(["commit", "-q", "-m", "gone"], site.source)
        #endif
        #expect(try Self.newest(site, "rev-parse") == before)

        try site.publish(["a.md": "theirs\n"])
        #expect(try await Self.publisher(site).publish(message: "", fallbackAuthor: Self.ana) == .questions(["a.md"]))
        site.appVersion = "1.9.0"
        #expect(try await Self.publisher(site).publish(message: "", fallbackAuthor: Self.ana) == .needsNewerApp)
        #expect(try Site.git(["show", "main:a.md"], site.folder.appendingPathComponent("shared.git")) == "theirs")
    }

    @Test("the list before a publish has each page, and one line for what changes the whole site")
    func review() {
        let review = SharedSitePublisher.Review([
            .init(path: "src/pages/events.astro", kind: .deleted), .init(path: "src/content/blog/ride-day.md", kind: .added),
            .init(path: "public/a.jpg", kind: .added), .init(path: "src/content/blog/b.png", kind: .changed),
            .init(path: "src/styles/a.css", kind: .changed), .init(path: "src/components/Menu.astro", kind: .changed),
            .init(path: "package-lock.json", kind: .changed), .init(path: "scripts/a.ts", kind: .changed),
        ])
        #expect(review.items == [.page("Events", .deleted), .page("Ride day", .added), .media(2), .wholeSite, .app])
    }

    @Test("a normal publish of a site with a team is refused, from every place that can start one")
    func normalPublish() async throws {
        let site = try await Site(["a.md": "a\n"])
        defer { site.remove() }
        let result = await DeployCommand().deploy(siteID: "team", siteDirectory: site.source, configDirectory: site.config)
        guard case .failed(let reason, _) = result else {
            Issue.record("\(result)")
            return
        }
        #expect(reason.contains("Several people edit this site"))
    }
}
}
