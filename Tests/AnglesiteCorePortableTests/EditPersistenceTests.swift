import Foundation
import Testing
@testable import AnglesiteCore

#if canImport(Darwin)
private typealias Persistence = InProcessEditPersistence
#else
private typealias Persistence = GitEditPersistence
#endif

/// The container edit-sync import path: a commit made by the MCP sidecar inside the container is
/// handed back to the host and replayed onto the canonical `Source/` repository.
///
/// The fixture exports a **real thin git bundle** — `git bundle create … refs/heads/anglesite-persist
/// ^parent`, byte-for-byte what `LocalContainerSiteRuntime.persistEdit`'s guest script produces.
/// These tests originally had to substitute a repository directory, because libgit2 has no bundle
/// support and `Repository.clone(from:)` rejected every bundle; #988 closed that with
/// `Repository.unbundle(at:)` in the fork, so they now exercise the real artifact end to end.
struct EditPersistenceTests {
    @Test("importBundle commits the overlay edit with the app identity when none is configured")
    func importsWithAppFallbackIdentity() async throws {
        // #969: under App Sandbox `HOME` is redirected into the app's container, so libgit2 can't
        // read the user's ~/.gitconfig and `defaultSignature()` fails unless the site repo carries
        // a *repo-local* identity — which a stock machine's doesn't. Worse than a clean refusal:
        // the failure lands after the guest tree has already been written into the worktree, so
        // the edit is left uncommitted and every later import trips the "canonical Source
        // repository has uncommitted changes" guard on the way in.
        //
        // An empty repo-local user.name/user.email is the deterministic way to reproduce a
        // `defaultSignature()` failure on a dev/CI machine that has a real ambient global identity
        // (the same trigger `NativeContentOperationsTests` uses — a merely *absent* local identity
        // would silently fall through to it, and libgit2's config-search-path cache is
        // process-global, so mutating HOME mid-test can't truncate the chain the way the sandbox
        // does).
        let fixture = try await EditSyncFixture.make(hostIdentity: .none)
        defer { fixture.cleanUp() }

        try await Persistence.importBundle(
            fixture.bundle, commit: fixture.guestCommit, into: fixture.host)

        #expect(try String(contentsOf: fixture.host.appendingPathComponent("p.astro"), encoding: .utf8) == "two\n")
        #expect(try await fixture.hostAuthor() == "Anglesite <noreply@anglesite.app>")
        #expect(try await fixture.hostSubject() == "overlay edit")
        // Replayed, not fast-forwarded: the host records its own commit over the guest's tree.
        #expect(try await fixture.hostHead() != fixture.guestCommit)
        // The commit really landed — a signature failure would leave the replayed tree uncommitted.
        #expect(try await fixture.hostStatus() == "")
    }

    @Test("importBundle prefers the repository's configured identity over the app fallback")
    func importsWithConfiguredIdentity() async throws {
        let fixture = try await EditSyncFixture.make(hostIdentity: .configured)
        defer { fixture.cleanUp() }

        try await Persistence.importBundle(
            fixture.bundle, commit: fixture.guestCommit, into: fixture.host)

        #expect(try await fixture.hostAuthor() == "host <host@t.io>")
    }

    @Test("importBundle replays the edit over an unrelated newer host commit (#2251)")
    func replaysOverUnrelatedHostCommit() async throws {
        // Was refused outright before #2251: any commit landing on the host after hydration
        // blocked every editor save. A commit that doesn't touch the edited file is now safe to
        // replay on top of, the way a conflict-free cherry-pick is.
        let fixture = try await EditSyncFixture.make(hostIdentity: .configured)
        defer { fixture.cleanUp() }
        try await fixture.commitOnHost(file: "native.astro", contents: "native edit\n")
        let nativeHead = try await fixture.hostHead()

        try await Persistence.importBundle(fixture.bundle, commit: fixture.guestCommit, into: fixture.host)

        #expect(try String(contentsOf: fixture.host.appendingPathComponent("p.astro"), encoding: .utf8) == "two\n")
        #expect(try String(contentsOf: fixture.host.appendingPathComponent("native.astro"), encoding: .utf8) == "native edit\n")
        #expect(try await fixture.hostParent() == nativeHead)
        #expect(try await fixture.hostStatus() == "")
    }

