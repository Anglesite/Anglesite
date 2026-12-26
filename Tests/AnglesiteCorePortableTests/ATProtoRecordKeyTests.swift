// The keys of the records in the owner's Bluesky account, and the layouts that name them (#2819).
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Record keys are TIDs (#2819)")
struct ATProtoRecordKeyTests {
    private static let site = "11111111-2222-3333-4444-555555555555"

    private static func key(milliseconds: Double, _ seed: String) -> String {
        ATProtoRecordKey.make(date: Date(timeIntervalSince1970: milliseconds / 1000), seed: seed)
    }

    // The template makes the same keys (`scripts/standard-site.ts`). The values of the first two tests
    // stand in `scripts/standard-site.test.ts` too. When one side changes, only its own suite fails:
    // make the other side the same again, and don't change the values. A key that changes gives every
    // published post a second record.

    @Test("the rule for a date and a seed is the one of @dwk/standard-site")
    func dated() {
        #expect(Self.key(milliseconds: 1_798_279_200_000, "/posts/hello") == "3n5ku2ismwgze") // 2026-12-26T10:00Z
        #expect(Self.key(milliseconds: 1_767_225_600_000, "/notes/hello/") == "3mbd3542kc24t") // 2026-01-01
        #expect(Self.key(milliseconds: 1_657_274_400_250, "/blog/caf%C3%A9/") == "3j5d33ysb5iyq") // 2022-07-08T10:00:00.250Z
        #expect(Self.key(milliseconds: -14_182_980_000, "/moon/") == "2222222223jzg") // 1969-07-20T20:17Z
    }

    @Test("the publication's key is a part of each document's key")
    func records() {
        func entry(_ path: String, milliseconds: Double?) -> StandardSiteDocumentPlan.Entry {
            .init(
                sourceFile: "src/content/entry.md", path: path, title: "Hello", description: nil, tags: [],
                publishedAt: milliseconds.map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date(),
                isDated: milliseconds != nil, updatedAt: nil, textContent: "")
        }
        let note = entry("/notes/hello/", milliseconds: 1_767_225_600_000) // 2026-01-01
        let event = entry("/events/hello-event/", milliseconds: nil)

        let own = StandardSitePublishCommand.publicationKey(siteID: Self.site, config: "ATPROTO_SITE_ID=\(Self.site)\n")
        #expect(own == "2xewzdeb5bjyt")
        #expect(StandardSitePublishCommand.documentKey(publicationKey: own, entry: note) == "3mbd3542kroes")
        #expect(StandardSitePublishCommand.documentKey(publicationKey: own, entry: event) == "2uukhox2e2spp")

        // The key of a record that the site had before it came to Anglesite.
        let earlier = StandardSitePublishCommand.publicationKey(siteID: Self.site, config: "ATPROTO_SITE_ID=3lwafzkjqm25s\n")
        #expect(earlier == "3lwafzkjqm25s")
        #expect(StandardSitePublishCommand.documentKey(publicationKey: earlier, entry: note) == "3mbd3542knjsl")
        #expect(StandardSitePublishCommand.documentKey(publicationKey: earlier, entry: event) == "236l3dlo7c7fm")
    }

    @Test("every key is a TID, and no two are equal")
    func format() {
        var keys = (0..<2000).map { ATProtoRecordKey.make(seed: "site-1\n/events/\($0)/") }
        keys += [Date.distantPast, .distantFuture, .now].map { ATProtoRecordKey.make(date: $0, seed: "/a/") }
        for key in keys { #expect(key.wholeMatch(of: #/[234567a-j][234567a-z]{12}/#) != nil, "\(key)") }
        #expect(Set(keys).count == keys.count)
    }

    @Test("a record's address has three parts")
    func address() throws {
        let address = try #require(ATProtoRecordAddress("at://did:plc:owner/site.standard.document/3abc"))
        #expect(address.account == "did:plc:owner")
        #expect(address.collection == "site.standard.document")
        #expect(address.key == "3abc")
        for other in ["", "at://did:plc:owner", "at://did:plc:owner/site.standard.document", "https://a.example/b/c"] {
            #expect(ATProtoRecordAddress(other) == nil, "\(other)")
        }
    }
}

@Suite("An older site's pages name the right record (#2819)")
struct StandardSiteLayoutMigrationTests {
    private typealias Migration = StandardSiteLayoutMigration
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    private static func read(_ path: String, in root: URL = template) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// `layout` as it was before #2819: with each edit undone.
    private static func older(_ layout: String, _ edits: [Migration.Edit]) -> String {
        edits.reduce(layout) { layout, edit in
            #expect(layout.components(separatedBy: edit.new).count == 2, "\(edit.new)")
            return layout.replacingOccurrences(of: edit.new, with: edit.old)
        }
    }

    /// The four layouts as they were, and the script that the sync brings.
    private static func olderFiles() throws -> [String: String] {
        var files = [
            Migration.baseLayoutPath: older(try read(Migration.baseLayoutPath), Migration.baseLayoutEdits),
            Migration.scriptPath: try read(Migration.scriptPath),
            ".site-config": "SECURITY_TXT_MODE=disabled\n",
        ]
        for (path, edit) in Migration.entryLayoutEdits { files[path] = older(try read(path), [edit]) }
        return files
    }

    private static let layouts = [Migration.baseLayoutPath] + Migration.entryLayoutEdits.map { $0.path }

    @Test("the edits give the template's own layouts, byte for byte, with every theme pack",
          arguments: ["", "packs/astropaper/", "packs/astroplate/", "packs/astrowind/", "packs/cactus/", "packs/starfolio/"])
    func matchesTemplate(pack: String) throws {
        let base = try Self.read(pack + Migration.baseLayoutPath)
        #expect(Migration.updating(Self.older(base, Migration.baseLayoutEdits), with: Migration.baseLayoutEdits) == base)
        for (path, edit) in Migration.entryLayoutEdits
        where FileManager.default.fileExists(atPath: Self.template.appendingPathComponent(pack + path).path) {
            let layout = try Self.read(pack + path)
            #expect(Migration.updating(Self.older(layout, [edit]), with: [edit]) == layout, "\(path)")
        }
    }

    @Test("opening an older site changes its layouts once")
    func opensOlderSite() async throws {
        let source = try writeSiteTree(prefix: "record-links-site", try Self.olderFiles())
        let template = try writeSiteTree(
            prefix: "record-links-template", [Migration.scriptPath: try Self.read(Migration.scriptPath)])
        let config = try writeSiteTree(prefix: "record-links-config", [:])
        defer { for url in [source, template, config] { try? FileManager.default.removeItem(at: url) } }
        func open() async -> ExistingSiteMigration.Report {
            await ExistingSiteMigration.runNoninteractively(
                sourceDirectory: source, configDirectory: config, templateDirectory: template,
                source: "test", logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" })
        }

        #expect(await Set(Self.layouts).isSubset(of: open().touchedPaths))
        for path in Self.layouts { #expect(try Self.read(path, in: source) == Self.read(path), "\(path)") }
        #expect(await Set(Self.layouts).isDisjoint(with: open().touchedPaths))
    }

    @Test("a layout of the owner's own stays as it is, and the others don't depend on it")
    func ownersOwnLayouts() throws {
        let hentry = "src/layouts/Hentry.astro"
        var files = try Self.olderFiles()
        files[hentry] = files[hentry]?.replacingOccurrences(of: "documentPath={Astro.url.pathname}", with: "documentPath={path}")
        let source = try writeSiteTree(prefix: "record-links-site", files)
        defer { try? FileManager.default.removeItem(at: source) }

        let outcome = Migration.apply(sourceDirectory: source, templateDirectory: Self.template)
        #expect(outcome == .init(changed: Self.layouts.filter { $0 != hentry }, left: [hentry]))
        #expect(try Self.read(hentry, in: source) == files[hentry])
    }

    @Test("no layout changes before the script, or when BaseLayout can't take the date or has no link",
          arguments: ["script", "base", "link"])
    func leavesTheRest(missing: String) throws {
        var files = try Self.olderFiles()
        let base = try #require(files[Migration.baseLayoutPath])
        switch missing {
        case "script": files[Migration.scriptPath] = "// older"
        case "base": files[Migration.baseLayoutPath] = base.replacingOccurrences(of: "  documentPath?: string;\n", with: "")
        default: files[Migration.baseLayoutPath] = base.replacingOccurrences(of: "standardSiteDocumentURI", with: "ownURI")
        }
        let source = try writeSiteTree(prefix: "record-links-site", files)
        defer { try? FileManager.default.removeItem(at: source) }

        let outcome = Migration.apply(sourceDirectory: source, templateDirectory: Self.template)
        #expect(outcome == .init(left: missing == "base" ? [Migration.baseLayoutPath] : []))
        for path in Self.layouts { #expect(try Self.read(path, in: source) == files[path], "\(path)") }
    }
}
