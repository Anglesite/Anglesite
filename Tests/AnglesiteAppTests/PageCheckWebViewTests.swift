import Foundation
import Testing
@testable import AnglesiteAppCore

/// A web view can't load a page here, so `JS/wysiwyg-engine/e2e/page-check.spec.ts` runs the scripts
/// in a browser. This is how the app finds them.
@Suite("Full page check in a web view")
@MainActor
struct PageCheckWebViewTests {
    private func bundle(_ files: [String: String]) throws -> (Bundle, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("page-check-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("PageCheck", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files {
            try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return (try #require(Bundle(url: root)), root)
    }

    @Test("axe-core comes before the script that runs it")
    func order() throws {
        let (bundle, root) = try bundle(["page-check.js": "run", "axe.min.js": "axe"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(PageCheckWebView.sources(bundle: bundle) == ["axe", "run"])
        #expect(PageCheckWebView(base: URL(string: "http://localhost:4321")!, bundle: bundle) != nil)
    }

    @Test("there is no check when one of them is missing")
    func missing() throws {
        let (bundle, root) = try bundle(["page-check.js": "run"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(PageCheckWebView(base: URL(string: "http://localhost:4321")!, bundle: bundle) == nil)
    }
}