    @Test("importBundle refuses an edit whose file changed in a newer host commit, untouched (#2251)")
    func refusesOverlappingHostCommit() async throws {
        let fixture = try await EditSyncFixture.make(hostIdentity: .configured)
        defer { fixture.cleanUp() }
        try await fixture.commitOnHost(file: "p.astro", contents: "native edit\n")
        let divergedHead = try await fixture.hostHead()

        await #expect(throws: SiteRuntimePersistenceError.setAside(paths: ["p.astro"], reason: .newerChanges)) {
            try await Persistence.importBundle(fixture.bundle, commit: fixture.guestCommit, into: fixture.host)
        }
        // Refused, not half-applied.
        #expect(try await fixture.hostHead() == divergedHead)
        #expect(try await fixture.hostStatus() == "")
        #expect(try String(contentsOf: fixture.host.appendingPathComponent("p.astro"), encoding: .utf8) == "native edit\n")
    }

    @Test("importBundle lands the edit beside unrelated uncommitted work and leaves that work alone (#2251)")
    func importsBesideUnrelatedOutsideEdits() async throws {
        let fixture = try await EditSyncFixture.make(hostIdentity: .configured)
        defer { fixture.cleanUp() }
        // The owner is editing another page in VS Code, and has started a new one, neither committed.
        try await fixture.addHostFile("about.astro", contents: "about\n", commit: true)
        try "about, edited elsewhere\n".write(to: fixture.host.appendingPathComponent("about.astro"), atomically: true, encoding: .utf8)
        try "draft\n".write(to: fixture.host.appendingPathComponent("draft.astro"), atomically: true, encoding: .utf8)
        // The guest's export was made against the commit *before* about.astro was added on the
        // host, so this also exercises replaying onto a newer HEAD.

        try await Persistence.importBundle(fixture.bundle, commit: fixture.guestCommit, into: fixture.host)

        #expect(try String(contentsOf: fixture.host.appendingPathComponent("p.astro"), encoding: .utf8) == "two\n")
        #expect(try await fixture.hostCommittedFiles() == ["p.astro"])
        // The owner's work is still theirs, still uncommitted, byte for byte.
        #expect(try String(contentsOf: fixture.host.appendingPathComponent("about.astro"), encoding: .utf8) == "about, edited elsewhere\n")
        #expect(try String(contentsOf: fixture.host.appendingPathComponent("draft.astro"), encoding: .utf8) == "draft\n")
        // `hostStatus` is trimmed, so the first line's leading status column (" M") loses its space.
        #expect(try await fixture.hostStatus() == "M about.astro\n?? draft.astro")
    }

    @Test("importBundle refuses an edit to a file that has uncommitted outside changes, untouched (#2251)")
    func refusesOverlappingOutsideEdits() async throws {
        let fixture = try await EditSyncFixture.make(hostIdentity: .configured)
        defer { fixture.cleanUp() }
        try "one, edited elsewhere\n".write(to: fixture.host.appendingPathComponent("p.astro"), atomically: true, encoding: .utf8)
        let head = try await fixture.hostHead()

        await #expect(throws: SiteRuntimePersistenceError.setAside(paths: ["p.astro"], reason: .outsideEdits)) {
            try await Persistence.importBundle(fixture.bundle, commit: fixture.guestCommit, into: fixture.host)
        }
        #expect(try await fixture.hostHead() == head)
        #expect(try String(contentsOf: fixture.host.appendingPathComponent("p.astro"), encoding: .utf8) == "one, edited elsewhere\n")
    }

    @Test("importBundle refuses while something is staged, so it can't ride along (#2251)")
    func refusesWithStagedChanges() async throws {
        let fixture = try await EditSyncFixture.make(hostIdentity: .configured)
        defer { fixture.cleanUp() }
        try await fixture.addHostFile("staged.astro", contents: "staged\n", commit: false)

        await #expect(throws: SiteRuntimePersistenceError.setAside(paths: ["p.astro"], reason: .stagedChanges)) {
            try await Persistence.importBundle(fixture.bundle, commit: fixture.guestCommit, into: fixture.host)
        }
        #expect(try await fixture.hostStatus() == "A  staged.astro")
    }

    @Test("importBundle counts a file the host already has as the edit left it as saved, without a new commit (#2251)")
    func treatsAlreadyLandedAsSaved() async throws {
        let fixture = try await EditSyncFixture.make(hostIdentity: .configured)
        defer { fixture.cleanUp() }
        try await fixture.commitOnHost(file: "p.astro", contents: "two\n")
        let head = try await fixture.hostHead()

        try await Persistence.importBundle(fixture.bundle, commit: fixture.guestCommit, into: fixture.host)

        #expect(try await fixture.hostHead() == head)
        #expect(try await fixture.hostStatus() == "")
    }

    @Test("importBundle saves every edit of a session, though the guest never learns the host's commits (#1443)")
    func importsLaterEditsOfTheSameSession() async throws {
        // The sidecar parents each edit on its own previous one (`anglesite/edits`), never on the
        // commit the host recorded for it. So from the second edit on, the edit's parent isn't the
        // host's HEAD, and the Anywhere helper has no host-to-guest sync to bring them together.
        let fixture = try await EditSyncFixture.make(hostIdentity: .configured)
        defer { fixture.cleanUp() }
        try await Persistence.importBundle(fixture.bundle, commit: fixture.guestCommit, into: fixture.host)
        let firstHead = try await fixture.hostHead()
        try #require(firstHead != fixture.guestCommit)

        // The same file again: the case the issue reports.
        let second = try await fixture.exportNextGuestEdit(file: "p.astro", contents: "three\n")
        try await Persistence.importBundle(second.bundle, commit: second.commit, into: fixture.host)

        #expect(try String(contentsOf: fixture.host.appendingPathComponent("p.astro"), encoding: .utf8) == "three\n")
        #expect(try await fixture.hostParent() == firstHead)
        let secondHead = try await fixture.hostHead()

        // Then a file the session hasn't touched.
        let third = try await fixture.exportNextGuestEdit(file: "about.astro", contents: "about\n")
        try await Persistence.importBundle(third.bundle, commit: third.commit, into: fixture.host)

        #expect(try await fixture.hostCommittedFiles() == ["about.astro"])
        #expect(try await fixture.hostParent() == secondHead)
        #expect(try String(contentsOf: fixture.host.appendingPathComponent("p.astro"), encoding: .utf8) == "three\n")
        #expect(try await fixture.hostStatus() == "")
    }

    @Test("importBundle commits a dynamic-route file by its literal name, not as a pattern (#2251)")
    func commitsBracketedPathLiterally() async throws {
        let page = "src/pages/[slug].astro"
        let fixture = try await EditSyncFixture.make(hostIdentity: .configured, file: page)
        defer { fixture.cleanUp() }
        // `[slug].astro` read as a pattern matches `s.astro`: an untracked draft that must stay out.
        try "draft\n".write(to: fixture.host.appendingPathComponent("src/pages/s.astro"), atomically: true, encoding: .utf8)

        try await Persistence.importBundle(fixture.bundle, commit: fixture.guestCommit, into: fixture.host)

        #expect(try await fixture.hostCommittedFiles() == [page])
        #expect(try String(contentsOf: fixture.host.appendingPathComponent(page), encoding: .utf8) == "two\n")
        #expect(try await fixture.hostStatus() == "?? src/pages/s.astro")
    }

    @Test("importBundle runs no hook of the site's folder, so a broken one stops nothing")
    func runsNoHooks() async throws {
        let fixture = try await EditSyncFixture.make(hostIdentity: .configured)
        defer { fixture.cleanUp() }
        let hooks = fixture.host.appendingPathComponent(".git/hooks")
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        for name in ["pre-commit", "prepare-commit-msg", "commit-msg", "post-checkout", "post-commit"] {
            let hook = hooks.appendingPathComponent(name)
            try "#!/bin/sh\ntouch hook-ran\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        }

        try await Persistence.importBundle(fixture.bundle, commit: fixture.guestCommit, into: fixture.host)

        #expect(try String(contentsOf: fixture.host.appendingPathComponent("p.astro"), encoding: .utf8) == "two\n")
        #expect(try await fixture.hostStatus() == "")
    }

    #if os(Linux)
    @Test("importBundle sees an outside change also beside a file whose name isn't UTF-8")
    func refusesBesideAnOddName() async throws {
        let fixture = try await EditSyncFixture.make(hostIdentity: .configured)
        defer { fixture.cleanUp() }
        let odd = fixture.host.path.utf8.map { CChar(bitPattern: $0) } + [0x2F, 0x63, CChar(bitPattern: 0xE9), 0]
        fclose(try #require(fopen(odd, "w")))
        try "one, edited elsewhere\n".write(to: fixture.host.appendingPathComponent("p.astro"), atomically: true, encoding: .utf8)

        await #expect(throws: SiteRuntimePersistenceError.setAside(paths: ["p.astro"], reason: .outsideEdits)) {
            try await Persistence.importBundle(fixture.bundle, commit: fixture.guestCommit, into: fixture.host)
        }
    }
    #endif

    @Test("importBundle removes the file that the edit removes, and names an earlier edit that is missing")
    func removesAFile() async throws {
        let fixture = try await EditSyncFixture.make(hostIdentity: .none)
        defer { fixture.cleanUp() }
        let second = try await fixture.exportNextGuestEdit(file: "p.astro", contents: nil)
        await #expect(throws: ContainerEditExport.MissingBase(commit: fixture.guestCommit)) {
            try await Persistence.importBundle(second.bundle, commit: second.commit, into: fixture.host)
        }

        try await Persistence.importBundle(fixture.bundle, commit: fixture.guestCommit, into: fixture.host)
        try await Persistence.importBundle(second.bundle, commit: second.commit, into: fixture.host)

        #expect(!FileManager.default.fileExists(atPath: fixture.host.appendingPathComponent("p.astro").path))
        #expect(try await fixture.hostCommittedFiles() == ["p.astro"])
        #expect(try await fixture.hostStatus() == "")
    }

    @Test("the app's own changes go into the history of a computer that has no name for git (#969)")
    func commitsWithNoIdentity() async throws {
        let fixture = try await EditSyncFixture.make(hostIdentity: .none)
        defer { fixture.cleanUp() }
        try "new\n".write(to: fixture.host.appendingPathComponent("new.astro"), atomically: true, encoding: .utf8)
        #expect(await NativeContentOperations.processGitCommit(fixture.host, "new.astro", "anglesite: add page") != nil)
        #expect(try await fixture.hostAuthor() == "Anglesite <noreply@anglesite.app>")
        #expect(await NativeContentOperations.processGitDelete(fixture.host, "new.astro", "anglesite: delete page") != nil)
        #expect(try await fixture.hostSubject() == "anglesite: delete page")
    }
}

