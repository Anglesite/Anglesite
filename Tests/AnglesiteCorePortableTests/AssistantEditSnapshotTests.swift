import Foundation
import Testing
@testable import AnglesiteCore

@Suite("AssistantEditSnapshot")
struct AssistantEditSnapshotTests {
    private actor Records {
        private(set) var groups: [[AssistantEditSnapshot.FileChange]] = []
        func add(_ changes: [AssistantEditSnapshot.FileChange]) { groups.append(changes) }
    }

    private func makeSite() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("src/pages"), withIntermediateDirectories: true)
        try "<h1>Hello</h1>\n".write(to: root.appendingPathComponent("src/pages/index.astro"), atomically: true, encoding: .utf8)
        return root
    }

    @Test("paths outside the site never resolve")
    func refusesOutsidePaths() {
        let root = URL(fileURLWithPath: "/tmp/site/Source", isDirectory: true)
        #expect(AssistantEditSnapshot.fileURL(relativePath: "src/pages/index.astro", in: root) != nil)
        #expect(AssistantEditSnapshot.fileURL(relativePath: "../Config/settings.plist", in: root) == nil)
        #expect(AssistantEditSnapshot.fileURL(relativePath: "src/../../x", in: root) == nil)
        #expect(AssistantEditSnapshot.fileURL(relativePath: "/etc/hosts", in: root) == nil)
        #expect(AssistantEditSnapshot.fileURL(relativePath: "", in: root) == nil)
    }

    @Test("a change that lands is registered once with the file before and after")
    func registersLandedChange() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("src/pages/index.astro")
        let records = Records()
        let wrapped = AssistantEditSnapshot.wrap(
            { text in
                (try? "<h1>\(text)</h1>\n".write(to: url, atomically: true, encoding: .utf8)) != nil
            },
            relativePaths: ["src/pages/index.astro"], sourceDirectory: root,
            register: { await records.add($0) })

        #expect(await wrapped("Welcome"))

        #expect(await records.groups == [[
            .init(relativePath: "src/pages/index.astro", before: "<h1>Hello</h1>\n", after: "<h1>Welcome</h1>\n"),
        ]])
    }

    @Test("one record covers every file the change wrote, including a new file, and skips unchanged ones")
    func registersEveryChangedFile() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        try "a { }\n".write(to: root.appendingPathComponent("theme.css"), atomically: true, encoding: .utf8)
        let records = Records()
        let wrapped = AssistantEditSnapshot.wrap(
            { _ in
                try? "a { color: red }\n".write(to: root.appendingPathComponent("theme.css"), atomically: true, encoding: .utf8)
                try? "# Brand\n".write(to: root.appendingPathComponent("brand.md"), atomically: true, encoding: .utf8)
                return true
            },
            relativePaths: ["theme.css", "brand.md", "src/pages/index.astro"], sourceDirectory: root,
            register: { await records.add($0) })

        #expect(await wrapped("x"))

        #expect(await records.groups == [[
            .init(relativePath: "theme.css", before: "a { }\n", after: "a { color: red }\n"),
            .init(relativePath: "brand.md", before: nil, after: "# Brand\n"),
        ]])
    }

    @Test("nothing is registered when the change fails or changes nothing")
    func skipsFailedOrNoOp() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let records = Records()

        let failing = AssistantEditSnapshot.wrap(
            { _ in false }, relativePaths: ["src/pages/index.astro"], sourceDirectory: root,
            register: { await records.add($0) })
        let noOp = AssistantEditSnapshot.wrap(
            { _ in true }, relativePaths: ["src/pages/index.astro"], sourceDirectory: root,
            register: { await records.add($0) })

        #expect(await !failing("x"))
        #expect(await noOp("x"))
        #expect(await records.groups.isEmpty)
    }

    @Test("an attempt that fails after writing some files still gets a record, so the owner can undo it")
    func recordsPartialFailure() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("src/pages/index.astro")
        let records = Records()
        let wrapped = AssistantEditSnapshot.wrap(
            { _ in
                try? "<h1>Half</h1>\n".write(to: url, atomically: true, encoding: .utf8)
                return false
            },
            relativePaths: ["src/pages/index.astro", "docs/brand.md"], sourceDirectory: root,
            register: { await records.add($0) })

        #expect(await !wrapped("x"))
        #expect(await records.groups == [[
            .init(relativePath: "src/pages/index.astro", before: "<h1>Hello</h1>\n", after: "<h1>Half</h1>\n"),
        ]])
    }

    @Test("a path outside the site means no record at all, but the change still runs")
    func outsidePathSkipsRecord() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("src/pages/index.astro")
        let records = Records()
        let wrapped = AssistantEditSnapshot.wrap(
            { _ in (try? "changed\n".write(to: url, atomically: true, encoding: .utf8)) != nil },
            relativePaths: ["src/pages/index.astro", "../outside.txt"], sourceDirectory: root,
            register: { await records.add($0) })

        #expect(await wrapped("x"))
        #expect(await records.groups.isEmpty)
    }

    @Test("a file that exists but can't be read gets no record, so Undo can never remove it")
    func skipsUnreadableBefore() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        // A directory where a file is expected: it exists, but reading it as text fails.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("odd.md"), withIntermediateDirectories: true)
        let records = Records()
        let wrapped = AssistantEditSnapshot.wrap(
            { _ in true }, relativePaths: ["odd.md"], sourceDirectory: root,
            register: { await records.add($0) })

        #expect(await wrapped("x"))
        #expect(await records.groups.isEmpty)
    }
}
