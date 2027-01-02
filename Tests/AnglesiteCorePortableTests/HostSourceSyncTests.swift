import Testing
import Foundation
@testable import AnglesiteCore
import AnglesiteTestSupport

/// `HostSourceSync` (#2242): edits made outside Anglesite reach the container's working copy.
/// The pure planning is tested directly; the guest scripts run for real against a git clone
/// standing in for `/workspace/site` (its `origin` is the "host" repo, as in the container).
@Suite("HostSourceSync")
struct HostSourceSyncTests {
    // MARK: Pure

    @Test("relevant paths skip .git, generated directories, secret files and anything outside the site")
    func relevantPaths() {
        let root = URL(fileURLWithPath: "/sites/Foo.anglesite/Source")
        let batch = FileChangeBatch(paths: [
            root.appendingPathComponent("src/pages/about.md"),
            root.appendingPathComponent("src/pages/about.md"),
            root.appendingPathComponent(".git/index"),
            root.appendingPathComponent("node_modules/astro/x.js"),
            root.appendingPathComponent("dist/index.html"),
            root.appendingPathComponent(".env"),
            root.appendingPathComponent(".env.production"),
            root.appendingPathComponent(".dev.vars"),
            root.appendingPathComponent("worker/.dev.vars.staging"),
            URL(fileURLWithPath: "/elsewhere/file.txt"),
            root.appendingPathComponent("public/logo.png"),
            root.appendingPathComponent(".environment.md"),
        ], needsFullRescan: false)

        #expect(HostSourceSync.relevantPaths(in: batch, sourceDirectory: root) == [".environment.md", "public/logo.png", "src/pages/about.md"])
        #expect(HostSourceSync.relevantPaths(in: FileChangeBatch(paths: [], needsFullRescan: true), sourceDirectory: root) == nil)
    }

