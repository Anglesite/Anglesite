import Testing
import Foundation
@testable import AnglesiteCore
import AnglesiteTestSupport

/// `PublishCheckout` (#2255): Publish builds a clean checkout of the site's committed work, never
/// the preview's working copy. The script runs for real against a "host" repo and a "guest" clone
/// of it, as in the container.
@Suite("PublishCheckout")
struct PublishCheckoutTests {
    struct Fixture {
        let host: URL, guest: URL, root: URL, publish: URL

        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("publish-\(UUID().uuidString)")
            host = base.appendingPathComponent("Source")
            guest = base.appendingPathComponent("site")
            root = base.appendingPathComponent("publish")
            publish = root.appendingPathComponent("attempt-1")
            try FileManager.default.createDirectory(at: host, withIntermediateDirectories: true)
            try Self.write("# About\n", host, "src/pages/about.md")
            try Self.write("node_modules/\ndist/\n", host, ".gitignore")
            try Self.git(["init", "-q", "-b", "main"], in: host)
            try Self.git(["add", "-A"], in: host)
            try Self.git(["commit", "-q", "-m", "init"], in: host)
            try Self.git(["clone", "-q", host.path, guest.path], in: base)
            try FileManager.default.createDirectory(at: guest.appendingPathComponent("node_modules/astro"), withIntermediateDirectories: true)
        }

