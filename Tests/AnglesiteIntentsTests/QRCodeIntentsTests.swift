import Testing
import Foundation
@testable import AnglesiteCore
@testable import AnglesiteIntents

extension AppIntentsTests {
    @Suite("MakeQRCodeIntent")
    struct QRCodeIntentsTests {
        /// A throwaway `.anglesite` package with brand tokens and, optionally, a published URL.
        private func makePackage(siteURL: String?) throws -> URL {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("qr-intent-tests-\(UUID().uuidString).anglesite", isDirectory: true)
            let source = root.appendingPathComponent("Source", isDirectory: true)
            let styles = source.appendingPathComponent("src/styles", isDirectory: true)
            try FileManager.default.createDirectory(at: styles, withIntermediateDirectories: true)
            try ":root { --color-primary: #1d4ed8; --color-background: #ffffff; }"
                .write(to: styles.appendingPathComponent("global.css"), atomically: true, encoding: .utf8)
            if let siteURL {
                try "SITE_URL=\(siteURL)\n".write(to: source.appendingPathComponent(".site-config"),
                                                  atomically: true, encoding: .utf8)
            }
            return root
        }

        private func intent(directory: URL, page: String, callToAction: String? = nil) -> MakeQRCodeIntent {
            var intent = MakeQRCodeIntent()
            intent.site = SiteEntity(id: "s1", name: "Cafe", creationDate: nil, modificationDate: nil,
                                     directory: directory)
            intent.page = page
            intent.callToAction = callToAction
            return intent
        }

        @Test("routes get a leading slash; empty means the home page")
        func routes() {
            #expect(MakeQRCodeIntent.normalizedRoute("menu") == "/menu")
            #expect(MakeQRCodeIntent.normalizedRoute(" /menu ") == "/menu")
            #expect(MakeQRCodeIntent.normalizedRoute("") == "/")
        }

        @Test("an unpublished site gets an explanation, not a code that opens nothing")
        func unpublished() throws {
            let root = try makePackage(siteURL: nil)
            defer { try? FileManager.default.removeItem(at: root) }
            #expect(throws: MakeQRCodeIntentError.self) {
                try intent(directory: root, page: "/menu").makePNG()
            }
        }

        @Test("a published site gets a PNG that opens the page's public URL")
        func published() throws {
            let root = try makePackage(siteURL: "https://example.com")
            defer { try? FileManager.default.removeItem(at: root) }
            let made = try intent(directory: root, page: "menu", callToAction: "Scan for the menu").makePNG()
            #expect(made.url == "https://example.com/menu")
            #expect(made.fileName == "menu-qr.png")
            #expect(made.data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        }

        @Test("a saved code for the page supplies its UTM tags")
        func usesSavedCode() throws {
            let root = try makePackage(siteURL: "https://example.com")
            defer { try? FileManager.default.removeItem(at: root) }
            try QRCodesStore(sourceDirectory: root.appendingPathComponent("Source")).save([
                QRCodesStore.Entry(name: "Table menu", route: "/menu", utm: QRCodeUTMTags(campaign: "tables")),
            ])
            let made = try intent(directory: root, page: "/menu").makePNG()
            #expect(made.url == "https://example.com/menu?utm_source=qr&utm_medium=print&utm_campaign=tables")
            #expect(made.fileName == "table-menu-qr.png")
        }
    }
}
