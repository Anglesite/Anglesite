import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("SharedSiteFileNames")
struct SharedSiteFileNamesTests {
    @Test("names that every system can have pass", arguments: [
        "about.md", "[...slug].astro", ".env.schema", "Ümläut – photo (1).jpg", "console.md", "com10.md", "com.md",
        "nul-island.md", "a.con", "日本語.md", "it's.md", "a b.md", " a.md",
    ])
    func accepted(name: String) {
        #expect(SharedSiteFileNames.problem(inName: name) == nil)
    }

    @Test("names that Windows or Git keeps for itself are refused", arguments: [
        "con", "CON", "con.md", "Aux.tar.gz", "nul .txt", "prn.", "com1.md", "LPT9", "com\u{B9}.md", "conin$", ".git", "GIT~1",
    ])
    func reserved(name: String) {
        #expect(SharedSiteFileNames.problem(inName: name) == .reserved(name: name))
    }

    @Test("characters that Windows doesn't allow are refused", arguments: Array("<>:\"\\|?*\u{1}\t\n".unicodeScalars))
    func characters(scalar: Unicode.Scalar) {
        let name = "what\(scalar).md"
        #expect(SharedSiteFileNames.problem(inName: name) == .character(scalar, name: name))
    }

    @Test("a final dot or space is refused", arguments: ["about.", "about.md ", "..."])
    func ends(name: String) {
        #expect(SharedSiteFileNames.problem(inName: name) == .finalDotOrSpace(name: name))
    }

    @Test("a folder's name counts, and each path is named once")
    func folders() {
        #expect(SharedSiteFileNames.findings(in: ["public/what?/aux.png", "src/pages/index.astro", "aux/a.md"]) == [
            .init(path: "aux/a.md", problem: .reserved(name: "aux")),
            .init(path: "public/what?/aux.png", problem: .character("?", name: "what?")),
        ])
    }

    @Test("two names that are one on a Mac or a PC are found, in a folder too")
    func sameName() {
        #expect(SharedSiteFileNames.findings(in: ["public/logo.png", "public/Logo.png", "public/other.png"]) == [
            .init(path: "public/logo.png", problem: .sameAs(path: "public/Logo.png")),
        ])
        #expect(SharedSiteFileNames.findings(in: ["Blog/a.md", "blog/b.md", "blog/c.md"]) == [
            .init(path: "blog/b.md", problem: .sameAs(path: "Blog")),
            .init(path: "blog/c.md", problem: .sameAs(path: "Blog")),
        ])
        // The same letter and accent, as one character and as two.
        #expect(SharedSiteFileNames.findings(in: ["caf\u{E9}.md", "cafe\u{301}.md"]).count == 1)
        // One file on a Mac, and two on a PC.
        #expect(SharedSiteFileNames.findings(in: ["strasse.md", "stra\u{DF}e.md"]) == [
            .init(path: "stra\u{DF}e.md", problem: .sameAs(path: "strasse.md")),
        ])
        #expect(SharedSiteFileNames.findings(in: ["a/b.md", "b/b.md", "stra\u{DF}e.md", "stra\u{DF}en.md"]).isEmpty)
    }

    @Test("every file of the template can go to a PC")
    func template() throws {
        let root = try templateRoot()
        let skipped: Set = ["node_modules", "dist", ".astro", ".cloudflare"]
        let files = try #require(FileManager.default.enumerator(atPath: root.path))
        var paths: [String] = []
        while let path = files.nextObject() as? String {
            if skipped.contains((path as NSString).lastPathComponent) { files.skipDescendants() } else { paths.append(path) }
        }
        #expect(paths.contains { $0.hasSuffix("astro.config.ts") })
        #expect(SharedSiteFileNames.findings(in: paths.map { $0.replacingOccurrences(of: "\\", with: "/") }).isEmpty)
    }
}
