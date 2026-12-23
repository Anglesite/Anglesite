import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

@Suite("The alert before an import that updates the site (#2690)")
struct ImportUpdateCopyTests {
    @Test("says what happens to the site, and keeps package names and versions for Show Details")
    func copy() throws {
        let alert = try #require(ImportUpdateCopy.alert(folderName: "blog", updates: [
            DependencyUpdateOffer(name: "astro", currentRange: "^5.0.0", offeredRange: "^7.5.1"),
            DependencyUpdateOffer(name: "zod", currentRange: "^3.0.0", offeredRange: "^4.1.0"),
        ]))
        #expect(alert.title == "Anglesite Will Update “blog”")
        #expect(alert.text
            == "This site's building blocks are older than Anglesite supports. If you continue, Anglesite updates its copy of the site to the current version that it supports. Some pages may need changes after that. The folder you chose stays as it is.")
        #expect(alert.detail == "astro: ^5.0.0 → ^7.5.1\nzod: ^3.0.0 → ^4.1.0")
    }

    @Test("no alert when nothing moves to a new major version")
    func nothingToAsk() {
        #expect(ImportUpdateCopy.alert(folderName: "blog", updates: []) == nil)
    }
}
