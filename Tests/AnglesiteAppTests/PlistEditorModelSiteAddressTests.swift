import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("PlistEditorModel address to copy into other profiles (#2667)")
@MainActor
struct PlistEditorModelSiteAddressTests {
    @Test("the Social tab has the published address with its final slash", arguments: [
        ("SITE_URL=https://news.example\n", "https://news.example/"),
        ("LANG=en\n", nil),
    ] as [(String, String?)])
    func address(config: String, expected: String?) async throws {
        let site = try writeSiteTree(prefix: "plist-editor-site-address", [".site-config": config])
        defer { try? FileManager.default.removeItem(at: site) }
        let model = PlistEditorModel(
            file: FileRef(url: site.appendingPathComponent("Info.plist"), group: .metadata, name: "Info.plist"),
            websiteTitle: "My Test Site",
            sourceDirectory: site)
        #expect(model.siteHomePage == nil)

        await model.loadSocial()

        #expect(model.siteHomePage == expected)
    }
}
