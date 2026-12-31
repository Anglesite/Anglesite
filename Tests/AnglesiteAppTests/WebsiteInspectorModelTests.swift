import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// Tests `WebsiteInspectorModel` (#714 v2 slice 1) — the data model behind the Website
/// inspector panel's site-identity basics (title, language, domain, stylesheets).
@Suite("WebsiteInspectorModel (#714)")
@MainActor
struct WebsiteInspectorModelTests {
    /// Builds a fixture `.anglesite` package: an `Info.plist` marker written via
    /// `PlistDocumentIO.save` with the exact key set `AnglesitePackage.isPackage` needs to
    /// recognize it (so `SiteFileTree.layout(for:)` resolves the `Source/`/`Config/` split
    /// rather than treating it as a plain pre-package directory), a `Source/.site-config` with
    /// the real keys `SiteLanguageAsset.parseSettings`/`WebsiteAnalyticsAsset.bestHost` read
    /// (`LANG`, `DOMAIN` — confirmed in `Sources/AnglesiteCore/Site/SiteLanguageAsset.swift` and
    /// `WebsiteAnalyticsAsset.swift:152`), and a stylesheet under `Source/src/styles`.
    private func makeFixturePackage(title: String, domain: String?, lang: String) throws -> URL {
        let packageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("WebsiteInspectorModelTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Fixture.anglesite", isDirectory: true)
        let sourceDir = packageURL.appendingPathComponent("Source", isDirectory: true)
        let configDir = packageURL.appendingPathComponent("Config", isDirectory: true)
        let stylesDir = sourceDir.appendingPathComponent("src/styles", isDirectory: true)
        try FileManager.default.createDirectory(at: stylesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)

        let infoPlistURL = packageURL.appendingPathComponent("Info.plist")
        try PlistDocumentIO.save([
            .init(key: "AnglesiteFormatVersion", value: .integer(1)),
            .init(key: "AnglesiteSiteID", value: .string(UUID().uuidString)),
            .init(key: "AnglesiteDisplayName", value: .string(title)),
            .init(key: "AnglesiteCreatedDate", value: .date(Date())),
        ], to: infoPlistURL)

        var config = "LANG=\(lang)\n"
        if let domain { config += "DOMAIN=\(domain)\n" }
        try config.write(
            to: sourceDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)

        try "body { margin: 0; }".write(
            to: stylesDir.appendingPathComponent("global.css"), atomically: true, encoding: .utf8)

        return packageURL
    }

