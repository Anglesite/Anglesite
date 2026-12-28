import Foundation
import Synchronization
import Testing
@testable import AnglesiteCore

@Suite("The help for a site's kind")
@MainActor
struct SiteKindPickerModelTests {
    private nonisolated static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template")

    /// What the model opened and committed.
    @MainActor
    private final class Record {
        var opened: [String?] = []
        nonisolated let commits = Mutex<[[String]]>([])
    }

    private let record = Record()

    private func model(
        load: @escaping @Sendable () throws -> SiteKindCatalog = { try SiteKindCatalog.load(templateDirectory: template) }
    ) -> SiteKindPickerModel {
        let record = record
        return SiteKindPickerModel(
            loadCatalog: load, openHelp: { record.opened.append($0) },
            commit: { _, paths, _ in
                record.commits.withLock { $0.append(paths) }
                return "hash"
            })
    }

    /// Runs `body` with a site that has this `.site-config`.
    private func withSite(_ config: String?, _ body: (URL) async throws -> Void) async throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("SiteKindPicker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: site) }
        try config?.write(to: site.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        try await body(site)
    }

    private func config(_ site: URL) throws -> String {
        try String(contentsOf: site.appendingPathComponent(".site-config"), encoding: .utf8)
    }

    @Test("a site with a kind opens its page, and nothing asks")
    func opensThePage() async throws {
        try await withSite("SITE_NAME=Kettle\nSITE_KIND=bakery\n") { site in
            let model = model()
            await model.showHelp(sourceDirectory: site)
            #expect(record.opened == ["industry-bakery"])
            #expect(!model.isPresented)
        }
    }

    @Test("a site with no kind is asked one time", arguments: ["SITE_NAME=Kettle\n", "SITE_NAME=Kettle\nSITE_KIND=not-a-kind\n", nil])
    func asksOneTime(before: String?) async throws {
        try await withSite(before) { site in
            let model = model()
            await model.showHelp(sourceDirectory: site)
            #expect(model.isPresented)
            #expect(!model.canSave)
            #expect(record.opened.isEmpty)

            model.selection = "plumber"
            await model.save()
            await SettingsCommitter.settled(in: site)
            #expect(!model.isPresented)
            try #expect(config(site) == (before == nil ? "" : "SITE_NAME=Kettle\n") + "SITE_KIND=plumber\n")
            #expect(record.commits.withLock { $0 } == [[".site-config"]])

            await model.showHelp(sourceDirectory: site)
            #expect(!model.isPresented)
            #expect(record.opened == ["industry-plumber", "industry-plumber"])
        }
    }

    @Test("the general help opens, and the site stays as it is")
    func generalHelp() async throws {
        try await withSite("SITE_NAME=Kettle\n") { site in
            let model = model()
            await model.showHelp(sourceDirectory: site)
            model.showGeneralHelp()
            #expect(!model.isPresented)
            #expect(record.opened == [nil])
            try #expect(config(site) == "SITE_NAME=Kettle\n")
        }
    }

    @Test("a change starts at the site's kind, and doesn't open the help")
    func changesTheKind() async throws {
        try await withSite("SITE_KIND=bakery\n") { site in
            let model = model()
            await model.changeKind(sourceDirectory: site)
            #expect(model.isPresented)
            #expect(model.selection == "bakery")

            // The same kind again: nothing to write, so nothing to commit.
            await model.save()
            await SettingsCommitter.settled(in: site)
            #expect(record.commits.withLock { $0 }.isEmpty)

            await model.changeKind(sourceDirectory: site)
            model.selection = "cafe"
            await model.save()
            await SettingsCommitter.settled(in: site)
            try #expect(config(site) == "SITE_KIND=cafe\n")
            #expect(record.opened.isEmpty)
        }
    }

    @Test("a search selects its best result, and all kinds come back without it")
    func searches() async throws {
        try await withSite("SITE_KIND=bakery\n") { site in
            let model = model()
            await model.changeKind(sourceDirectory: site)
            let all = model.groups
            #expect(all.count == 17)
            #expect(all.flatMap(\.kinds).count == 183)

            model.query = "plumber"
            #expect(model.groups.map(\.name) == [nil])
            #expect(model.selection == "plumber")

            model.query = "zzzz"
            #expect(model.groups.isEmpty)
            #expect(!model.canSave)

            model.query = " "
            #expect(model.groups == all)
            #expect(model.selection == nil)
        }
    }

    @Test("typing the name of a kind letter by letter selects that kind")
    func typesAName() async throws {
        try await withSite(nil) { site in
            let model = model()
            await model.changeKind(sourceDirectory: site)
            let kinds = model.groups.flatMap(\.kinds)
            for kind in kinds {
                model.query = ""
                model.selection = nil
                for letter in kind.name { model.query.append(letter) }
                #expect(model.selection == kind.id, "typed \(kind.name)")
            }

            // A click on another result stays when the field writes its text again.
            model.query = "food"
            let other = try #require(model.groups.first?.kinds.dropFirst().first)
            model.selection = other.id
            model.query = "food"
            #expect(model.selection == other.id)
        }
    }

    @Test("an answer that can't be saved keeps the window open")
    func saveFails() async throws {
        try await withSite(nil) { site in
            // A folder in the place of the file.
            try FileManager.default.createDirectory(
                at: site.appendingPathComponent(".site-config"), withIntermediateDirectories: true)
            let model = model()
            await model.showHelp(sourceDirectory: site)
            model.selection = "plumber"
            await model.save()
            #expect(model.isPresented)
            #expect(model.failure != nil)
            #expect(model.canSave)
            #expect(record.opened.isEmpty)
        }
    }

    @Test("the general help opens when the app can't read its kinds")
    func noCatalog() async throws {
        try await withSite("SITE_KIND=bakery\n") { site in
            let model = model(load: { throw CocoaError(.fileNoSuchFile) })
            await model.showHelp(sourceDirectory: site)
            #expect(record.opened == [nil])
            #expect(!model.isPresented)
        }
    }
}