/// A host `Source/` repo plus the guest's export: one commit on top of the host's HEAD, bundled
/// exactly the way `LocalContainerSiteRuntime.persistEdit`'s guest script bundles it — onto a
/// `refs/heads/anglesite-persist` ref, thin against the parent.
private struct EditSyncFixture {
    enum HostIdentity { case none, configured }

    let root: URL
    let host: URL
    let bundle: URL
    let guestCommit: String

    /// Call from a `defer` in the test — the fixture is built and used across `await`s, so it
    /// can't clean up inside `make`.
    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    /// - Parameter file: The one file the seed commit adds (`one`) and the guest's edit changes (`two`).
    static func make(hostIdentity: HostIdentity, file: String = "p.astro") async throws -> EditSyncFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("edit-sync-\(UUID().uuidString)", isDirectory: true)
        let host = root.appendingPathComponent("Source", isDirectory: true)
        let guest = root.appendingPathComponent("guest", isDirectory: true)
        try FileManager.default.createDirectory(at: host, withIntermediateDirectories: true)

        try await git(["init"], in: host)
        try await git(["config", "user.email", "seed@t.io"], in: host)
        try await git(["config", "user.name", "seed"], in: host)
        try FileManager.default.createDirectory(
            at: host.appendingPathComponent(file).deletingLastPathComponent(), withIntermediateDirectories: true)
        try "one\n".write(to: host.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try await git(["add", "-A"], in: host)
        try await git(["commit", "-m", "seed"], in: host)

        // The container's clone of the host repo, committing under the image's own git identity —
        // which is no more the user's than the app's is, hence the host-side signature.
        try await git(["clone", host.path, guest.path], in: root)
        try await git(["config", "user.email", "guest@t.io"], in: guest)
        try await git(["config", "user.name", "guest"], in: guest)
        try "two\n".write(to: guest.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try await git(["add", "-A"], in: guest)
        try await git(["commit", "-m", "overlay edit"], in: guest)
        let (bundle, guestCommit) = try await exportGuestHead(root: root)

        // Set the host identity last, so the seed commit above could still be made.
        switch hostIdentity {
        case .none:
            try await git(["config", "user.email", ""], in: host)
            try await git(["config", "user.name", ""], in: host)
        case .configured:
            try await git(["config", "user.email", "host@t.io"], in: host)
            try await git(["config", "user.name", "host"], in: host)
        }
        return EditSyncFixture(root: root, host: host, bundle: bundle, guestCommit: guestCommit)
    }

    /// The guest's next edit: one commit on top of its own last one, exported like the first.
    func exportNextGuestEdit(file: String, contents: String?) async throws -> (bundle: URL, commit: String) {
        let guest = root.appendingPathComponent("guest", isDirectory: true)
        let url = guest.appendingPathComponent(file)
        if let contents {
            try contents.write(to: url, atomically: true, encoding: .utf8)
        } else {
            try FileManager.default.removeItem(at: url)
        }
        try await Self.git(["add", "-A"], in: guest)
        try await Self.git(["commit", "-m", "later overlay edit"], in: guest)
        return try await Self.exportGuestHead(root: root)
    }

    /// Bundles the guest's last commit thin, against its parent: the same
    /// `git bundle create "$ref" "^$parent"` `ContainerEditExport`'s guest script runs, so the
    /// fixture stands or falls on the real transport.
    private static func exportGuestHead(root: URL) async throws -> (bundle: URL, commit: String) {
        let guest = root.appendingPathComponent("guest", isDirectory: true)
        let commit = try await git(["rev-parse", "HEAD"], in: guest)
        let parent = try await git(["rev-parse", "HEAD^"], in: guest)
        try await git(["update-ref", "refs/heads/anglesite-persist", commit], in: guest)
        let bundle = root.appendingPathComponent("edit-\(commit).bundle")
        try await git(["bundle", "create", bundle.path, "refs/heads/anglesite-persist", "^\(parent)"], in: guest)
        return (bundle, commit)
    }

    /// A native host-side commit landing after the guest's bundle was exported.
    func commitOnHost(file: String, contents: String) async throws {
        try contents.write(to: host.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try await Self.git(["add", "-A"], in: host)
        // -c rather than config: the `.none` fixture blanks the repo identity, and this commit
        // stands in for the user's own work, not the app's.
        try await Self.git(
            ["-c", "user.email=native@t.io", "-c", "user.name=native", "commit", "-m", "native"], in: host)
    }

    /// Writes `file` on the host and stages it, committing too when `commit` is true.
    func addHostFile(_ file: String, contents: String, commit: Bool) async throws {
        try contents.write(to: host.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try await Self.git(["add", "--", file], in: host)
        if commit {
            try await Self.git(
                ["-c", "user.email=native@t.io", "-c", "user.name=native", "commit", "-m", "native"], in: host)
        }
    }

    func hostHead() async throws -> String { try await Self.git(["rev-parse", "HEAD"], in: host) }
    func hostParent() async throws -> String { try await Self.git(["rev-parse", "HEAD^"], in: host) }
    func hostCommittedFiles() async throws -> [String] {
        try await Self.git(["show", "--name-only", "--format=", "HEAD"], in: host)
            .split(separator: "\n").map(String.init)
    }
    func hostAuthor() async throws -> String { try await Self.git(["log", "-1", "--format=%an <%ae>"], in: host) }
    func hostSubject() async throws -> String { try await Self.git(["log", "-1", "--format=%s"], in: host) }
    func hostStatus() async throws -> String { try await Self.git(["status", "--porcelain"], in: host) }

    @discardableResult
    private static func git(_ arguments: [String], in directory: URL) async throws -> String {
        let result = try await ProcessSupervisor.shared.run(
            source: "test",
            executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: arguments, currentDirectoryURL: directory)
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
