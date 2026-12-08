import Testing
import Foundation
@testable import AnglesiteCore

extension SnapshotBackup.Operations {
    /// Inert steps for tests that aren't about snapshots: never a snapshot branch, and a loud
    /// failure if a snapshot is ever attempted.
    static let unused = SnapshotBackup.Operations(
        detect: { _, _, _ in false },
        prepare: { _, _, _ in .failed(reason: "unexpected snapshot prepare") },
        push: { _, _, _, _ in .failed(reason: "unexpected snapshot push") })
}

/// #2350 (owner decision 2026-12-08, "Snapshot backups"): when unpushed history holds an
/// environment file, the owner can back up the current files only. These tests drive
/// `BackupCommand`'s orchestration through fakes; `SnapshotBackupTests` covers the real git work.
@Suite("BackupCommand snapshot backups (#2350)")
struct BackupCommandSnapshotTests {
    private let site = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)

    /// Records every call to the fake steps.
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func add(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return values }
        func count(_ prefix: String) -> Int { all.filter { $0.hasPrefix(prefix) }.count }
    }

    private func snapshots(
        _ calls: Calls, isSnapshot: @escaping @Sendable (Bool) -> Bool = { _ in false },
        prepared: SnapshotBackup.Prepared = .ready, pushed: SnapshotBackup.Pushed = .pushed(sha: "snap123")
    ) -> SnapshotBackup.Operations {
        SnapshotBackup.Operations(
            detect: { _, branch, fetch in calls.add("detect:\(branch):\(fetch)"); return isSnapshot(fetch) },
            prepare: { _, branch, _ in calls.add("prepare:\(branch)"); return prepared },
            push: { _, branch, subject, _ in calls.add("push:\(branch):\(subject)"); return pushed })
    }

    /// A gate whose history check finds `.env` and whose scan passes; both count their runs.
    private func gate(_ calls: Calls) -> SourcePublishGate {
        SourcePublishGate(
            templateDirectory: { nil },
            runtime: { _ in .init(scriptsCopy: nil, scan: { _ in calls.add("scan"); return .passed(warnings: []) }) },
            logCenter: LogCenter(), gitCommitBatch: { _, _, _ in nil },
            history: { _ in calls.add("history"); return [".env"] })
    }

    private func runner(clean: Bool) -> BackupCommand.GitRunner {
        { _, args in
            switch args.first {
            case "status": return .init(stdout: clean ? "" : " M index.md\n", stderr: "", exitCode: 0)
            case "remote": return .init(stdout: "https://github.com/owner/site.git\n", stderr: "", exitCode: 0)
            case "rev-list": return .init(stdout: "1\n", stderr: "", exitCode: 0)
            case "rev-parse":
                return .init(stdout: args.contains("--abbrev-ref") ? "draft\n" : "local456\n", stderr: "", exitCode: 0)
            default: return .init(stdout: "", stderr: "unmocked", exitCode: 1)
            }
        }
    }

    private func command(
        _ calls: Calls, clean: Bool, pushExit: Int32 = 0, snapshots: SnapshotBackup.Operations
    ) -> BackupCommand {
        BackupCommand(
            runner: runner(clean: clean),
            streamer: { _, args, _ in
                calls.add("git:\(args.first ?? "")")
                return args.first == "push" ? (pushExit, pushExit == 0 ? "" : "! [rejected] draft -> draft (fetch first)") : (0, "")
            },
            clock: { Date(timeIntervalSince1970: 1_780_000_000) },
            gate: gate(calls), snapshots: snapshots)
    }

    @Test("a normal backup is blocked by an environment file in history")
    func normalBackupIsBlocked() async {
        let calls = Calls()
        let result = await command(calls, clean: true, snapshots: snapshots(calls)).backup(siteID: "s", siteDirectory: site)
        guard case .blocked(let failures, _) = result else { Issue.record("expected .blocked, got \(result)"); return }
        #expect(failures.map(\.category) == [.envFileInHistory])
        #expect(failures.first?.fix == .snapshotBackup)
        #expect(calls.count("git:push") == 0)
    }

    @Test("a snapshot backup skips the history check and sends the current files only")
    func snapshotOnCleanTree() async {
        let calls = Calls()
        let result = await command(calls, clean: true, snapshots: snapshots(calls))
            .backup(siteID: "s", siteDirectory: site, snapshot: true)
        #expect(result == .succeeded(commitSHA: "snap123", branch: "draft", remote: "https://github.com/owner/site.git"))
        #expect(calls.all == ["prepare:draft", "scan", "push:draft:Backup 2026-05-28T20:26:40Z"])
    }

    @Test("a snapshot backup of changed files saves them locally first, then sends a snapshot")
    func snapshotOnDirtyTree() async {
        let calls = Calls()
        let result = await command(calls, clean: false, snapshots: snapshots(calls))
            .backup(siteID: "s", siteDirectory: site, snapshot: true)
        #expect(result == .succeeded(commitSHA: "snap123", branch: "draft", remote: "https://github.com/owner/site.git"))
        #expect(calls.all.filter { $0.hasPrefix("git:") } == ["git:add", "git:commit"], "the branch itself is never pushed")
        #expect(calls.count("push:draft") == 1)
        #expect(calls.count("history") == 0)
    }

    @Test("nothing to send: no scan, no push")
    func snapshotUnchanged() async {
        let calls = Calls()
        let result = await command(calls, clean: true, snapshots: snapshots(calls, prepared: .unchanged))
            .backup(siteID: "s", siteDirectory: site, snapshot: true)
        #expect(result == .noChanges)
        #expect(calls.all == ["prepare:draft"])
    }

    @Test("a branch whose backup copy is a snapshot stays in snapshot mode, without a fetch")
    func snapshotModePersists() async {
        let calls = Calls()
        let result = await command(calls, clean: true, snapshots: snapshots(calls, isSnapshot: { !$0 }))
            .backup(siteID: "s", siteDirectory: site)
        #expect(result == .succeeded(commitSHA: "snap123", branch: "draft", remote: "https://github.com/owner/site.git"))
        #expect(calls.all.first == "detect:draft:false")
        #expect(calls.count("history") == 0)
        #expect(calls.count("git:push") == 0)
    }

    @Test("a rejected push switches to a snapshot when another Mac already did, and gates once")
    func rejectedPushFallsBackToSnapshot() async {
        let calls = Calls()
        // History is clean on this Mac, so the normal gate passes; the remote moved on.
        let cmd = BackupCommand(
            runner: runner(clean: true),
            streamer: { _, args, _ in calls.add("git:\(args.first ?? "")"); return args.first == "push" ? (1, "rejected") : (0, "") },
            clock: { Date(timeIntervalSince1970: 1_780_000_000) },
            gate: SourcePublishGate(
                templateDirectory: { nil },
                runtime: { _ in .init(scriptsCopy: nil, scan: { _ in calls.add("scan"); return .passed(warnings: []) }) },
                logCenter: LogCenter(), gitCommitBatch: { _, _, _ in nil }, history: { _ in [] }),
            snapshots: snapshots(calls, isSnapshot: { $0 }))
        let result = await cmd.backup(siteID: "s", siteDirectory: site)
        #expect(result == .succeeded(commitSHA: "snap123", branch: "draft", remote: "https://github.com/owner/site.git"))
        #expect(calls.all == [
            "detect:draft:false", "scan", "git:push", "detect:draft:true", "prepare:draft", "push:draft:Backup 2026-05-28T20:26:40Z",
        ])
    }

    @Test("a rejected push on a normal branch keeps its own failure")
    func rejectedPushStaysFailed() async {
        let calls = Calls()
        let cmd = BackupCommand(
            runner: runner(clean: true),
            streamer: { _, args, _ in args.first == "push" ? (1, "rejected") : (0, "") },
            gate: .passing, snapshots: snapshots(calls))
        guard case .failed(let reason, let exit) = await cmd.backup(siteID: "s", siteDirectory: site) else {
            Issue.record("expected .failed"); return
        }
        #expect(reason.contains("rejected"))
        #expect(exit == 1)
        #expect(calls.all == ["detect:draft:false", "detect:draft:true"])
    }

    @Test("a snapshot that can't reach the backup copy fails with the reason")
    func snapshotPrepareFails() async {
        let calls = Calls()
        let result = await command(calls, clean: true, snapshots: snapshots(calls, prepared: .failed(reason: "offline")))
            .backup(siteID: "s", siteDirectory: site, snapshot: true)
        #expect(result == .failed(reason: "offline", exitCode: nil))
    }
}
