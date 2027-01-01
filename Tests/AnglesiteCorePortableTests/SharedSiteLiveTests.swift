import AnglesiteTestSupport
import Foundation
import Synchronization
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnglesiteCore

extension TeamGitTests {
/// Whether a person's publish is on the public site.
@Suite("SharedSiteLive")
struct SharedSiteLiveTests {
    private static let version = SharedCopyVersion(String(repeating: "a", count: 40))!
    private static let repository = RemoteRepo(url: URL(string: "https://github.com/club/site")!, owner: "club", name: "site")

    private static func run(_ conclusion: String?, status: String = "completed", app: String = "cloudflare-workers-and-pages", url: String = "https://dash.cloudflare.com/x") -> String {
        #"{"status":"\#(status)","conclusion":\#(conclusion.map { "\"\($0)\"" } ?? "null"),"details_url":"\#(url)","app":{"slug":"\#(app)"}}"#
    }

    private func result(_ runs: String..., status: Int = 200) async throws -> SharedSiteBuilds.Result {
        let transport = FakeTransport(status: status, body: #"{"check_runs":[\#(runs.joined(separator: ","))]}"#)
        let result = try await SharedSiteBuilds(repository: Self.repository, token: { "secret" }, transport: transport.transport).result(of: Self.version)
        #expect(await transport.requestedURLs.map(\.absoluteString) == [
            "https://api.github.com/repos/club/site/commits/\(Self.version.id)/check-runs?per_page=100",
        ])
        return result
    }

    @Test("only Cloudflare's checks count, and each of them")
    func results() async throws {
        let report = URL(string: "https://dash.cloudflare.com/x")
        #expect(try await result() == .none)
        #expect(try await result(Self.run("failure", app: "github-actions")) == .none)
        #expect(try await result(Self.run("success")) == .built)
        #expect(try await result(Self.run("success"), Self.run(nil, status: "in_progress")) == .building)
        #expect(try await result(Self.run("success"), Self.run("failure")) == .failed(report: report))
        #expect(try await result(Self.run("cancelled"), Self.run("skipped")) == .none)
        #expect(try await result(Self.run("failure", url: "https://cloudflare.com.example/x")) == .failed(report: nil))
    }

    @Test("a sign-in without the right to read checks isn't the same as no connection")
    func refusals() async {
        for status in [401, 403, 404] {
            await #expect(throws: SharedSiteBuilds.NotAllowed.self) { try await result(status: status) }
        }
        await #expect(throws: URLError.self) { try await result(status: 500) }
    }

    /// A site with a publish of this person, and then one of a teammate.
    private struct Published {
        let site: SharedSiteUpdaterTests.Site
        let own: SharedCopyVersion
        let later: SharedCopyVersion
    }

    private static func published() async throws -> Published {
        let site = try await SharedSiteUpdaterTests.Site(["a.md": "a\n", "b.md": "b\n"])
        try site.save("mine\n", "a.md")
        let publisher = SharedSitePublisher(updater: site.updater, check: { .passed(warnings: []) }, restoreAppFiles: {})
        guard case .sent(let own) = try await publisher.publish(message: "Mine", fallbackAuthor: .init(name: "Ana", email: "")) else {
            throw CancellationError()
        }
        #expect(try site.state().sent == own.id)
        _ = try SharedSiteUpdaterTests.Site.git(["pull", "-q", "origin", "main"], site.teammate)
        try site.publish(["b.md": "theirs\n"])
        _ = try await site.update()
        return Published(site: site, own: own, later: try #require(try await site.copy.newestHere()))
    }

    /// The states that show, for the answers of each look. The last answer stays.
    private static func states(
        _ published: Published, _ looks: [(own: SharedSiteBuilds.Result, later: SharedSiteBuilds.Result)], stopAfter: Int = 100
    ) async -> [SharedSiteLiveState] {
        let states = Mutex<[SharedSiteLiveState]>([]), look = Mutex(0)
        await SharedSiteLiveWatch(
            copy: published.site.copy, configDirectory: published.site.config,
            result: { version in
                let now = looks[min(look.withLock { $0 }, looks.count - 1)]
                return version == published.own ? now.own : now.later
            },
            sleep: { _ in
                let count = look.withLock { $0 += 1; return $0 }
                if count >= stopAfter { throw CancellationError() }
            }
        ).run { state in states.withLock { $0.append(state) } }
        return states.withLock { $0 }
    }

    @Test("it follows a publish until visitors see it, and then there is nothing to follow")
    func live() async throws {
        let published = try await Self.published()
        defer { published.site.remove() }
        #expect(await Self.states(published, [(.none, .none), (.building, .none), (.built, .building)]) == [.building, .live])
        #expect(try published.site.state().sent == nil)
        #expect(await Self.states(published, [(.built, .built)]).isEmpty)
    }

    @Test("a later version that is live has this person's change in it too")
    func skipped() async throws {
        let published = try await Self.published()
        defer { published.site.remove() }
        #expect(await Self.states(published, [(.none, .building), (.none, .built)]) == [.building, .live])
    }

    @Test("a failed build says so, and shows when a later one repairs it")
    func failed() async throws {
        let published = try await Self.published()
        defer { published.site.remove() }
        let report = URL(string: "https://dash.cloudflare.com/x")
        #expect(await Self.states(published, [(.failed(report: report), .none), (.failed(report: report), .building), (.failed(report: report), .built)])
            == [.failed(report: report), .building, .live])
    }

    @Test("when Cloudflare says nothing for a long time, or GitHub doesn't let the person read it, it says that it doesn't know")
    func unknown() async throws {
        let published = try await Self.published()
        defer { published.site.remove() }
        let states = await Self.states(published, [(.none, .none)])
        #expect(states.count == 2 && states.first == .building)
        guard case .unknown = states.last else {
            Issue.record("\(states)")
            return
        }
        #expect(try published.site.state().sent == published.own.id, "the next start looks again")

        let refused = Mutex<[SharedSiteLiveState]>([])
        await SharedSiteLiveWatch(
            copy: published.site.copy, configDirectory: published.site.config, result: { _ in throw SharedSiteBuilds.NotAllowed() }
        ).run { state in refused.withLock { $0.append(state) } }
        #expect(refused.withLock { $0.count } == 1)
    }
}
}