    @Test func loadPopulatesIdentityAndStyles() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: "example.com", lang: "en")
        let model = WebsiteInspectorModel(packageURL: pkg)
        await model.load()
        #expect(model.loadError == nil)
        #expect(model.title == "My Site")
        #expect(model.lang == "en")
        #expect(model.domain == "example.com")
        #expect(model.stylesheets.map(\.name) == ["global.css"])
        #expect(!model.isDirty)
    }

    @Test func saveTitleRoundTrips() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: nil, lang: "en")
        let model = WebsiteInspectorModel(packageURL: pkg)
        await model.load()
        model.title = "Renamed"
        #expect(model.isDirty)
        #expect(await model.saveTitle())
        #expect(!model.isDirty)

        let reread = WebsiteInspectorModel(packageURL: pkg)
        await reread.load()
        #expect(reread.title == "Renamed")
    }

    // MARK: - One name for the site

    private struct RenameFailed: Error {}

    /// Records each rename and answers with `error`.
    @MainActor private final class Renamer {
        var titles: [String] = []
        var error: (any Error)?
    }

    private func makeModel(_ pkg: URL, _ renamer: Renamer) -> WebsiteInspectorModel {
        WebsiteInspectorModel(packageURL: pkg) { title in
            renamer.titles.append(title)
            return renamer.error
        }
    }

    @Test("Title shows the name that the owner gave the site elsewhere, not the older one in Info.plist")
    func loadShowsTheSitesName() async throws {
        let pkg = try makeFixturePackage(title: "Untitled 2", domain: nil, lang: "en")
        try SiteConfigStore.write(
            SiteSettings(displayName: "Acme Bakery"), to: pkg.appendingPathComponent("Config"))
        let model = WebsiteInspectorModel(packageURL: pkg)

        await model.load()

        #expect(model.title == "Acme Bakery")
        #expect(!model.isDirty)
    }

    @Test("saving the title renames the site, once, without the spaces around it")
    func saveTitleRenamesSite() async throws {
        let pkg = try makeFixturePackage(title: "Untitled 2", domain: nil, lang: "en")
        let renamer = Renamer()
        let model = makeModel(pkg, renamer)
        await model.load()
        model.title = " Acme Bakery "

        #expect(await model.saveTitle())
        #expect(await model.saveTitle())

        #expect(renamer.titles == ["Acme Bakery"])
        #expect(model.title == "Acme Bakery")
        #expect(!model.isDirty)
    }

    @Test("a failed rename keeps the edit and says so, and the next save tries again")
    func saveTitleWithFailedRename() async throws {
        let pkg = try makeFixturePackage(title: "Untitled 2", domain: nil, lang: "en")
        let renamer = Renamer()
        renamer.error = RenameFailed()
        let model = makeModel(pkg, renamer)
        await model.load()
        model.title = "Acme Bakery"

        #expect(await model.saveTitle() == false)
        #expect(model.isDirty)
        #expect(model.titleFailure == PlistEditorModel.makeTitleRenameFailure(for: RenameFailed()))

        renamer.error = nil
        #expect(await model.saveTitle())
        #expect(renamer.titles == ["Acme Bakery", "Acme Bakery"])
        #expect(!model.isDirty)
        #expect(model.titleFailure == nil)
    }

    @Test("Return renames the site again with no edit; leaving the field doesn't")
    func saveUnchangedTitle() async throws {
        let pkg = try makeFixturePackage(title: "Acme Bakery", domain: nil, lang: "en")
        let renamer = Renamer()
        let model = makeModel(pkg, renamer)
        await model.load()

        #expect(await model.saveTitle())
        #expect(renamer.titles.isEmpty)

        #expect(await model.saveTitle(evenIfUnchanged: true))
        #expect(renamer.titles == ["Acme Bakery"])
    }

    @Test("a blank title puts the saved one back")
    func saveBlankTitle() async throws {
        let pkg = try makeFixturePackage(title: "Acme Bakery", domain: nil, lang: "en")
        let renamer = Renamer()
        let model = makeModel(pkg, renamer)
        await model.load()
        model.title = "  "

        #expect(await model.saveTitle(evenIfUnchanged: true))

        #expect(model.title == "Acme Bakery")
        #expect(renamer.titles.isEmpty)
    }

    @Test("a rename elsewhere changes Title here, unless the owner is changing it")
    func renamedElsewhere() async throws {
        let pkg = try makeFixturePackage(title: "Untitled 2", domain: nil, lang: "en")
        let model = WebsiteInspectorModel(packageURL: pkg)
        await model.load()

        model.siteWasRenamed(to: "Acme Bakery")
        #expect(model.title == "Acme Bakery")
        #expect(!model.isDirty)

        model.title = "Acme Bak"
        model.siteWasRenamed(to: "Acme Cakes")
        #expect(model.title == "Acme Bak")
        #expect(model.isDirty)
    }

    @Test func saveLangRoundTrips() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: nil, lang: "en")
        let model = WebsiteInspectorModel(packageURL: pkg)
        await model.load()
        model.lang = "fr-CA"
        #expect(model.isDirty)
        #expect(await model.saveLang())
        #expect(!model.isDirty)

        let reread = WebsiteInspectorModel(packageURL: pkg)
        await reread.load()
        #expect(reread.lang == "fr-CA")
    }

    @Test func missingDomainReadsNil() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: nil, lang: "en")
        let model = WebsiteInspectorModel(packageURL: pkg)
        await model.load()
        #expect(model.domain == nil)
    }

    /// A double-fire of `saveTitle()` (e.g. a field commit racing a window close) must not
    /// launch two concurrent read-modify-writes on `Info.plist`. Both calls are started before
    /// either is awaited; the actor serializes their synchronous prefixes, so the second sees
    /// `isSavingTitle` already `true` and returns `false` without touching disk — proven here by
    /// exactly one of the two results being `true`, with no artificial delay or polling needed.
    @Test func saveTitleGuardsReentrancy() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: nil, lang: "en")
        let model = WebsiteInspectorModel(packageURL: pkg)
        await model.load()
        model.title = "Renamed"
        async let first = model.saveTitle()
        async let second = model.saveTitle()
        let results = await [first, second]
        #expect(results.filter { $0 }.count == 1)
        #expect(!model.isDirty)
        #expect(model.title == "Renamed")
    }

    /// Same reentrancy guard, for `saveLang()`'s `.site-config` write.
    @Test func saveLangGuardsReentrancy() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: nil, lang: "en")
        let model = WebsiteInspectorModel(packageURL: pkg)
        await model.load()
        model.lang = "fr-CA"
        async let first = model.saveLang()
        async let second = model.saveLang()
        let results = await [first, second]
        #expect(results.filter { $0 }.count == 1)
        #expect(!model.isDirty)
        #expect(model.lang == "fr-CA")
    }

    // MARK: - Owner-facing copy (#2292)

    @Test("a title save with no Info.plist says the file is damaged and keeps the edit")
    func saveTitleWithMissingInfoPlist() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: nil, lang: "en")
        let model = WebsiteInspectorModel(packageURL: pkg)
        await model.load()
        try FileManager.default.removeItem(at: pkg.appendingPathComponent("Info.plist"))
        model.title = "New Title"

        let saved = await model.saveTitle()

        #expect(!saved)
        #expect(model.title == "New Title")
        #expect(model.isDirty)
        #expect(model.saveError
            == "Anglesite couldn't save the title because this site's information file is damaged. Your new title is still in the Title field, and your published site is unchanged.")
        #expect(model.titleFailure?.detail == nil)
    }

    @Test("with an unreadable Info.plist the inspector loads nothing and says the file is damaged")
    func loadWithMissingInfoPlist() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: "example.com", lang: "fr")
        try FileManager.default.removeItem(at: pkg.appendingPathComponent("Info.plist"))
        let model = WebsiteInspectorModel(packageURL: pkg)

        await model.load()

        #expect(model.loadError
            == "Anglesite can't show or change these settings because this site's information file is damaged. Nothing was changed.")
        #expect(model.loadFailure?.detail == nil)
        // Nothing from the package root's fallback layout is shown as the site's settings (#2396).
        #expect(model.lang == "en")
        #expect(model.domain == nil)
        #expect(model.workersPaidPlan == nil)
    }

    @Test("an Info.plist that can't be parsed reads as damaged too")
    func loadWithUnparseableInfoPlist() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: nil, lang: "en")
        try Data("not a plist".utf8).write(to: pkg.appendingPathComponent("Info.plist"))
        let model = WebsiteInspectorModel(packageURL: pkg)

        await model.load()

        #expect(model.loadFailure == WebsiteInspectorFailure.loadFileDamaged())
    }

    @Test("a language save after the Info.plist goes away writes nothing and says why")
    func saveLangWithMissingInfoPlist() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: nil, lang: "en")
        let model = WebsiteInspectorModel(packageURL: pkg)
        await model.load()
        try FileManager.default.removeItem(at: pkg.appendingPathComponent("Info.plist"))
        model.lang = "fr"

        let saved = await model.saveLang()

        #expect(!saved)
        #expect(model.lang == "fr")
        #expect(model.isDirty)
        #expect(model.saveError
            == "Anglesite couldn't save the website language because this site's information file is damaged. Your new language is still in the Language field, and your published site is unchanged.")
        // No stray settings file in the package root, and the real one is unchanged (#2396).
        #expect(!FileManager.default.fileExists(atPath: pkg.appendingPathComponent(".site-config").path))
        let config = try String(contentsOf: pkg.appendingPathComponent("Source/.site-config"), encoding: .utf8)
        #expect(config.contains("LANG=en"))
    }

    @Test("on an EmDash site whose Info.plist is gone, a Workers plan change says so and writes nothing")
    func saveWorkersPaidPlanWithMissingInfoPlist() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WebsiteInspectorModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (package, _) = try AnglesitePackage.createSkeleton(
            at: root.appendingPathComponent("News.anglesite"), displayName: "News", kind: .emdash)
        let model = WebsiteInspectorModel(packageURL: package.url)
        await model.load()
        let saved = try #require(model.workersPaidPlan)
        let configBefore = try Self.contents(of: package.configURL)

        try FileManager.default.removeItem(at: package.url.appendingPathComponent("Info.plist"))
        await model.saveWorkersPaidPlan(!saved)

        #expect(model.workersPlanFailure == WebsiteInspectorFailure.workersPlanFileDamaged())
        #expect(model.workersPaidPlan == saved)
        #expect(try Self.contents(of: package.configURL) == configBefore)
    }

    /// Every file under `directory`, by relative path, with its bytes.
    private static func contents(of directory: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        let base = directory.standardizedFileURL.path
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return result
        }
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            result[String(url.standardizedFileURL.path.dropFirst(base.count))] = try Data(contentsOf: url)
        }
        return result
    }

    @Test("the Workers plan copy for a damaged file names what is safe")
    func workersPlanFileDamagedCopy() {
        #expect(WebsiteInspectorFailure.workersPlanFileDamaged().summary
            == "Anglesite couldn't save your Workers plan choice because this site's information file is damaged. The switch shows the choice that is saved.")
        #expect(WebsiteInspectorFailure.workersPlanFileDamaged().detail == nil)
    }

    @Test("a failed language save keeps the raw error for Show Details only")
    func saveLangFailureCopy() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: nil, lang: "en")
        let model = WebsiteInspectorModel(packageURL: pkg)
        await model.load()
        // A directory where `.site-config` should be makes the write throw.
        let configURL = pkg.appendingPathComponent("Source/.site-config")
        try FileManager.default.removeItem(at: configURL)
        try FileManager.default.createDirectory(at: configURL, withIntermediateDirectories: false)
        model.lang = "fr"

        let saved = await model.saveLang()

        #expect(!saved)
        #expect(model.lang == "fr")
        #expect(model.saveError
            == "Anglesite couldn't save the website language. Your new language is still in the Language field, and your published site is unchanged. Click in the Language field and press Return to try again.")
        #expect(model.langFailure?.detail?.isEmpty == false)
        #expect(model.saveError?.contains(".site-config") == false)
    }

    @Test("the load and Workers plan copy name a next step that works")
    func loadAndWorkersPlanCopy() {
        let error = CocoaError(.fileReadCorruptFile)
        #expect(WebsiteInspectorFailure.load(error).summary
            == "Anglesite couldn't read this site's settings. Nothing was changed. Click Try Again.")
        #expect(WebsiteInspectorFailure.workersPlan(error).summary
            == "Anglesite couldn't save your Workers plan choice. The switch shows the choice that is saved. Click the switch again to try again.")
        #expect(WebsiteInspectorFailure.title(error).summary
            == "Anglesite couldn't save the title. Your new title is still in the Title field, and your published site is unchanged. Click in the Title field and press Return to try again.")
        #expect(WebsiteInspectorFailure.load(error).detail?.isEmpty == false)
    }

    @Test("a later successful language save keeps the title failure on screen")
    func titleFailureSurvivesLanguageSave() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: nil, lang: "en")
        let model = WebsiteInspectorModel(packageURL: pkg)
        await model.load()
        // No Info.plist while the title saves: that save fails.
        let infoPlist = pkg.appendingPathComponent("Info.plist")
        let saved = try Data(contentsOf: infoPlist)
        model.title = "New Title"
        try FileManager.default.removeItem(at: infoPlist)
        #expect(await model.saveTitle() == false)
        #expect(model.titleFailure != nil)
        // Put the marker back so the layout still finds `Source/` for the language save.
        try saved.write(to: infoPlist)
        // Still dirty, so the title failure must stay while another field saves.
        model.lang = "fr"
        #expect(await model.saveLang())

        #expect(model.langFailure == nil)
        #expect(model.titleFailure != nil)
        #expect(model.saveFailures.count == 1)
        #expect(model.isDirty)
    }

    @Test("the title failure clears when the title is no longer dirty")
    func titleFailureClearsWhenReverted() async throws {
        let pkg = try makeFixturePackage(title: "My Site", domain: nil, lang: "en")
        let model = WebsiteInspectorModel(packageURL: pkg)
        await model.load()
        let infoPlist = pkg.appendingPathComponent("Info.plist")
        let saved = try Data(contentsOf: infoPlist)
        model.title = "New Title"
        try FileManager.default.removeItem(at: infoPlist)
        #expect(await model.saveTitle() == false)
        try saved.write(to: infoPlist)

        model.title = "My Site"
        #expect(await model.saveTitle())
        #expect(model.titleFailure == nil)
    }
}
