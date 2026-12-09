import Foundation
import Testing
@testable import AnglesiteCore

@Suite("AssistantEditSnapshot")
struct AssistantEditSnapshotTests {
    private actor Records {
        private(set) var items: [(path: String, before: String, after: String)] = []
        func add(_ path: String, _ before: String, _ after: String) { items.append((path, before, after)) }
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
            relativePath: "src/pages/index.astro", sourceDirectory: root,
            register: { await records.add($0, $1, $2) })

        #expect(await wrapped("Welcome"))

        let items = await records.items
        #expect(items.count == 1)
        #expect(items.first?.path == "src/pages/index.astro")
        #expect(items.first?.before == "<h1>Hello</h1>\n")
        #expect(items.first?.after == "<h1>Welcome</h1>\n")
    }

    @Test("nothing is registered when the change fails or changes nothing")
    func skipsFailedOrNoOp() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let records = Records()

        let failing = AssistantEditSnapshot.wrap(
            { _ in false }, relativePath: "src/pages/index.astro", sourceDirectory: root,
            register: { await records.add($0, $1, $2) })
        let noOp = AssistantEditSnapshot.wrap(
            { _ in true }, relativePath: "src/pages/index.astro", sourceDirectory: root,
            register: { await records.add($0, $1, $2) })

        #expect(await !failing("x"))
        #expect(await noOp("x"))
        #expect(await records.items.isEmpty)
    }

    @Test("a file that could not be read before gets no record, so Undo can never delete it")
    func skipsUnreadableBefore() async throws {
        let root = try makeSite()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("src/pages/new.astro")
        let records = Records()
        let wrapped = AssistantEditSnapshot.wrap(
            { _ in (try? "new\n".write(to: url, atomically: true, encoding: .utf8)) != nil },
            relativePath: "src/pages/new.astro", sourceDirectory: root,
            register: { await records.add($0, $1, $2) })

        #expect(await wrapped("x"))
        #expect(await records.items.isEmpty)
    }
}
