import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Places that still name the old account (#2696)")
struct MastodonOldAccountLinksTests {
    private let links = OldAccountLinks(handle: "@amy@example.com", actor: "https://social.example.com/users/amy")

    @Test("sees each way to write the old account", arguments: [
        "<a rel=\"me\" href=\"https://social.example.com/@amy\">",
        "https://social.example.com/users/amy", "https://example.com/@amy", "https://SOCIAL.example.com/@Amy/112233",
        "https://social.example.com/@amy.rss", "https://social.example.com/web/@amy",
        "I'm @amy@example.com.", "acct:amy@example.com",
    ])
    func sees(text: String) {
        #expect(links.isNamed(in: text))
    }

    @Test("leaves out other people, other servers and email addresses", arguments: [
        "https://social.example.com/@amyb", "https://social.example.com/@amy_b", "https://social.example.com/@amy.b",
        "https://social.example.com/@bo", "https://antisocial.example.com/@amy", "https://social.example.com.evil/@amy",
        "@amy@example.com.au", "@amy@example.community", "mailto:amy@example.com", "write to amy@example.com",
        "https://social.example.com/", "",
    ])
    func leavesOut(text: String) {
        #expect(!links.isNamed(in: text))
    }

    @Test("an account whose address has no name in it is found by that address")
    func numberedActor() {
        let links = OldAccountLinks(handle: "@amy@example.com", actor: "https://example.com/ap/users/115")
        #expect(links.isNamed(in: "\"https://example.com/ap/users/115\""))
        #expect(!links.isNamed(in: "https://example.com/ap/users/1155"))
    }

    @Test("gives each place the name that the owner knows, one time, and leaves out the Moved From list")
    func places() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("old-account-links-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = "https://social.example.com/@amy"
        for path in [
            "anglesite.json", "redirects.json", "src/data/profile.json", "src/pages/index.astro",
            "src/pages/about.md", "src/content/notes/hello.md", "src/pages/tags/[tag]/index.astro",
            "src/components/Footer.astro", "src/layouts/BaseLayout.astro", "public/humans.txt", "public/photo.png",
            "node_modules/x/index.js", "src/node_modules/x/index.js", "dist/index.html", "worker/worker.ts",
        ] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "x \(old) \(old)\n".write(to: file, atomically: true, encoding: .utf8)
        }
        try "nothing here\n".write(
            to: root.appendingPathComponent("src/pages/contact.md"), atomically: true, encoding: .utf8)
        let settings = root.appendingPathComponent(".site-config")
        try "AP_ALSO_KNOWN_AS=https://social.example.com/users/amy\nSITE_DOMAIN=example.org\n".write(
            to: settings, atomically: true, encoding: .utf8)
        #expect(links.find(in: root) == [
            .page(address: "/"), .page(address: "/about"), .page(address: "/notes/hello"), .page(address: "/tags"),
            .profile, .redirects,
            .component(name: "BaseLayout"), .component(name: "Footer"), .file(name: "humans.txt"),
        ])
    }

    @Test("finds the old account in a redirect that the app wrote, and in a setting", arguments: [
        ("public/_redirects", "/m https://social.example.com/@amy 301\n", OldAccountLink.redirects),
        (".site-config", "AP_ALSO_KNOWN_AS=https://social.example.com/users/amy\nFEED=https://example.com/@amy.rss\n",
         .settings),
    ])
    func namedFiles(path: String, text: String, place: OldAccountLink) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("old-account-links-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        #expect(links.find(in: root) == [place])
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
    }

    @Test("a site with nothing in it has no such places")
    func emptySite() {
        #expect(links.find(in: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")).isEmpty)
    }
}