    @Test("parses the probe's NUL-separated output, newlines in names included, and rejects anything else")
    func parseProbe() throws {
        let parsed = try #require(HostSourceSync.parseProbe("ahead 0 behind 2\0abc\tdef\t0\tsrc/a b.md\0-\t-\t1\tline\nbreak.md\0abc\tdef\t2\tbusy.md\0"))
        #expect(parsed.ahead == 0)
        #expect(parsed.behind == 2)
        #expect(parsed.files == [
            .init(path: "src/a b.md", current: "abc", committed: "def", ignored: false),
            .init(path: "line\nbreak.md", current: nil, committed: nil, ignored: true),
            .init(path: "busy.md", current: "abc", committed: "def", isBusy: true),
        ])
        #expect(HostSourceSync.parseProbe("") == nil)
        #expect(HostSourceSync.parseProbe("hello\0") == nil)
        #expect(HostSourceSync.parseProbe("ahead 0\0") == nil)
    }

    @Test("plans a copy only over an untouched guest file")
    func plan() {
        let new = Data("new".utf8)
        let newHash = HostSourceSync.sha256(new)
        func file(_ path: String) -> HostSourceSync.HostFile { .regular(path: path, contents: new, mode: "644") }
        let actions = HostSourceSync.plan(
            host: [
                file("clean.md"), file("synced.md"), file("edited-in-guest.md"), file("same.md"),
                file("created.md"), .missing(path: "removed.md"), file("restored.md"),
                file("busy.md"), file("ignored.log"), .unsafe(path: "link.md"), .other(path: "src"),
            ],
            guest: [
                .init(path: "clean.md", current: "head1", committed: "head1"),
                .init(path: "synced.md", current: "fromLastSync", committed: "head2"),
                .init(path: "edited-in-guest.md", current: "guestEdit", committed: "head3"),
                .init(path: "same.md", current: newHash, committed: "old"),
                .init(path: "created.md", current: nil, committed: nil),
                .init(path: "removed.md", current: "head4", committed: "head4"),
                .init(path: "restored.md", current: nil, committed: "head5"),
                .init(path: "busy.md", current: "head6", committed: "head6", isBusy: true),
                .init(path: "ignored.log", current: nil, committed: nil, ignored: true),
            ],
            lastSynced: ["synced.md": "fromLastSync", "restored.md": HostSourceSync.tombstone])

        #expect(actions == [
            .write(path: "clean.md", sha256: newHash),
            .write(path: "synced.md", sha256: newHash),
            .conflict(path: "edited-in-guest.md"),
            .unchanged(path: "same.md"),
            .write(path: "created.md", sha256: newHash),
            .delete(path: "removed.md"),
            .write(path: "restored.md", sha256: newHash),
            .conflict(path: "busy.md"),
            .ignored(path: "ignored.log"),
            .unsafe(path: "link.md"),
            .unchanged(path: "src"),
        ])
    }

    @Test("host reads never follow a symlink or leave Source/")
    func readHostFileRefusesSymlinks() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("host-read-\(UUID().uuidString)")
        let source = base.appendingPathComponent("Source")
        let secret = base.appendingPathComponent("secret.txt")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("public"), withIntermediateDirectories: true)
        try Data("private key".utf8).write(to: secret)
        try Data("ok".utf8).write(to: source.appendingPathComponent("public/ok.txt"))
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("public/x.txt"), withDestinationURL: secret)
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("escape"), withDestinationURL: base)

        #expect(HostSourceSync.readHostFile("public/x.txt", sourceDirectory: source) == .unsafe(path: "public/x.txt"))
        #expect(HostSourceSync.readHostFile("escape/secret.txt", sourceDirectory: source) == .unsafe(path: "escape/secret.txt"))
        #expect(HostSourceSync.readHostFile("escape/gone.txt", sourceDirectory: source) == .unsafe(path: "escape/gone.txt"))
        #expect(HostSourceSync.readHostFile("public/gone.txt", sourceDirectory: source) == .missing(path: "public/gone.txt"))
        #expect(HostSourceSync.readHostFile("public", sourceDirectory: source) == .other(path: "public"))
        guard case .regular(_, let data, _) = HostSourceSync.readHostFile("public/ok.txt", sourceDirectory: source) else {
            Issue.record("expected a regular file")
            return
        }
        #expect(data == Data("ok".utf8))
    }

    // MARK: Real scripts

    /// A "host" repo and a "guest" clone of it, with `exec` running argv in the guest like
    /// `LocalContainerControl.exec` does.
    struct Fixture {
        let host: URL
        let guest: URL

        init(files: [String: String]) throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("host-sync-\(UUID().uuidString)")
            host = base.appendingPathComponent("Source")
            guest = base.appendingPathComponent("guest")
            try FileManager.default.createDirectory(at: host, withIntermediateDirectories: true)
            for (path, text) in files { try Self.write(text, to: host.appendingPathComponent(path)) }
            try Self.git(["init", "-q", "-b", "main"], in: host)
            try Self.git(["add", "-A"], in: host)
            try Self.git(["commit", "-q", "-m", "init"], in: host)
            try Self.git(["clone", "-q", host.path, guest.path], in: base)
        }

        static func write(_ text: String, to url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        @discardableResult
        static func git(_ args: [String], in dir: URL) throws -> String {
            try run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.com"] + args, in: dir).stdout
        }

        static func run(_ argv: [String], in dir: URL) throws -> ContainerExecResult {
            try TestProgram.run(argv, in: dir, environment: ["GIT_CONFIG_NOSYSTEM": "1"])
        }

        /// Records what the guest has of `path` as the editor does, and gives the commit.
        func recordEdit(_ path: String) throws -> String {
            let script = """
            export GIT_INDEX_FILE="$(git rev-parse --git-dir)/edit-index"
            edits=refs/heads/anglesite/edits
            tip=$(git rev-parse -q --verify $edits || git rev-parse HEAD)
            git read-tree "$tip" && git add -- "$1"
            commit=$(git -c user.name=Test -c user.email=test@example.com commit-tree "$(git write-tree)" -p "$tip" -m edit)
            git update-ref $edits "$commit" && echo "$commit"
            """
            return try Self.run(["sh", "-c", script, "edit", path], in: guest).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func commitOnHost(_ text: String, to path: String) throws {
            try Self.write(text, to: host.appendingPathComponent(path))
            try Self.git(["add", "-A"], in: host)
            try Self.git(["commit", "-q", "--allow-empty", "-m", text], in: host)
        }

        func sync(
            _ paths: [String], lastSynced: [String: String] = [:], lastSaved: String? = nil
        ) async throws -> HostSourceSync.Outcome {
            try await HostSourceSync.run(paths: paths, sourceDirectory: host, lastSynced: lastSynced, lastSaved: lastSaved) { argv in
                try Self.run(argv, in: guest)
            }
        }

        func guestText(_ path: String) -> String? {
            (try? Data(contentsOf: guest.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    @Test("an uncommitted host edit reaches the guest, and a second one does too")
    func carriesEdits() async throws {
        let fixture = try Fixture(files: ["src/pages/about.md": "# About\n"])
        try Fixture.write("# About us\n", to: fixture.host.appendingPathComponent("src/pages/about.md"))

        let first = try await fixture.sync(["src/pages/about.md"])
        #expect(first.written == ["src/pages/about.md"])
        #expect(fixture.guestText("src/pages/about.md") == "# About us\n")

        // The guest file now differs from its HEAD only because of the sync, so it still counts
        // as untouched for the next edit.
        try Fixture.write("# About our shop\n", to: fixture.host.appendingPathComponent("src/pages/about.md"))
        let second = try await fixture.sync(["src/pages/about.md"], lastSynced: first.lastSynced)
        #expect(second.written == ["src/pages/about.md"])
        #expect(fixture.guestText("src/pages/about.md") == "# About our shop\n")

        // Nothing changed: nothing written.
        let third = try await fixture.sync(["src/pages/about.md"], lastSynced: second.lastSynced)
        #expect(third.written.isEmpty)
    }

    @Test("a guest file being edited in the guest is kept")
    func keepsGuestEdits() async throws {
        let fixture = try Fixture(files: ["src/pages/about.md": "# About\n"])
        try Fixture.write("# Guest edit\n", to: fixture.guest.appendingPathComponent("src/pages/about.md"))
        try Fixture.write("# Host edit\n", to: fixture.host.appendingPathComponent("src/pages/about.md"))

        let outcome = try await fixture.sync(["src/pages/about.md"])
        #expect(outcome.conflicts == ["src/pages/about.md"])
        #expect(fixture.guestText("src/pages/about.md") == "# Guest edit\n")
    }

    @Test("new files get their folders, deleted files go, binary and multi-chunk content survives")
    func createsDeletesAndRoundTrips() async throws {
        let fixture = try Fixture(files: ["src/pages/old.md": "old\n"])
        try FileManager.default.removeItem(at: fixture.host.appendingPathComponent("src/pages/old.md"))
        try Fixture.write("# New\n", to: fixture.host.appendingPathComponent("src/pages/deep/new.md"))
        // Larger than one argv chunk once base64-encoded, and not valid UTF-8.
        var bytes = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        bytes.append(contentsOf: [0xff, 0xfe, 0x00])
        try FileManager.default.createDirectory(at: fixture.host.appendingPathComponent("public"), withIntermediateDirectories: true)
        try bytes.write(to: fixture.host.appendingPathComponent("public/photo.jpg"))

        let outcome = try await fixture.sync(["public/photo.jpg", "src/pages/deep/new.md", "src/pages/old.md"])
        #expect(outcome.written == ["public/photo.jpg", "src/pages/deep/new.md"])
        #expect(outcome.deleted == ["src/pages/old.md"])
        #expect(outcome.failed.isEmpty)
        #expect(fixture.guestText("src/pages/deep/new.md") == "# New\n")
        #expect(fixture.guestText("src/pages/old.md") == nil)
        #expect(try Data(contentsOf: fixture.guest.appendingPathComponent("public/photo.jpg")) == bytes)
        // Staged under .git/, never beside the target, and nothing left behind.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.guest.appendingPathComponent("public").path)
        #expect(leftovers == ["photo.jpg"])
        let staging = fixture.guest.appendingPathComponent(".git/anglesite-sync")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []).isEmpty)
        #expect(try Fixture.git(["status", "--porcelain", "--untracked-files=all"], in: fixture.guest)
            .split(separator: "\n").allSatisfy { !$0.contains("anglesite-sync") })
    }

    @Test("nothing is copied while the guest has commits the host doesn't")
    func waitsForUnsavedGuestWork() async throws {
        let fixture = try Fixture(files: ["src/pages/about.md": "# About\n", "src/pages/index.md": "# Home\n"])
        try Fixture.write("# Home, edited in the editor\n", to: fixture.guest.appendingPathComponent("src/pages/index.md"))
        try Fixture.git(["commit", "-q", "-am", "editor edit"], in: fixture.guest)
        try Fixture.write("# About us\n", to: fixture.host.appendingPathComponent("src/pages/about.md"))

        let outcome = try await fixture.sync(["src/pages/about.md"])
        #expect(outcome.skippedUnsavedGuestWork)
        #expect(outcome.written.isEmpty)
        #expect(fixture.guestText("src/pages/about.md") == "# About\n")
    }

    @Test("host commits fast-forward the guest, even over files an earlier sync wrote")
    func catchesUpWithHostCommits() async throws {
        let fixture = try Fixture(files: ["src/pages/about.md": "# About\n", "src/pages/index.md": "# Home\n"])
        // 1. An uncommitted host edit is synced: the guest's about.md now differs from its HEAD.
        try Fixture.write("# About us\n", to: fixture.host.appendingPathComponent("src/pages/about.md"))
        let first = try await fixture.sync(["src/pages/about.md"])
        #expect(first.written == ["src/pages/about.md"])

        // 2. The owner commits it in VS Code, plus a change to index.md, then keeps editing about.md.
        try Fixture.write("# Home, updated\n", to: fixture.host.appendingPathComponent("src/pages/index.md"))
        try Fixture.git(["commit", "-q", "-am", "edits"], in: fixture.host)
        try Fixture.write("# About us, again\n", to: fixture.host.appendingPathComponent("src/pages/about.md"))

        let second = try await fixture.sync(["src/pages/index.md"], lastSynced: first.lastSynced)
        #expect(second.caughtUpWithHostCommits)
        // The guest's HEAD is the host's, so the app's later `git pull --ff-only` has nothing to
        // refuse, and the still-uncommitted host edit to about.md came across too.
        #expect(try Fixture.git(["rev-parse", "HEAD"], in: fixture.guest) == Fixture.git(["rev-parse", "HEAD"], in: fixture.host))
        #expect(fixture.guestText("src/pages/index.md") == "# Home, updated\n")
        #expect(fixture.guestText("src/pages/about.md") == "# About us, again\n")
        #expect(second.written == ["src/pages/about.md"])
    }

    @Test("the catch-up alone does what syncFromHost's git pull --ff-only did, plus restoring sync copies")
    func catchUpReplacesPull() async throws {
        let fixture = try Fixture(files: ["src/pages/about.md": "# About\n"])
        try Fixture.write("# About us\n", to: fixture.host.appendingPathComponent("src/pages/about.md"))
        let synced = try await fixture.sync(["src/pages/about.md"])
        // The app's own content operation commits on the host, then calls syncFromHost.
        try Fixture.git(["commit", "-q", "-am", "native edit"], in: fixture.host)

        let result = try Fixture.run(HostSourceSync.catchUpArgv(lastSynced: synced.lastSynced), in: fixture.guest)
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(HostSourceSync.restoredPaths(fromCatchUp: result.stdout) == ["src/pages/about.md"])
        #expect(try Fixture.git(["rev-parse", "HEAD"], in: fixture.guest) == Fixture.git(["rev-parse", "HEAD"], in: fixture.host))
        #expect(try Fixture.git(["status", "--porcelain"], in: fixture.guest).isEmpty)
    }

    @Test("files the site's .gitignore excludes stay out of the guest")
    func skipsIgnoredFiles() async throws {
        let fixture = try Fixture(files: [".gitignore": "*.log\n", "src/pages/about.md": "# About\n"])
        try Fixture.write("debug output\n", to: fixture.host.appendingPathComponent("debug.log"))

        let outcome = try await fixture.sync(["debug.log"])
        #expect(outcome.ignored == ["debug.log"])
        #expect(fixture.guestText("debug.log") == nil)
    }

    @Test("a copied file keeps the host file's permissions", .enabled(if: HostPlatform.isPOSIX, "needs permission bits"))
    func keepsMode() async throws {
        let fixture = try Fixture(files: ["scripts/build.sh": "echo one\n"])
        let script = fixture.host.appendingPathComponent("scripts/build.sh")
        try Fixture.write("echo two\n", to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let outcome = try await fixture.sync(["scripts/build.sh"])
        #expect(outcome.written == ["scripts/build.sh"])
        let mode = try FileManager.default.attributesOfItem(atPath: fixture.guest.appendingPathComponent("scripts/build.sh").path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o755)
    }

    @Test(
        "a host without permission bits keeps an executable file executable",
        .enabled(if: HostPlatform.isPOSIX, "needs permission bits"), arguments: [0o755, 0o644])
    func keepsGuestExecutable(_ guestMode: Int) throws {
        let fixture = try Fixture(files: ["scripts/build.sh": "echo one\n"])
        let guest = fixture.guest.appendingPathComponent("scripts/build.sh")
        try FileManager.default.setAttributes([.posixPermissions: guestMode], ofItemAtPath: guest.path)

        for argv in HostSourceSync.writeArgvs(path: "scripts/build.sh", contents: Data("echo two\n".utf8), mode: nil) {
            #expect(try Fixture.run(argv, in: fixture.guest).exitCode == 0)
        }
        #expect(fixture.guestText("scripts/build.sh") == "echo two\n")
        let mode = try FileManager.default.attributesOfItem(atPath: guest.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == guestMode)
    }

    @Test("a file deleted and then restored on the host comes back in the guest")
    func deleteThenRestore() async throws {
        let fixture = try Fixture(files: ["src/pages/a.md": "# A\n"])
        let file = fixture.host.appendingPathComponent("src/pages/a.md")
        try FileManager.default.removeItem(at: file)
        let deleted = try await fixture.sync(["src/pages/a.md"])
        #expect(deleted.deleted == ["src/pages/a.md"])
        #expect(fixture.guestText("src/pages/a.md") == nil)

        try Fixture.git(["checkout", "--", "src/pages/a.md"], in: fixture.host)
        let restored = try await fixture.sync(["src/pages/a.md"], lastSynced: deleted.lastSynced)
        #expect(restored.conflicts.isEmpty)
        #expect(restored.written == ["src/pages/a.md"])
        #expect(fixture.guestText("src/pages/a.md") == "# A\n")
    }

    @Test("a fast-forward that fails doesn't leave the preview older than the host, and says why")
    func failedCatchUpRecopies() async throws {
        let fixture = try Fixture(files: ["src/pages/about.md": "# About\n", "src/pages/index.md": "# Home\n"])
        // An uncommitted host edit is synced into the guest.
        try Fixture.write("# About us\n", to: fixture.host.appendingPathComponent("src/pages/about.md"))
        let first = try await fixture.sync(["src/pages/about.md"])
        // The guest has its own uncommitted edit to index.md, and the host commits a change to it,
        // so the fast-forward has to refuse.
        try Fixture.write("# Home, guest\n", to: fixture.guest.appendingPathComponent("src/pages/index.md"))
        try Fixture.write("# Home, host\n", to: fixture.host.appendingPathComponent("src/pages/index.md"))
        try Fixture.git(["commit", "-q", "-m", "host", "--", "src/pages/index.md"], in: fixture.host)

        let second = try await fixture.sync(["src/pages/index.md"], lastSynced: first.lastSynced)
        #expect(second.catchUpFailure != nil)
        #expect(!second.caughtUpWithHostCommits)
        #expect(fixture.guestText("src/pages/about.md") == "# About us\n")
        #expect(second.written.isEmpty)
        #expect(second.conflicts == ["src/pages/index.md"])
        #expect(fixture.guestText("src/pages/index.md") == "# Home, guest\n")
    }

    @Test("the preview takes the host's commit of the editor's work, and writes none of its files again")
    func catchesUpWithEditorWork() async throws {
        let fixture = try Fixture(files: ["src/pages/about.md": "# About\n"])
        let picture = "public/images/a picture.png"
        try Fixture.write("picture", to: fixture.host.appendingPathComponent(picture))
        let first = try await fixture.sync([picture])
        #expect(first.written == [picture])
        // The editor puts it on the page in the guest, and the host gets that as a commit.
        for side in [fixture.guest, fixture.host] {
            try Fixture.write("# About\n\n![](/images/a%20picture.png)\n", to: side.appendingPathComponent("src/pages/about.md"))
        }
        try Fixture.git(["add", "-A"], in: fixture.host)
        try Fixture.git(["commit", "-q", "-m", "edit"], in: fixture.host)
        let long = Date(timeIntervalSince1970: 1_000_000_000)
        let files = ["src/pages/about.md", picture].map { fixture.guest.appendingPathComponent($0) }
        for file in files { try FileManager.default.setAttributes([.modificationDate: long], ofItemAtPath: file.path) }

        let result = try Fixture.run(HostSourceSync.catchUpArgv(lastSynced: first.lastSynced), in: fixture.guest)
        #expect(result.exitCode == 0, "\(result.stderr)")
        try expectSameHead(fixture)
        for file in files {
            #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date == long)
        }
    }

    @Test("a change of a page that the editor changed before reaches the preview")
    func carriesChangesOfEditedPages() async throws {
        let page = "src/pages/about.md"
        let fixture = try Fixture(files: [page: "# About\n"])
        func edit(_ text: String) throws -> String {
            try Fixture.write(text, to: fixture.guest.appendingPathComponent(page))
            let edit = try fixture.recordEdit(page)
            try fixture.commitOnHost(text, to: page)
            return edit
        }
        // Undo writes the page on the host before the preview has seen the commit of the edit.
        var saved = try edit("# About us\n")
        try fixture.commitOnHost("# About\n", to: page)
        let undone = try await fixture.sync([page], lastSaved: saved)
        #expect(undone.conflicts.isEmpty && undone.catchUpFailure == nil)
        #expect(fixture.guestText(page) == "# About\n")
        try expectSameHead(fixture)

        // And after it has. The host's version can be one that the editor had before.
        _ = try edit("# About me\n")
        saved = try edit("# About you\n")
        var last = try await fixture.sync([page], lastSynced: undone.lastSynced, lastSaved: saved)
        #expect(last.caughtUpWithHostCommits && last.written.isEmpty)
        for text in ["# About me\n", "# About\n", "# About me\n", "# About you\n", "# About a teammate\n"] {
            try fixture.commitOnHost(text, to: page)
            last = try await fixture.sync([page], lastSynced: last.lastSynced, lastSaved: saved)
            #expect(fixture.guestText(page) == text)
            try expectSameHead(fixture)
        }
    }

    @Test("a quick Undo in the editor stays, also when the host had that version before")
    func keepsQuickUndo() async throws {
        let page = "src/pages/about.md"
        let fixture = try Fixture(files: [page: "# About\n", "src/pages/index.md": "# Home\n"])
        func write(_ text: String) throws { try Fixture.write(text, to: fixture.guest.appendingPathComponent(page)) }
        try write("# About us\n")
        let first = try fixture.recordEdit(page)
        try fixture.commitOnHost("# About us\n", to: page)
        let caughtUp = try await fixture.sync([page], lastSaved: first)
        #expect(caughtUp.caughtUpWithHostCommits)

        try write("# About you\n")
        let second = try fixture.recordEdit(page)
        try fixture.commitOnHost("# About you\n", to: page)
        // The guest has the version of its HEAD again, and no edit has recorded that yet.
        try write("# About us\n")
        let early = try await fixture.sync([page], lastSaved: second)
        #expect(early.conflicts == [page] && !early.caughtUpWithHostCommits)
        #expect(fixture.guestText(page) == "# About us\n")

        // It is recorded now, and the host doesn't have it yet.
        let third = try fixture.recordEdit(page)
        let later = try await fixture.sync([page], lastSaved: second)
        #expect(later.conflicts == [page])
        #expect(fixture.guestText(page) == "# About us\n")

        try fixture.commitOnHost("# About us\n", to: page)
        let last = try await fixture.sync([page], lastSaved: third)
        #expect(last.caughtUpWithHostCommits && last.conflicts.isEmpty)
        #expect(fixture.guestText(page) == "# About us\n")
        try expectSameHead(fixture)
    }

    @Test("a page that the editor made goes when the host deletes it")
    func deletesEditorPages() async throws {
        let page = "src/pages/team.md"
        let fixture = try Fixture(files: ["src/pages/about.md": "# About\n"])
        for side in [fixture.guest, fixture.host] { try Fixture.write("# Team\n", to: side.appendingPathComponent(page)) }
        try Fixture.git(["add", "-A"], in: fixture.host)
        try Fixture.git(["commit", "-q", "-m", "new"], in: fixture.host)
        try Fixture.git(["rm", "-q", page], in: fixture.host)
        try Fixture.git(["commit", "-q", "-m", "delete"], in: fixture.host)
        _ = try await fixture.sync([page])
        #expect(fixture.guestText(page) == nil)
        try expectSameHead(fixture)
    }

    private func expectSameHead(_ fixture: Fixture) throws {
        #expect(try Fixture.git(["rev-parse", "HEAD"], in: fixture.guest) == Fixture.git(["rev-parse", "HEAD"], in: fixture.host))
        #expect(try Fixture.git(["status", "--porcelain"], in: fixture.guest).isEmpty)
    }

    @Test("a restore that git can't do fails the catch-up instead of deleting the file")
    func checkoutFailureDoesNotDelete() async throws {
        let fixture = try Fixture(files: ["src/pages/about.md": "# About\n"])
        try Fixture.write("# About us\n", to: fixture.host.appendingPathComponent("src/pages/about.md"))
        let first = try await fixture.sync(["src/pages/about.md"])
        try Fixture.write("x\n", to: fixture.host.appendingPathComponent("other.md"))
        try Fixture.git(["add", "other.md"], in: fixture.host)
        try Fixture.git(["commit", "-q", "-m", "other"], in: fixture.host)
        // Someone else (the sidecar, say) is mid-commit in the guest.
        try Data().write(to: fixture.guest.appendingPathComponent(".git/index.lock"))

        let result = try Fixture.run(HostSourceSync.catchUpArgv(lastSynced: first.lastSynced), in: fixture.guest)
        #expect(result.exitCode != 0)
        #expect(HostSourceSync.restoredPaths(fromCatchUp: result.stdout).isEmpty)
        #expect(fixture.guestText("src/pages/about.md") == "# About us\n")
    }

    @Test("a path with spaces and shell characters is carried literally")
    func awkwardPath() async throws {
        let path = "src/pages/it's a $test.md"
        let fixture = try Fixture(files: [path: "one\n"])
        try Fixture.write("two\n", to: fixture.host.appendingPathComponent(path))

        let outcome = try await fixture.sync([path])
        #expect(outcome.written == [path])
        #expect(fixture.guestText(path) == "two\n")
    }
}
