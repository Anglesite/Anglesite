import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// #2556: the QR Codes sheet's model — public URL only, brand style from the site, the scan check
/// gating export, and the saved list in `qr-codes.json`.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct QRCodeModelTests {
    private func makeSite(siteURL: String?) throws -> (site: CurrentSite, dir: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let styles = dir.appendingPathComponent("src/styles", isDirectory: true)
        try FileManager.default.createDirectory(at: styles, withIntermediateDirectories: true)
        try ":root { --color-primary: #1d4ed8; --color-background: #ffffff; --radius-md: 0; }"
            .write(to: styles.appendingPathComponent("global.css"), atomically: true, encoding: .utf8)
        if let siteURL {
            try "SITE_URL=\(siteURL)\n".write(to: dir.appendingPathComponent(".site-config"),
                                              atomically: true, encoding: .utf8)
        }
        return (CurrentSite(id: "s1", packageURL: dir, sourceDirectory: dir), dir)
    }

    @Test func unpublishedSiteExplainsAndBlocksExport() throws {
        let (site, dir) = try makeSite(siteURL: nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QRCodeModel()
        model.configure(site: site)
        model.open(route: "/menu")

        #expect(model.sheetPresented)
        #expect(model.draft.route == "/menu")
        #expect(model.targetURL == nil)
        #expect(model.failureMessage != nil)
        #expect(!model.canExport)
        #expect(model.exportData(.png) == nil)
    }

    @Test func publishedSiteMakesABrandedCodeThatScans() throws {
        let (site, dir) = try makeSite(siteURL: "https://example.com")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QRCodeModel()
        model.configure(site: site)
        model.open(route: "/menu")

        #expect(model.targetURL?.absoluteString == "https://example.com/menu")
        #expect(model.design?.style.foreground == "#1d4ed8")
        #expect(model.design?.style.moduleShape == .square)
        #expect(model.scanResult?.passes == true)
        #expect(model.canExport)
        #expect(model.previewImage != nil)
        let svg = try #require(model.exportData(.svg))
        #expect(String(decoding: svg, as: UTF8.self).contains("<title>https://example.com/menu</title>"))
        #expect(model.exportData(.pdf) != nil)
        #expect(model.exportData(.png) != nil)
    }

    @Test func utmTagsGoIntoTheURL() throws {
        let (site, dir) = try makeSite(siteURL: "https://example.com")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QRCodeModel()
        model.configure(site: site)
        model.open(route: "/menu")
        model.draft.name = "Table menu"
        model.setTagsScans(true)
        model.refresh()

        #expect(model.targetURL?.absoluteString
                == "https://example.com/menu?utm_source=qr&utm_medium=print&utm_campaign=table-menu")
    }

    @Test func savingWritesTheListAndReopeningFindsThePagesCode() throws {
        let (site, dir) = try makeSite(siteURL: "https://example.com")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QRCodeModel()
        model.configure(site: site)
        model.open(route: "/menu")
        model.draft.name = "Table menu"
        model.draft.callToAction = "Scan for the menu"
        #expect(model.saveDraft())
        #expect(model.draftIsSaved)
        #expect(try QRCodesStore(sourceDirectory: dir).load().map(\.name) == ["Table menu"])

        let reopened = QRCodeModel()
        reopened.configure(site: site)
        reopened.open(route: "/menu")
        #expect(reopened.draft.name == "Table menu")
        #expect(reopened.draft.callToAction == "Scan for the menu")

        reopened.delete(reopened.draft)
        #expect(try QRCodesStore(sourceDirectory: dir).load().isEmpty)
    }

    @Test func aNamelessCodeIsNotSaved() throws {
        let (site, dir) = try makeSite(siteURL: "https://example.com")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QRCodeModel()
        model.configure(site: site)
        model.open(route: "/menu")
        model.draft.name = "  "
        #expect(!model.saveDraft())
        #expect(model.failureMessage != nil)
    }

    @Test func anUnreadableSavedListIsNeverOverwritten() throws {
        let (site, dir) = try makeSite(siteURL: "https://example.com")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("qr-codes.json")
        let damaged = Data("[{ not json".utf8)
        try damaged.write(to: file)

        let model = QRCodeModel()
        model.configure(site: site)
        model.open(route: "/menu")
        model.draft.name = "Table menu"
        // A successful refresh must not hide the warning.
        model.refresh()
        #expect(model.savedCodesUnreadable)
        #expect(!model.saveDraft())
        #expect(!model.finish())
        model.delete(model.draft)
        #expect(try Data(contentsOf: file) == damaged)
    }

    @Test func doneSavesEditsButNotAnUntouchedNewCode() throws {
        let (site, dir) = try makeSite(siteURL: "https://example.com")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QRCodeModel()
        model.configure(site: site)
        model.open(route: "/menu")
        #expect(!model.hasUnsavedChanges)
        #expect(model.finish())
        #expect(try QRCodesStore(sourceDirectory: dir).load().isEmpty)

        model.draft.name = "Table menu"
        #expect(model.hasUnsavedChanges)
        #expect(model.finish())
        #expect(!model.hasUnsavedChanges)
        #expect(try QRCodesStore(sourceDirectory: dir).load().map(\.name) == ["Table menu"])
    }

    @Test func renamingDoesNotChangeTheCodeInputs() throws {
        let (site, dir) = try makeSite(siteURL: "https://example.com")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QRCodeModel()
        model.configure(site: site)
        model.open(route: "/menu")
        let before = model.codeInputs
        model.draft.name = "Something else"
        #expect(model.codeInputs == before)
        model.draft.route = "/drinks"
        #expect(model.codeInputs != before)
    }

    @Test func aChangeableCodeHoldsItsShortLinkAndSavesARedirect() throws {
        let (site, dir) = try makeSite(siteURL: "https://example.com")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QRCodeModel()
        model.configure(site: site)
        model.open(route: "/menu")
        model.draft.name = "Table menu"
        model.setChangeable(true)
        model.refresh()

        #expect(model.draft.shortPath == "/q/table-menu")
        #expect(model.targetURL?.absoluteString == "https://example.com/q/table-menu")
        #expect(model.redirectDestination == "/menu")
        #expect(model.canExport)
        #expect(model.saveDraft())
        let redirects = try RedirectsStore(sourceDirectory: dir).load()
        #expect(redirects == [RedirectsStore.RedirectEntry(source: "/q/table-menu", destination: "/menu", code: .temporary)])

        // Changing the page changes only the redirect; the printed code stays the same.
        model.draft.route = "/spring-menu"
        model.refresh()
        #expect(model.targetURL?.absoluteString == "https://example.com/q/table-menu")
        #expect(model.saveDraft())
        #expect(try RedirectsStore(sourceDirectory: dir).load().first?.destination == "/spring-menu")

        // Turning it off keeps the redirect for printed copies; turning it on again reuses it.
        model.setChangeable(false)
        #expect(model.draft.shortPath == nil)
        #expect(model.saveDraft())
        #expect(model.draft.retiredShortPaths == ["/q/table-menu"])
        #expect(try RedirectsStore(sourceDirectory: dir).load().first?.source == "/q/table-menu")
        #expect(model.deleteWarning(for: model.draft) != nil)
        model.setChangeable(true)
        #expect(model.draft.shortPath == "/q/table-menu")

        // Deleting the code removes its redirect.
        model.delete(model.draft)
        #expect(try RedirectsStore(sourceDirectory: dir).load().isEmpty)
    }

    @Test func anEmptiedShortLinkIsNotSavedAsAPlainCode() throws {
        let (site, dir) = try makeSite(siteURL: "https://example.com")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QRCodeModel()
        model.configure(site: site)
        model.open(route: "/menu")
        model.draft.name = "Table menu"
        model.setChangeable(true)
        #expect(model.saveDraft())
        model.shortLinkName = ""
        #expect(model.shortPathIsInvalid)
        #expect(!model.saveDraft())
        #expect(try RedirectsStore(sourceDirectory: dir).load().first?.source == "/q/table-menu")
    }

    @Test func aBadShortLinkBlocksTheCode() throws {
        let (site, dir) = try makeSite(siteURL: "https://example.com")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QRCodeModel()
        model.configure(site: site)
        model.open(route: "/menu")
        model.draft.shortPath = "/q/table menu"
        model.refresh()

        #expect(model.shortPathIsInvalid)
        #expect(model.design == nil)
        #expect(!model.canExport)
        #expect(model.failureMessage != nil)
    }

    @Test func addToWebsiteWritesTheSVGIntoPublic() throws {
        let (site, dir) = try makeSite(siteURL: "https://example.com")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = QRCodeModel()
        model.configure(site: site)
        model.open(route: "/menu")
        model.draft.name = "Table menu"
        model.addToWebsite()

        let file = QRCodeSiteAsset.fileURL(for: model.draft, sourceDirectory: dir)
        #expect(file.lastPathComponent.hasPrefix("table-menu-qr-"))
        let svg = try String(contentsOf: file, encoding: .utf8)
        #expect(svg.contains("<title>https://example.com/menu</title>"))
        #expect(model.noticeMessage?.contains(QRCodeSiteAsset.servedPath(for: model.draft)) == true)
        #expect(model.failureMessage == nil)

        // Saving a change to the code changes its image in the website too.
        model.draft.route = "/drinks"
        model.refresh()
        #expect(model.saveDraft())
        #expect(try String(contentsOf: file, encoding: .utf8).contains("<title>https://example.com/drinks</title>"))
        #expect(model.deleteWarning(for: model.draft) != nil)
    }
}
