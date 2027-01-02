import AnglesiteCore
import Foundation
import Testing
@testable import AnglesiteAppCore

/// A web view can't load a page here, so `JS/import-engine/test/capture.test.ts` has the engine's own
/// tests. This is how the app finds it.
@Suite("Reading the pages of an old website")
@MainActor
struct OffscreenPageReaderTests {
    private let website = OldWebsite(url: URL(string: "https://old.example/")!, host: .other)

    @Test("there is a reader only with the engine")
    func engine() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("page-reader-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("ImportEngine", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bundle = try #require(Bundle(url: root))
        #expect(OffscreenPageReader(website: website, bundle: bundle) == nil)
        try "run".write(to: folder.appendingPathComponent("import-engine.js"), atomically: true, encoding: .utf8)
        #expect(OffscreenPageReader(website: website, bundle: bundle) != nil)
    }

    @Test("the site sees the name that its robots.txt can have")
    func name() {
        #expect(OffscreenPageReader.applicationName.hasPrefix(RobotsRules.product + " "))
    }
}
