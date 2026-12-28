import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Phone numbers that the owner made public")
struct PublicPhoneNumbersTests {
    private let site = FileManager.default.temporaryDirectory
        .appendingPathComponent("PublicPhoneNumbersTests-\(UUID().uuidString)", isDirectory: true)
    private var numbers: PublicPhoneNumbers { PublicPhoneNumbers(sourceDirectory: site) }
    private let commit: SettingsCommitter.Commit = { _, _, _ in "deadbeef" }

    private func write(_ text: String, to path: String) throws {
        let file = site.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    @Test("a typed number is allowed in each usual format", arguments: [
        "209-555-0142", "209.555.0142", "2095550142", "(209) 555-0142", "209 555 0142", "+1 209 555 0142",
        "+12095550142", "1-209-555-0142", "+1.209.555.0142", "(209)\u{00A0}555\u{2011}0142", "[Call](tel:+12095550142)",
    ])
    func usualFormats(_ written: String) async throws {
        defer { try? FileManager.default.removeItem(at: site) }
        await numbers.recordTyped("Call \(written) today.", before: "Call today.", commit: commit).value
        #expect(try numbers.load() == ["2095550142"])
    }

    @Test("a text with no phone number changes nothing", arguments: [
        "Open 9 AM to 5 PM", "95376-1234", "Order 12345678901234", "3.1415926535", "2026-12-28", "555-0142",
    ])
    func otherNumbers(_ text: String) async throws {
        defer { try? FileManager.default.removeItem(at: site) }
        await numbers.recordTyped(text, before: "", commit: commit).value
        #expect(!FileManager.default.fileExists(atPath: site.path))
    }

    @Test("an edit elsewhere on an imported page allows only the number that the edit added", arguments: [
        "Call 209-555-0199.", "Call (209)&nbsp;555-0199.", #"Call 209\-555\-0199."#,
        #"<a href="tel:+12095550199">Call <b>209</b> 555 0199</a>"#,
    ])
    func importedPage(_ imported: String) async throws {
        defer { try? FileManager.default.removeItem(at: site) }
        let before = "# Our shop\n\n\(imported)\n"
        let shown = "Call (209) 555-0199."
        await numbers.recordTyped("# Our shop\n\n\(shown)\n\nNew!", before: before, commit: commit).value
        #expect(try numbers.load().isEmpty)
        await numbers.recordTyped("# Our shop\n\n\(shown) Or 209-555-0142.", before: before, commit: commit).value
        #expect(try numbers.load() == ["2095550142"])
    }

    @Test("an edit in the block editor is read before it is saved, and its ids are not numbers")
    func blockEdit() async throws {
        defer { try? FileManager.default.removeItem(at: site) }
        try write("<p>Call 209-555-0199</p>", to: "src/pages/contact.astro")
        func edit(_ text: String) -> EditMessage {
            EditMessage(
                id: "1", path: "src/pages/contact.astro", op: EditMessage.Op.editText,
                component: .object([
                    "baseVersion": .string("209-555-0111"), "textNodeId": .string("2095550112"),
                    "runs": .array([.object(["kind": .string("text"), "text": .string(text)])]),
                ]), value: nil)
        }
        await numbers.recordTyped(in: edit("Call us at 209-555-0199"), commit: commit)
        #expect(try numbers.load().isEmpty)
        await numbers.recordTyped(in: edit("Call us at 209-555-0142"), commit: commit)
        #expect(try numbers.load() == ["2095550142"])
    }

    @Test("a number that Writing Help made up is not the owner's until they allow it")
    func writingHelp() async throws {
        defer { try? FileManager.default.removeItem(at: site) }
        numbers.noteSuggestion("Ring 209-555-0142 or 209-555-0177!", for: "Call 209 555 0142")
        await numbers.recordTyped("Ring 209-555-0142 or 209-555-0177!", before: "", commit: commit).value
        #expect(try numbers.load() == ["2095550142"])
        #expect(try await numbers.allow("2095550177", commit: commit))
        #expect(try numbers.load() == ["2095550142", "2095550177"])
    }

    @Test("the list is saved with the site, and its commit doesn't name the number")
    func committed() async throws {
        defer { try? FileManager.default.removeItem(at: site) }
        await confirmation { confirm in
            await numbers.recordTyped("209-555-0142", before: "") { root, paths, message in
                #expect(root.standardizedFileURL == site.standardizedFileURL)
                #expect(paths == [PublicPhoneNumbers.relativePath])
                #expect(!message.contains { $0.isNumber })
                confirm()
                return "deadbeef"
            }.value
        }
        let text = try String(contentsOf: site.appendingPathComponent(PublicPhoneNumbers.relativePath), encoding: .utf8)
        #expect(try JSONDecoder().decode([String].self, from: Data(text.utf8)) == ["2095550142"])
    }

    @Test("a damaged list stays as it is")
    func damagedList() async throws {
        defer { try? FileManager.default.removeItem(at: site) }
        try write("not json", to: PublicPhoneNumbers.relativePath)
        await numbers.recordTyped("209-555-0142", before: "", commit: commit).value
        await #expect(throws: (any Error).self) { try await numbers.allow("2095550142", commit: commit) }
        #expect(try String(contentsOf: site.appendingPathComponent(PublicPhoneNumbers.relativePath), encoding: .utf8) == "not json")
    }

    @Test("the number that stopped a publish is found by its last two digits, the likeliest first")
    func candidates() async throws {
        defer { try? FileManager.default.removeItem(at: site) }
        try write("Call (209) 555-0142 or 209-555-0143.", to: "src/content/pages/contact.md")
        try write(#"{"fax": "209-555-0242"}"#, to: "src/data/shop.json")
        try write(#"{"telephone": "209-555-0342"}"#, to: BusinessDetailsStore.relativePath)
        for path in ["node_modules/a/index.js", "dist/index.html", "scripts/a.ts", "public/old-posts/a.example/1.html", ".git/a.txt"] {
            try write("209-555-0442", to: path)
        }
        #expect(numbers.candidates(excerpt: "•••-•••-••42").map(\.digits) == ["2095550242", "2095550142"])
        #expect(numbers.candidates(excerpt: "(•••) •••-••42").first == .init(
            digits: "2095550142", written: "(209) 555-0142", file: "src/content/pages/contact.md"))
        // The check masks every digit when a public number ends the same way.
        #expect(numbers.candidates(excerpt: "•••-•••-••••").map(\.digits) == ["2095550142", "2095550143", "2095550242"])
        #expect(try await numbers.allow("2095550142", commit: commit))
        #expect(numbers.candidates(excerpt: "•••-•••-••42").map(\.digits) == ["2095550242"])
        #expect(numbers.candidates(excerpt: "•••-•••-••55").isEmpty)
    }
}
