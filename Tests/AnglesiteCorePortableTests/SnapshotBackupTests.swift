import Foundation
import Testing
@testable import AnglesiteCore

/// The real git work of a snapshot backup (#2350), against a bare remote beside the site.
@Suite("SnapshotBackup (#2350)", .serialized, .timeLimit(.minutes(10)), .enabled(if: FileManager.default.isExecutableFile(atPath: HostTool.git)))
struct SnapshotBackupTests {
    private let live = SnapshotBackup.live

    /// A site whose unpushed history adds `.env` and then stops tracking it.
    private func siteWithEnvInHistory() throws -> Repo {
        let repo = try Repo()
        try repo.write(".env", "API_KEY=value\n")
        try repo.commitAll("add settings")
        try repo.git("rm", "--cached", "--quiet", ".env")
        try repo.write(".gitignore", ".env\n")
        try repo.git("add", ".gitignore")
        try repo.git("commit", "--quiet", "-m", "keep settings out")
        try Repo.run(repo.root, HostTool.git, ["init", "--quiet", "--bare", repo.bare.path])
        try repo.git("remote", "add", "origin", repo.bare.path)
        return repo
    }

    @Test("the trailer marks a snapshot message")
    func trailer() {
        let text = SnapshotBackup.message(subject: "Backup 2026-12-08T00:00:00Z", localSHA: "abc")
        #expect(text == "Backup 2026-12-08T00:00:00Z\n\nAnglesite-Snapshot: abc\n")
        #expect(SnapshotBackup.isSnapshotMessage(text))
        #expect(!SnapshotBackup.isSnapshotMessage("Backup 2026-12-08T00:00:00Z"))
    }

    @Test("a first snapshot sends one commit with the current files and no history")
    func firstSnapshot() async throws {
        let repo = try siteWithEnvInHistory()
        defer { repo.remove() }
        let head = try repo.git("rev-parse", "HEAD")
        #expect(await live.detect(repo.url, "draft", false) == false)

        #expect(await live.prepare(repo.url, "draft", "test") == .ready)
        guard case .pushed(let sha) = await live.push(repo.url, "draft", "Backup now", "test") else {
            Issue.record("expected a push"); return
        }

        #expect(try repo.bareGit("rev-parse", "draft") == sha)
        #expect(try repo.bareGit("rev-list", "--count", "draft") == "1")
        #expect(try repo.bareGit("log", "draft", "--format=", "--name-only").split(separator: "\n").contains(".env") == false)
        #expect(try repo.bareGit("rev-parse", "draft^{tree}") == repo.git("rev-parse", "HEAD^{tree}"))
        #expect(try repo.bareGit("log", "-1", "--format=%B", "draft").contains("Anglesite-Snapshot: \(head)"))
        #expect(try repo.git("rev-parse", "HEAD") == head, "local history never moves")
        #expect(try repo.git("rev-parse", "refs/remotes/origin/draft") == sha)
        #expect(await live.detect(repo.url, "draft", false))
        #expect(await EnvFileHistory.live(repo.url) == .found([".env"]), "local history still has it; snapshot mode skips that check")
    }

    @Test("the same files again send nothing; new files stack on the last snapshot")
    func laterSnapshots() async throws {
        let repo = try siteWithEnvInHistory()
        defer { repo.remove() }
        guard case .pushed(let first) = await live.push(repo.url, "draft", "Backup 1", "test") else {
            Issue.record("expected a push"); return
        }
        #expect(await live.prepare(repo.url, "draft", "test") == .unchanged)

        try repo.write("about.md", "about\n")
        try repo.commitAll("about page")
        #expect(await live.prepare(repo.url, "draft", "test") == .ready)
        guard case .pushed(let second) = await live.push(repo.url, "draft", "Backup 2", "test") else {
            Issue.record("expected a push"); return
        }
        #expect(try repo.bareGit("rev-parse", "\(second)^") == first)
        #expect(try repo.bareGit("rev-list", "--count", "draft") == "2")
    }

    @Test("a snapshot builds on a branch that was backed up normally before")
    func onTopOfNormalHistory() async throws {
        let repo = try Repo()
        defer { repo.remove() }
        try repo.commitAll("first")
        try repo.pushToBareRemote()
        let pushed = try repo.git("rev-parse", "HEAD")
        try repo.write(".env", "API_KEY=value\n")
        try repo.commitAll("add settings")
        try repo.git("rm", "--cached", "--quiet", ".env")
        try repo.git("commit", "--quiet", "-m", "keep settings out")

        guard case .pushed(let sha) = await live.push(repo.url, "draft", "Backup", "test") else {
            Issue.record("expected a push"); return
        }
        #expect(try repo.bareGit("rev-parse", "\(sha)^") == pushed)
        #expect(try repo.bareGit("log", "draft", "--format=", "--name-only").split(separator: "\n").contains(".env") == false)
    }

    @Test("a snapshot never replaces work pushed from somewhere else (#2350 review)")
    func refusesToOverwriteOutsideWork() async throws {
        let repo = try siteWithEnvInHistory()
        defer { repo.remove() }
        guard case .pushed = await live.push(repo.url, "draft", "Backup", "test") else {
            Issue.record("expected a push"); return
        }
        // Someone pushes an ordinary commit on top of the snapshot from another clone.
        let other = repo.root.appendingPathComponent("other")
        try Repo.run(repo.root, HostTool.git, ["clone", "--quiet", "-b", "draft", repo.bare.path, other.path])
        try "elsewhere\n".write(to: other.appendingPathComponent("elsewhere.md"), atomically: true, encoding: .utf8)
        for args in [["add", "-A"], ["-c", "user.name=O", "-c", "user.email=o@example.invalid", "commit", "--quiet", "-m", "outside"],
                     ["push", "--quiet", "origin", "draft"]] {
            try Repo.run(other, HostTool.git, args)
        }
        let outside = try repo.bareGit("rev-parse", "draft")

        try repo.write("about.md", "about\n")
        try repo.commitAll("about page")
        #expect(await live.prepare(repo.url, "draft", "test") == .failed(reason: SnapshotBackup.divergedReason))
        #expect(try repo.bareGit("rev-parse", "draft") == outside)
    }

    @Test("the trailer names the local commit a snapshot was made from")
    func snapshotSource() {
        let sha = String(repeating: "a", count: 40)
        #expect(SnapshotBackup.snapshotSource(SnapshotBackup.message(subject: "Backup", localSHA: sha)) == sha)
        #expect(SnapshotBackup.snapshotSource("Backup\n\nAnglesite-Snapshot: not-a-sha\n") == nil)
        #expect(SnapshotBackup.snapshotSource("Backup") == nil)
    }

    @Test("another Mac's snapshot is found after a fetch")
    func detectAfterFetch() async throws {
        let repo = try siteWithEnvInHistory()
        defer { repo.remove() }
        guard case .pushed = await live.push(repo.url, "draft", "Backup", "test") else {
            Issue.record("expected a push"); return
        }
        // This Mac's view goes stale, as on a Mac that never saw the snapshot.
        try repo.git("update-ref", "-d", "refs/remotes/origin/draft")
        #expect(await live.detect(repo.url, "draft", false) == false)
        #expect(await live.detect(repo.url, "draft", true))
    }
}

extension Repo {
    var bare: URL { root.appendingPathComponent("origin.git") }

    @discardableResult
    func bareGit(_ args: String...) throws -> String {
        try Self.run(root, HostTool.git, ["--git-dir", bare.path] + args)
    }
}
