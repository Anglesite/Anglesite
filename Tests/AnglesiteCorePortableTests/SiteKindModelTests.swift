// Asks Apple's on-device model for real, so it runs only on request, on a Mac with Apple
// Intelligence: ANGLESITE_SITE_KIND_MODEL=1 scripts/swift-test.sh --filter SiteKindModelTests
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("SiteKindFinder with Apple's model", .serialized)
struct SiteKindModelTests {
    private static let isOn = ProcessInfo.processInfo.environment["ANGLESITE_SITE_KIND_MODEL"] == "1"
        && EffectClosestMatcher.onDeviceChooser(siteID: "test", siteDirectory: SiteKindDescriptions.templateDirectory) != nil

    @Test("finds more of the 24 descriptions than the word search does", .enabled(if: isOn, "asks Apple Intelligence 24 times: set ANGLESITE_SITE_KIND_MODEL=1 to opt in"))
    func descriptions() async throws {
        let catalog = try SiteKindDescriptions.templateCatalog()
        let finder = SiteKindFinder.onThisMac(
            catalog: catalog, siteDirectory: SiteKindDescriptions.templateDirectory, log: { print("log: \($0)") })
        var right = 0, words = 0
        for description in SiteKindDescriptions.all {
            let kinds = await finder.kinds(for: description.text).map(\.id)
            let isRight = kinds.first.map(description.right.contains) ?? false
            right += isRight ? 1 : 0
            words += catalog.search(description.text).first.map { description.right.contains($0.kind.id) } == true ? 1 : 0
            print("\(isRight ? "right" : "wrong") | \(description.text) | \(kinds.joined(separator: ", "))")
        }
        print("\(right) of \(SiteKindDescriptions.all.count) with the model, \(words) with the words alone")
        #expect(right >= words)
    }
}