        static func write(_ text: String, _ root: URL, _ path: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        @discardableResult
        static func git(_ args: [String], in dir: URL) throws -> String {
            try run(["git", "-c", "user.name=T", "-c", "user.email=t@example.com"] + args, in: dir).stdout
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        static func run(_ argv: [String], in dir: URL) throws -> ContainerExecResult {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = argv
            process.currentDirectoryURL = dir
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            try process.run()
            let stdout = out.fileHandleForReading.readDataToEndOfFile()
            let stderr = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return ContainerExecResult(exitCode: process.terminationStatus,
                                       stdout: String(decoding: stdout, as: UTF8.self),
                                       stderr: String(decoding: stderr, as: UTF8.self))
        }

        /// The real script, pointed at this fixture's directories instead of `/workspace/…`.
        func prepare(at path: URL? = nil, staleAfterMinutes: String? = nil) throws -> ContainerExecResult {
            var argv = PublishCheckout.prepareArgv(path: (path ?? publish).path)
            // [..., path, workingCopy, root, stale]
            argv[argv.count - 3] = guest.path
            argv[argv.count - 2] = root.path
            if let staleAfterMinutes { argv[argv.count - 1] = staleAfterMinutes }
            return try Self.run(argv, in: guest)
        }

        /// The same, for an earlier version (#2483).
        func prepare(earlier: PublishCheckout.Earlier) throws -> ContainerExecResult {
            var argv = PublishCheckout.prepareArgv(path: publish.path, earlier: earlier)
            for (standIn, real) in [(PublishCheckout.workingCopy, guest.path), (PublishCheckout.root, root.path)] {
                argv[try #require(argv.firstIndex(of: standIn))] = real
            }
            return try Self.run(argv, in: guest)
        }

        /// Commits everything in the host repository, and returns the commit.
        func commit(_ message: String) throws -> String {
            try Self.git(["add", "-A"], in: host)
            try Self.git(["commit", "-q", "-m", message], in: host)
            return try Self.git(["rev-parse", "HEAD"], in: host)
        }

        func text(_ root: URL, _ path: String) -> String? {
            (try? Data(contentsOf: root.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    @Test("the checkout is the host's committed tip: no uncommitted preview edits, host commits included", .enabled(if: HostPlatform.isPOSIX, "runs the container's script"))
    func committedOnly() throws {
        let f = try Fixture()
        // An outside edit the preview shows but nobody committed (#2244).
        try Fixture.write("# About, uncommitted\n", f.guest, "src/pages/about.md")
        // A commit made on the host that the preview's copy hasn't caught up with yet.
        try Fixture.write("# Contact\n", f.host, "src/pages/contact.md")
        try Fixture.git(["add", "-A"], in: f.host)
        try Fixture.git(["commit", "-q", "-m", "contact"], in: f.host)

        let result = try f.prepare()
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(PublishCheckout.preparedCommit(from: result.stdout) == (try Fixture.git(["rev-parse", "HEAD"], in: f.host)))
        #expect(f.text(f.publish, "src/pages/about.md") == "# About\n")
        #expect(f.text(f.publish, "src/pages/contact.md") == "# Contact\n")
        // The preview's copy is untouched.
        #expect(f.text(f.guest, "src/pages/about.md") == "# About, uncommitted\n")
        // Dependencies are shared, not reinstalled.
        let link = try FileManager.default.destinationOfSymbolicLink(atPath: f.publish.appendingPathComponent("node_modules").path)
        #expect(link == f.guest.appendingPathComponent("node_modules").path)
    }

    @Test("a prepare never reuses a directory: anything a previous run left is gone")
    func prepareStartsFresh() throws {
        let f = try Fixture()
        _ = try f.prepare()
        try Fixture.write("# Tampered\n", f.publish, "src/pages/about.md")
        try Fixture.write("stray\n", f.publish, "scripts/restored-by-an-earlier-run.ts")
        try Fixture.write("<html>", f.publish, "dist/index.html")

        let again = try f.prepare()
        #expect(again.exitCode == 0, "\(again.stderr)")
        #expect(f.text(f.publish, "src/pages/about.md") == "# About\n")
        #expect(f.text(f.publish, "scripts/restored-by-an-earlier-run.ts") == nil)
        #expect(f.text(f.publish, "dist/index.html") == nil)
    }

    @Test("concurrent attempts get separate checkouts; releasing one leaves the other alone")
    func attemptsAreSeparate() throws {
        let f = try Fixture()
        let other = f.root.appendingPathComponent("attempt-2")
        #expect(try f.prepare().exitCode == 0)
        try Fixture.write("<html>", f.publish, "dist/index.html")  // attempt 1 is mid-build
        #expect(try f.prepare(at: other).exitCode == 0)
        #expect(f.text(f.publish, "dist/index.html") == "<html>")

        let released = try Fixture.run(PublishCheckout.releaseArgv(path: other.path), in: f.guest)
        #expect(released.exitCode == 0, "\(released.stderr)")
        #expect(!FileManager.default.fileExists(atPath: other.path))
        #expect(f.text(f.publish, "dist/index.html") == "<html>")
    }

    @Test("a prepare removes checkouts left behind long ago")
    func prunesStale() throws {
        let f = try Fixture()
        let old = f.root.appendingPathComponent("attempt-old")
        #expect(try f.prepare(at: old).exitCode == 0)
        let longAgo = Date(timeIntervalSinceNow: -7 * 3600)
        try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: old.path)

        #expect(try f.prepare().exitCode == 0)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(f.text(f.publish, "src/pages/about.md") == "# About\n")
    }

    @Test("a newer host commit gets a fresh checkout")
    func newCommitRecreates() throws {
        let f = try Fixture()
        let first = try PublishCheckout.preparedCommit(from: f.prepare().stdout)
        try Fixture.write("# About us\n", f.host, "src/pages/about.md")
        try Fixture.git(["commit", "-q", "-am", "edit"], in: f.host)

        let second = try PublishCheckout.preparedCommit(from: f.prepare().stdout)
        #expect(second != nil)
        #expect(second != first)
        #expect(f.text(f.publish, "src/pages/about.md") == "# About us\n")
    }

    @Test("an earlier version is that commit's pages, with today's copy of the paths that must stay current (#2483)")
    func earlierVersion() throws {
        let f = try Fixture()
        try Fixture.write("old check\n", f.host, "scripts/check.ts")
        try Fixture.write("removed since\n", f.host, "scripts/embeds/old.ts")
        try Fixture.write("old route\n", f.host, "src/pages/[slug].astro")
        try Fixture.write("old neighbour\n", f.host, "src/pages/s.astro")
        try Fixture.write("gone\n", f.host, "vitest.config.ts")
        let earlier = try f.commit("earlier")
        try FileManager.default.removeItem(at: f.host.appendingPathComponent("scripts/embeds"))
        try FileManager.default.removeItem(at: f.host.appendingPathComponent("vitest.config.ts"))
        for path in ["scripts/check.ts", "scripts/new.ts", "src/pages/[slug].astro", "src/pages/s.astro", "src/pages/about.md", "src/pages/new.md"] {
            try Fixture.write("today\n", f.host, path)
        }
        let today = try f.commit("today")

        let result = try f.prepare(earlier: .init(
            commit: earlier, currentPaths: ["scripts", "vitest.config.ts", "src/pages/[slug].astro", "never/there.ts"]))
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(PublishCheckout.preparedCommit(from: result.stdout) == earlier)
        // The version's own files.
        #expect(f.text(f.publish, "src/pages/about.md") == "# About\n")
        #expect(f.text(f.publish, "src/pages/s.astro") == "old neighbour\n", "[slug] names one file, not a pattern")
        #expect(f.text(f.publish, "src/pages/new.md") == nil)
        // Today's.
        #expect(f.text(f.publish, "scripts/check.ts") == "today\n")
        #expect(f.text(f.publish, "scripts/new.ts") == "today\n")
        #expect(f.text(f.publish, "scripts/embeds/old.ts") == nil)
        #expect(f.text(f.publish, "src/pages/[slug].astro") == "today\n")
        #expect(f.text(f.publish, "vitest.config.ts") == nil)
        #expect(FileManager.default.fileExists(atPath: f.publish.appendingPathComponent("node_modules/astro").path))
        // The site itself doesn't change (#72).
        #expect(try Fixture.git(["rev-parse", "HEAD"], in: f.host) == today)
        #expect(try Fixture.git(["status", "--porcelain"], in: f.host).isEmpty)
        #expect(try Fixture.git(["status", "--porcelain"], in: f.guest).isEmpty)
    }

    @Test("a commit that the site's history doesn't have stops, and says so (#2483)")
    func earlierVersionMissing() throws {
        let f = try Fixture()
        let missing = String(repeating: "a", count: 40)
        let result = try f.prepare(earlier: .init(commit: missing, currentPaths: ["scripts"]))
        #expect(result.exitCode != 0)
        #expect(result.stderr.contains("the site's history has no commit \(missing)"))
        #expect(!FileManager.default.fileExists(atPath: f.publish.path))
    }

    @Test("preparedCommit accepts only a full commit id")
    func parsesCommit() {
        let sha = String(repeating: "a", count: 40)
        #expect(PublishCheckout.preparedCommit(from: "\(sha)\n") == sha)
        #expect(PublishCheckout.preparedCommit(from: "abc\n") == nil)
        #expect(PublishCheckout.preparedCommit(from: "") == nil)
    }

    @Test("a pin prepares once, even for concurrent first callers")
    func pinPreparesOnce() async {
        actor Counter { var n = 0; func bump() -> Int { n += 1; return n } }
        let counter = Counter()
        let pin = PublishCheckout.Pin()
        let prepare: @Sendable () async -> Result<String, PublishCheckout.PrepareError> = {
            .success("commit-\(await counter.bump())")
        }
        async let a = pin.commit(prepare: prepare)
        async let b = pin.commit(prepare: prepare)
        let results = await [a, b]
        #expect(results == [.success("commit-1"), .success("commit-1")])
        #expect(await pin.commit(prepare: prepare) == .success("commit-1"))
        #expect(await counter.n == 1)
    }
}
