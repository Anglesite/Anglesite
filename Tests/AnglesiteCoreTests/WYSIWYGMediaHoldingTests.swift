import Foundation
import Testing
@testable import AnglesiteCore

/// #2366 review: a chosen media file that no page uses any more must not be published, and must
/// come back when a page uses it again (Redo).
@Suite("WYSIWYGMediaHolding")
struct WYSIWYGMediaHoldingTests {
    /// `Site.anglesite/{Source,Config}`, with `Source/public/video/a.mp4` and an index page.
    struct Package {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var package: URL { root.appendingPathComponent("Site.anglesite", isDirectory: true) }
        var source: URL { package.appendingPathComponent("Source", isDirectory: true) }
        var published: URL { source.appendingPathComponent("public/video/a.mp4") }
        var held: URL { package.appendingPathComponent("Config/media-holding/video/a.mp4") }
        var page: URL { source.appendingPathComponent("src/pages/index.astro") }

        init(pageUsesFile: Bool) throws {
            let fm = FileManager.default
            try fm.createDirectory(at: published.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: page.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("video".utf8).write(to: published)
            try setPage(usesFile: pageUsesFile)
        }

        func setPage(usesFile: Bool) throws {
            let body = usesFile ? #"<VideoPlayer src="/video/a.mp4" />"# : "<p>No video here.</p>"
            try Data(body.utf8).write(to: page)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test("a file no page uses moves out of the published site, and back when a page uses it again")
    func holdsBackAndRestores() throws {
        let site = try Package(pageUsesFile: false)
        defer { site.remove() }

        let held = WYSIWYGMediaHolding.reconcile(paths: ["/video/a.mp4"], siteDirectory: site.source)
        #expect(held == [.heldBack(path: "/video/a.mp4")])
        #expect(!FileManager.default.fileExists(atPath: site.published.path))
        #expect(FileManager.default.fileExists(atPath: site.held.path))

        try site.setPage(usesFile: true)
        let restored = WYSIWYGMediaHolding.reconcile(paths: ["/video/a.mp4"], siteDirectory: site.source)
        #expect(restored == [.restored(path: "/video/a.mp4")])
        #expect(try String(contentsOf: site.published, encoding: .utf8) == "video")
        #expect(!FileManager.default.fileExists(atPath: site.held.path))
    }

    @Test("a file a page uses stays published")
    func usedFileStays() throws {
        let site = try Package(pageUsesFile: true)
        defer { site.remove() }

        #expect(WYSIWYGMediaHolding.reconcile(paths: ["/video/a.mp4"], siteDirectory: site.source).isEmpty)
        #expect(FileManager.default.fileExists(atPath: site.published.path))
    }

    @Test("the open page's live model counts as a use, even before the page file is written")
    func liveModelCounts() throws {
        let site = try Package(pageUsesFile: false)
        defer { site.remove() }

        let changes = WYSIWYGMediaHolding.reconcile(
            paths: ["/video/a.mp4"], siteDirectory: site.source, alsoReferenced: ["/video/a.mp4"])
        #expect(changes.isEmpty)
        #expect(FileManager.default.fileExists(atPath: site.published.path))
    }

    @Test("files it wasn't asked about are never touched")
    func untrackedFilesUntouched() throws {
        let site = try Package(pageUsesFile: false)
        defer { site.remove() }

        #expect(WYSIWYGMediaHolding.reconcile(paths: ["/video/other.mp4"], siteDirectory: site.source).isEmpty)
        #expect(FileManager.default.fileExists(atPath: site.published.path))
    }

    @Test("outside a package there is nowhere to hold files, so nothing moves")
    func noPackageNoMove() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("public/video/a.mp4")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("video".utf8).write(to: file)

        #expect(WYSIWYGMediaHolding.reconcile(paths: ["/video/a.mp4"], siteDirectory: root).isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("a path that leaves public/ is ignored")
    func escapingPathIgnored() throws {
        let site = try Package(pageUsesFile: false)
        defer { site.remove() }

        #expect(WYSIWYGMediaHolding.reconcile(paths: ["/../src/pages/index.astro"], siteDirectory: site.source).isEmpty)
        #expect(FileManager.default.fileExists(atPath: site.page.path))
    }
}
