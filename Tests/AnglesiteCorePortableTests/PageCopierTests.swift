import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnglesiteCore

/// A copy of an old website that can stop and go on (#1615). All websites here are invented.
@Suite("Copying an old website")
struct PageCopierTests {
    /// A website in memory. `stopsAt` is a page that doesn't open the first time.
    private actor Reader: PageReading {
        private let pages: [String: PageCapture]
        private var stopsAt: String?
        private(set) var opened: [String] = []

        init(_ pages: [PageCapture], stopsAt: String? = nil) {
            self.pages = Dictionary(uniqueKeysWithValues: pages.map { (URL(string: $0.address)!.path, $0) })
            self.stopsAt = stopsAt
        }

        func read(_ page: URL) async throws -> PageCapture {
            if page.path == stopsAt {
                stopsAt = nil
                throw PageFinder.VisitError.robotCheck
            }
            opened.append(page.path)
            guard let capture = pages[page.path] else { throw PageFinder.VisitError.left(.noAnswer) }
            return capture
        }
    }

    private func page(_ path: String, links: [String] = [], isLocked: Bool = false) -> PageCapture {
        PageCapture(
            extraction: ExtractionRecord(title: path, markdown: "Words of \(path)"), address: "https://old.example" + path, links: links, isLocked: isLocked)
    }

    private func copier(in directory: URL, home: String = "https://old.example/") throws -> PageCopier {
        try PageCopier(
            website: OldWebsite(url: URL(string: home)!, host: .other), directory: directory,
            transport: { request, _ in (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!) },
            sleep: { _ in })
    }

    private func withDirectory(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("page-copier-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    @Test("Another run goes on where the first one stopped")
    func goOn() async throws {
        try await withDirectory { directory in
            let reader = Reader([page("/", links: ["/a", "/b", "/locked"]), page("/a"), page("/b"), page("/locked", isLocked: true)], stopsAt: "/b")
            let first = try copier(in: directory)
            #expect(try await first.run(reader: reader) == .robotCheck)
            #expect(await first.copiedSite().pages.map(\.extraction.title) == ["/", "/a"])

            let second = try copier(in: directory)
            #expect(await second.list.waitingCount == 2)
            #expect(try await second.run(reader: reader) == .finished)
            // The page with the check comes after the others.
            #expect(await reader.opened == ["/", "/a", "/locked", "/b"])
            let site = await second.copiedSite()
            #expect(site.pages.map(\.extraction.title) == ["/", "/a", "/b"])
            #expect(site.pages.allSatisfy { $0.links.isEmpty })
            #expect(await second.list.leftOut.mapValues(\.count) == [.locked: 1])

            // Another website in the same folder starts again.
            #expect(await (try copier(in: directory, home: "https://new.example/")).list.openedCount == 0)
        }
    }

    @Test("A list without its pages starts again")
    func lostPages() async throws {
        try await withDirectory { directory in
            let reader = Reader([page("/", links: ["/a"]), page("/a")])
            #expect(try await copier(in: directory).run(reader: reader) == .finished)
            try FileManager.default.removeItem(at: directory.appendingPathComponent("pages"))
            let second = try copier(in: directory)
            #expect(await second.list.openedCount == 0)
            #expect(try await second.run(reader: reader) == .finished)
            #expect(await second.copiedSite().pages.count == 2)
        }
    }

    @Test("It stops when a page can't be saved")
    func fullDisk() async throws {
        try await withDirectory { directory in
            let reader = Reader([page("/", links: ["/a"]), page("/a")])
            let copier = try copier(in: directory)
            // A folder with the name of the page's file.
            let file = directory.appendingPathComponent("pages/\(ImportSnapshot.htmlKey("/")).json/x")
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
            await #expect(throws: (any Error).self) { try await copier.run(reader: reader) }
            #expect(await reader.opened == ["/"])
        }
    }

    @Test("A host that names copying in its terms has no copy")
    func refused() throws {
        #expect(throws: PageFinder.Refusal.host(.wix)) {
            _ = try PageCopier(website: OldWebsite(url: URL(string: "https://old.example/")!, host: .wix), directory: FileManager.default.temporaryDirectory)
        }
    }

    @Test("A snapshot finds the same with an index")
    func index() {
        let asset = CapturedAsset(sourceURL: "https://old.example/a b.jpg", relativePath: "1")
        let capture = CapturedPage(url: "https://old.example/x/", extraction: ExtractionRecord(markdown: "1"))
        var snapshot = ImportSnapshot(siteURL: "", probes: SiteProbes(), pages: [capture, CapturedPage(url: "https://old.example/x", extraction: ExtractionRecord(markdown: "2"))], assets: [asset], conversions: [:])
        let indexed = snapshot.indexed()
        #expect(indexed == snapshot)
        for address in ["https://old.example/x", "https://old.example/x/#y", "https://old.example/z"] {
            #expect(indexed.page(forURL: address) == snapshot.page(forURL: address))
        }
        for address in ["https://old.example/a b.jpg", "https://old.example/a%20b.jpg", "https://old.example/c.jpg"] {
            #expect(indexed.asset(forURL: address) == snapshot.asset(forURL: address))
        }
        snapshot = indexed
        snapshot.assets = []
        #expect(snapshot.asset(forURL: asset.sourceURL) == nil)
    }
}
