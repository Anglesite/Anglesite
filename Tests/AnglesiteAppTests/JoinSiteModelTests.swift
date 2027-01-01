import AnglesiteSiteModel
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("Join a Site window")
@MainActor
struct JoinSiteModelTests {
    // `nonisolated`: the closures that stand in for GitHub read them from other threads.
    private nonisolated static let club = GitHubSharedSites.Site(
        id: "Club/site", name: "Our Club", owner: "Club", address: "https://github.com/Club/site.git", size: 1_000)
    private nonisolated static let other = GitHubSharedSites.Site(
        id: "club/other", name: "Other", owner: "club", address: "https://github.com/club/other.git", size: nil)
    private nonisolated static let person = GitHubSharedSites.Person(login: "ana", author: .init(name: "Ana", email: "42+ana@users.noreply.github.com"))

    private static func site(_ name: String) -> SiteStore.Site {
        SiteStore.Site(
            id: name, name: name, packageURL: URL(fileURLWithPath: "/tmp/\(name).anglesite"), isValid: true, missingSentinels: [], lastSeen: .distantPast)
    }

    private struct Verifier: GitHubTokenVerifying {
        func verify(token: String) async -> Result<GitHubAccount, GitHubTokenVerifyError> {
            token == "good" ? .success(GitHubAccount(login: "ana", name: nil, avatarURL: nil)) : .failure(.network)
        }
    }

    /// What the window stored and opened.
    private final class Record {
        var token: String?
        var opened: [String] = []
    }

    private func makeModel(
        _ record: Record, sites: [GitHubSharedSites.Site] = [Self.club, Self.other], here: [String: SiteStore.Site] = [:],
        load: (@Sendable (String) async throws -> GitHubSharedSites.Answer)? = nil, join: JoinSiteModel.Join? = nil,
        askForFolder: @escaping @MainActor (URL) -> URL? = { $0 }
    ) -> JoinSiteModel {
        JoinSiteModel(
            folder: FileManager.default.temporaryDirectory, gitHubApp: nil, verifier: Verifier(),
            readToken: { record.token }, storeToken: { record.token = $0 },
            load: load ?? { _ in GitHubSharedSites.Answer(person: Self.person, sites: sites) }, findSitesHere: { here },
            join: join ?? { _, _, folder, onStep in
                await onStep(.downloading(received: 500))
                return AnglesitePackage(url: folder.appendingPathComponent("our-club.anglesite"))
            },
            register: { Self.site($0.url.deletingPathExtension().lastPathComponent) }, askForFolder: askForFolder)
    }

    private func waitForSites(_ model: JoinSiteModel) async throws {
        try await waitUntil("the list of sites") { model.step == .sites }
    }

    @Test("without a sign-in the window asks for one, keeps only a token that GitHub takes, then shows the sites")
    func signIn() async throws {
        let record = Record(), model = makeModel(record)
        model.start()
        try await waitUntil("the sign-in") { model.step == .signIn }
        model.token = "bad"
        await model.submitToken()
        #expect(model.failure != nil && record.token == nil && model.step == .signIn)
        model.token = "good"
        await model.submitToken()
        try await waitForSites(model)
        #expect(record.token == "good" && model.token.isEmpty && model.failure == nil)
        #expect(model.answer?.sites.map(\.name) == ["Our Club", "Other"])
        #expect(model.selection == nil, "with two sites, the person chooses")
    }

    @Test("a sign-in that GitHub refuses comes back to the sign-in, with the reason")
    func expired() async throws {
        let record = Record()
        record.token = "old"
        let model = makeModel(record, load: { _ in throw GitHubSharedSites.Problem.signIn })
        model.start()
        try await waitUntil("the sign-in") { model.step == .signIn }
        #expect(model.failure?.summary == "GitHub doesn't accept the sign-in any more. Sign in again.")
    }

    @Test("a joined site opens, and one that is on this Mac already opens with no download")
    func join() async throws {
        let record = Record()
        record.token = "good"
        let model = makeModel(record, here: ["club/other": Self.site("other-here")])
        model.start()
        try await waitForSites(model)
        model.selection = Self.club.id
        model.joinSelected { record.opened.append($0.name) }
        try await waitUntil("the site opens") { !record.opened.isEmpty }
        model.selection = Self.other.id
        model.joinSelected { record.opened.append($0.name) }
        #expect(record.opened == ["our-club", "other-here"])
        #expect(model.step == .sites)
    }

    @Test("a cancel goes back to the list with no failure, and a failed download says why")
    func cancelAndFailure() async throws {
        let record = Record()
        record.token = "good"
        let stopped = makeModel(record, sites: [Self.club], join: { _, _, _, _ in
            try await Task.sleep(for: .seconds(3600))  // sleep-is-subject: only the cancel ends it
            throw CancellationError()
        })
        stopped.start()
        try await waitForSites(stopped)
        #expect(stopped.selection == Self.club.id, "the only site is chosen")
        stopped.joinSelected { record.opened.append($0.name) }
        #expect(stopped.isJoining)
        stopped.cancelJoin()
        try await waitForSites(stopped)
        #expect(stopped.failure == nil)

        let failed = makeModel(record, sites: [Self.club], join: { _, _, _, _ in throw SharedSiteJoiner.Problem.files(["a:b.txt"]) })
        failed.start()
        try await waitForSites(failed)
        failed.joinSelected { record.opened.append($0.name) }
        try await waitUntil("the failure") { failed.failure != nil }
        #expect(failed.failure?.detail == "a:b.txt")
        #expect(record.opened.isEmpty && failed.step == .sites)
    }

    @Test("the folder that the person chooses is the site's folder, and a cancel keeps the old one")
    func folder() {
        let chosen = URL(fileURLWithPath: "/Volumes/Work/Sites", isDirectory: true)
        let model = makeModel(Record(), askForFolder: { _ in chosen })
        #expect(model.chooseFolder() && model.folder == chosen)
        let cancelled = makeModel(Record(), askForFolder: { _ in nil })
        #expect(!cancelled.chooseFolder() && cancelled.folder == FileManager.default.temporaryDirectory)
    }
}
