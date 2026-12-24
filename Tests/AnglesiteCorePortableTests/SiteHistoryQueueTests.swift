import Foundation
import Synchronization
import Testing
@testable import AnglesiteCore

/// Operations that stage and commit in one site take turns, whichever part of the app starts them
/// (#2679).
@Suite("One site's commits take turns (#2679)")
struct SiteHistoryQueueTests {
    typealias Repo = PublishCheckoutTests.Fixture

    private struct Failure: Error {}

    private final class Turns: Sendable {
        private let state = Mutex<(running: Int, most: Int, done: Int)>((0, 0, 0))
        var most: Int { state.withLock { $0.most } }
        var done: Int { state.withLock { $0.done } }

        func take() async {
            state.withLock { $0.running += 1; $0.most = max($0.most, $0.running) }
            for _ in 0..<20 { await Task.yield() }
            state.withLock { $0.running -= 1; $0.done += 1 }
        }
    }

    @Test("operations in one site never overlap, and one that throws lets the next one run")
    func oneAtATime() async {
        let turns = Turns()
        let site = URL(fileURLWithPath: "/tmp/site-\(UUID().uuidString)", isDirectory: true)
        await withTaskGroup(of: Void.self) { group in
            for number in 0..<20 {
                group.addTask {
                    try? await SiteHistoryQueue.run(in: site) {
                        await turns.take()
                        if number.isMultiple(of: 3) { throw Failure() }
                    }
                }
            }
        }
        #expect(turns.done == 20)
        #expect(turns.most == 1)
    }

    @Test("a site doesn't wait for another site")
    func sitesAreIndependent() async {
        let one = URL(fileURLWithPath: "/tmp/site-\(UUID().uuidString)")
        let two = URL(fileURLWithPath: "/tmp/site-\(UUID().uuidString)")
        let answer = await SiteHistoryQueue.run(in: one) {
            await SiteHistoryQueue.run(in: two) { "both" }
        }
        #expect(answer == "both")
    }

    /// Everything here starts at once. Without turns, a commit can fail on the index lock or, in
    /// process, take in the file another one staged.
    @Test("a new page, a design save, an inbox message and a delete at once each make their own commit")
    func everyCommitter() async throws {
        let repo = try Repo()
        let host = repo.host
        try Repo.git(["config", "user.name", "T"], in: host)
        try Repo.git(["config", "user.email", "t@example.com"], in: host)
        for number in 0..<4 { try Repo.write("old\n", host, "old/\(number).md") }
        try Repo.git(["add", "-A"], in: host)
        try Repo.git(["commit", "-q", "-m", "before"], in: host)
        for number in 0..<4 {
            try Repo.write("page\n", host, "src/pages/[page\(number)].astro")
            try Repo.write("css\n", host, "src/styles/\(number).css")
            try Repo.write("inbox\n", host, "inbox/\(number).json")
        }

        await withTaskGroup(of: Void.self) { group in
            for number in 0..<4 {
                group.addTask {
                    let path = "src/pages/[page\(number)].astro"
                    #expect(await NativeContentOperations.processGitCommit(host, path, path) != nil)
                }
                group.addTask {
                    let path = "src/styles/\(number).css"
                    await SettingsCommitter.commitChanged([path], in: host, message: path).value
                }
                group.addTask {
                    let path = "inbox/\(number).json"
                    #expect(await InboxSubmissionCommitter.processGitCommitBatch(host, [path], path) != nil)
                }
                group.addTask {
                    let path = "old/\(number).md"
                    #expect(await NativeContentOperations.processGitDelete(host, path, path) != nil)
                }
            }
        }

        #expect(try Repo.git(["status", "--porcelain"], in: host) == "")
        // Each commit's message is the one file it is for.
        let log = try Repo.git(["log", "-16", "--format=>%s", "--name-only"], in: host)
        let commits = log.split(separator: ">").map { $0.split(separator: "\n").map(String.init) }
        #expect(commits.count == 16)
        for commit in commits { #expect(commit.count == 2 && commit.first == commit.last, "\(commit)") }
    }
}
