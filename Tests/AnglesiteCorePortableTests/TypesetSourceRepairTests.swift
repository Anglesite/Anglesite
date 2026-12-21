import Foundation
import Testing
@testable import AnglesiteCore

@Suite("TypesetSourceRepair (#2557)")
struct TypesetSourceRepairTests {
    private static let path = "src/content/blog/hello.md"
    private static let before = "---\ntitle: Hi\n---\nShe said \"hi\"...\n"
    private static let after = "---\ntitle: Hi\n---\nShe said “hi”…\n"

    @Test("only a Markdown file inside src/ is accepted")
    func validatedPath() {
        #expect(TypesetSourceRepair.validatedPath("src/content/blog/hello.md") == "src/content/blog/hello.md")
        #expect(TypesetSourceRepair.validatedPath("./src/pages/about.MDX") == "src/pages/about.MDX")
        #expect(TypesetSourceRepair.validatedPath("src\\pages\\a.md") == "src/pages/a.md")
        for bad in ["", "README.md", "/src/a.md", "src/../README.md", "src//a.md", "src/./a.md", "src/lib/rsl.ts",
                    "src/.md", "dist/index.md", "src"] {
            #expect(TypesetSourceRepair.validatedPath(bad) == nil, "\(bad)")
        }
    }

    @Test("runs the site's own check with --print for the one file")
    func argv() {
        #expect(TypesetSourceRepair.argv(path: Self.path)
            == ["npx", "tsx", "scripts/typography-check.ts", "--fix", Self.path, "--print"])
    }

    @Test("writes the new text and commits only that file")
    func repaired() async throws {
        let dir = try Self.site(Self.before)
        defer { try? FileManager.default.removeItem(at: dir) }
        let committed = Recorder()
        let ran = Recorder()
        let repair = TypesetSourceRepair(
            run: { argv in
                await ran.record(argv, "")
                return (stdout: "npm notice something\n" + Self.report(changes: 3, input: Self.before, content: Self.after), exitCode: 0)
            },
            commitBatch: { _, paths, message in await committed.record(paths, message); return "abc" })
        #expect(await repair.repair(sourceDirectory: dir, relPath: "./" + Self.path) == .repaired)
        #expect(try String(contentsOf: dir.appendingPathComponent(Self.path), encoding: .utf8) == Self.after)
        #expect(await ran.calls == [TypesetSourceRepair.argv(path: Self.path)])
        #expect(await committed.calls == [[Self.path]])
        #expect(await committed.messages == ["\(TypesetSourceRepair.commitMessagePrefix) in \(Self.path)"])
    }

    @Test("nothing left to change: no write, no commit")
    func alreadyRepaired() async throws {
        let dir = try Self.site(Self.after)
        defer { try? FileManager.default.removeItem(at: dir) }
        let repair = TypesetSourceRepair(
            run: { _ in (stdout: Self.report(changes: 0, input: Self.after, content: Self.after), exitCode: 0) },
            commitBatch: { _, _, _ in Issue.record("commit"); return nil })
        #expect(await repair.repair(sourceDirectory: dir, relPath: Self.path) == .alreadyRepaired)
        #expect(try String(contentsOf: dir.appendingPathComponent(Self.path), encoding: .utf8) == Self.after)
    }

    @Test("the file on this Mac changed since the preview read it: nothing is written")
    func staleCopy() async throws {
        let dir = try Self.site(Self.before + "A new line.\n")
        defer { try? FileManager.default.removeItem(at: dir) }
        let repair = TypesetSourceRepair(
            run: { _ in (stdout: Self.report(changes: 3, input: Self.before, content: Self.after), exitCode: 0) },
            commitBatch: { _, _, _ in Issue.record("commit"); return nil })
        guard case .failed(let reason) = await repair.repair(sourceDirectory: dir, relPath: Self.path) else {
            Issue.record("expected .failed")
            return
        }
        #expect(reason.contains("differs"))
        #expect(try String(contentsOf: dir.appendingPathComponent(Self.path), encoding: .utf8) == Self.before + "A new line.\n")
    }

    @Test("a refused path never runs the check")
    func refused() async throws {
        let dir = try Self.site(Self.before)
        defer { try? FileManager.default.removeItem(at: dir) }
        let repair = TypesetSourceRepair(
            run: { _ in Issue.record("run"); return (stdout: "", exitCode: 0) },
            commitBatch: { _, _, _ in Issue.record("commit"); return nil })
        #expect(await repair.repair(sourceDirectory: dir, relPath: "../outside.md") == .refused)
    }

    @Test("a file the check says isn't UTF-8 text is its own outcome, and nothing is written")
    func notUTF8() async throws {
        let dir = try Self.site(Self.before)
        defer { try? FileManager.default.removeItem(at: dir) }
        let answer = #"{"version":1,"files":[{"file":"src/content/blog/hello.md","error":"The file isn't UTF-8 text.","errorCode":"not-utf8","inputSha256":"x"}]}"#
        let repair = TypesetSourceRepair(
            run: { _ in (stdout: answer + "\n", exitCode: 1) },
            commitBatch: { _, _, _ in Issue.record("commit"); return nil })
        #expect(await repair.repair(sourceDirectory: dir, relPath: Self.path) == .notUTF8)
        #expect(try String(contentsOf: dir.appendingPathComponent(Self.path), encoding: .utf8) == Self.before)
    }

    @Test("a linked file, or a file in a linked folder, is refused before the check runs")
    func symbolicLinks() async throws {
        let dir = try Self.site(Self.before)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        let blog = dir.appendingPathComponent("src/content/blog")
        // src/content/blog/linked.md → hello.md
        try fm.createSymbolicLink(atPath: blog.appendingPathComponent("linked.md").path, withDestinationPath: "hello.md")
        // src/content/elsewhere → blog (a linked folder)
        try fm.createSymbolicLink(at: dir.appendingPathComponent("src/content/elsewhere"), withDestinationURL: blog)
        let repair = TypesetSourceRepair(
            run: { _ in Issue.record("run"); return (stdout: "", exitCode: 0) },
            commitBatch: { _, _, _ in Issue.record("commit"); return nil })
        for linked in ["src/content/blog/linked.md", "src/content/elsewhere/hello.md"] {
            #expect(TypesetSourceRepair.passesThroughSymbolicLink(linked, in: dir), "\(linked)")
            #expect(await repair.repair(sourceDirectory: dir, relPath: linked) == .refused, "\(linked)")
        }
        #expect(!TypesetSourceRepair.passesThroughSymbolicLink(Self.path, in: dir))
        #expect(!TypesetSourceRepair.passesThroughSymbolicLink("src/content/blog/missing.md", in: dir))
        let attributes = try fm.attributesOfItem(atPath: blog.appendingPathComponent("linked.md").path)
        #expect(attributes[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try String(contentsOf: dir.appendingPathComponent(Self.path), encoding: .utf8) == Self.before)
    }

    @Test("a check that fails, refuses or answers nonsense is a failure, never Fixed")
    func failures() async throws {
        let dir = try Self.site(Self.before)
        defer { try? FileManager.default.removeItem(at: dir) }
        struct Boom: Error {}
        let refusedByScript = #"{"version":1,"files":[{"file":"src/content/blog/hello.md","error":"There is no such file."}]}"#
        let answers: [TypesetSourceRepair.Run] = [
            { _ in throw Boom() },
            { _ in (stdout: "", exitCode: 1) },
            { _ in (stdout: "not json", exitCode: 0) },
            { _ in (stdout: #"{"version":2,"files":[]}"#, exitCode: 0) },
            { _ in (stdout: refusedByScript, exitCode: 1) },
            { _ in (stdout: #"{"version":1,"files":[{"file":"src/content/blog/other.md","changes":1,"inputSha256":"x","content":"y"}]}"#, exitCode: 0) },
        ]
        for run in answers {
            let repair = TypesetSourceRepair(run: run, commitBatch: { _, _, _ in Issue.record("commit"); return nil })
            guard case .failed = await repair.repair(sourceDirectory: dir, relPath: Self.path) else {
                Issue.record("expected .failed")
                continue
            }
        }
        #expect(try String(contentsOf: dir.appendingPathComponent(Self.path), encoding: .utf8) == Self.before)
    }

    @Test("a commit that fails is a failure")
    func commitFails() async throws {
        let dir = try Self.site(Self.before)
        defer { try? FileManager.default.removeItem(at: dir) }
        let repair = TypesetSourceRepair(
            run: { _ in (stdout: Self.report(changes: 3, input: Self.before, content: Self.after), exitCode: 0) },
            commitBatch: { _, _, _ in nil })
        guard case .failed = await repair.repair(sourceDirectory: dir, relPath: Self.path) else {
            Issue.record("expected .failed")
            return
        }
    }

    /// The `--print` report the site's script prints for `Self.path`.
    private static func report(changes: Int, input: String, content: String) -> String {
        struct File: Encodable {
            let file: String
            let changes: Int
            let inputSha256: String
            let content: String
        }
        struct Report: Encodable {
            let version = 1
            let files: [File]
        }
        let report = Report(files: [File(
            file: path, changes: changes, inputSha256: PortableSHA256.hexDigest(of: Data(input.utf8)), content: content)])
        let data = try! JSONEncoder().encode(report)
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private actor Recorder {
        var calls: [[String]] = []
        var messages: [String] = []
        func record(_ paths: [String], _ message: String) {
            calls.append(paths)
            messages.append(message)
        }
    }

    /// A site directory holding `Self.path` with `text`.
    private static func site(_ text: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("typeset-source-repair-\(UUID().uuidString)")
        let file = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return dir
    }
}
