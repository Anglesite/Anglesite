import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnglesiteCore

/// The PDFs, the other files and the pictures that an import brings from the old site (#1615).
@Suite("Import of files and pictures")
struct ImportFilesTests {
    private static let site = "https://www.old.example"
    private static let pdf = Data("%PDF-1.7 menu".utf8)
    private static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])

    @Test("The links to files and large pictures on the old site, each with its complete address")
    func links() {
        let result = ImportedFile.links(
            in: """
            [Menu](/s/Spring%20Menu.pdf "Our menu") and [again](https://old.example/s/Spring%20Menu.pdf).
            [![Pot](https://old.example/u/pot-300x200.jpg)](https://old.example/u/pot.jpg)
            [Notes](https://old.example/u/notes\\(1\\).DOCX) [Film](/u/kiln.mov) [Page](/about) [Other](https://else.example/x.pdf)
            [CDN](https://static1.squarespace.com/static/a/b.pdf) ![Far](https://else.example/far.png)
            """,
            images: ["https://old.example/u/pot-300x200.jpg", "https://else.example/far.png"], siteURL: Self.site)
        #expect(result.files == [
            "https://www.old.example/s/Spring%20Menu.pdf", "https://old.example/s/Spring%20Menu.pdf",
            "https://old.example/u/notes%281%29.DOCX", "https://www.old.example/u/kiln.mov", "https://static1.squarespace.com/static/a/b.pdf",
        ])
        #expect(result.images == ["https://old.example/u/pot-300x200.jpg", "https://else.example/far.png", "https://old.example/u/pot.jpg"])
        #expect(result.text.contains(#"[Menu](https://www.old.example/s/Spring%20Menu.pdf "Our menu")"#))
        #expect(result.text.contains("[Notes](https://old.example/u/notes%281%29.DOCX)"))
        #expect(result.text.contains("[Page](/about) [Other](https://else.example/x.pdf)"))
    }

    @Test("A picture that can't come over isn't also a file, and a place in a PDF stays in the link")
    func picturesAndPlaces() {
        let result = ImportedFile.links(
            in: "![Logo](https://old.example/logo.svg) [Prices](/s/menu.pdf#page=3) [Menu](/s/menu.pdf)",
            images: ["https://old.example/logo.svg"], siteURL: Self.site)
        #expect(result.images == ["https://old.example/logo.svg"])
        #expect(result.files == ["https://www.old.example/s/menu.pdf"])
        #expect(result.text == "![Logo](https://old.example/logo.svg) [Prices](https://www.old.example/s/menu.pdf#page=3) [Menu](https://www.old.example/s/menu.pdf)")
        #expect(ImportedFile.canComeOver("https://old.example/a.PDF?x=1") && !ImportedFile.canComeOver("https://old.example/kiln.mov"))
    }

    @Test("A name with other letters and signs keeps its address too", arguments: [
        "Men%C3%BC.pdf", "Menu%20%281%29.pdf", "Tom%27s%20%26%20Ada.pdf",
    ])
    func names(name: String) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = try install(Self.pdf, "https://old.example/s/\(name)", in: folder)
        #expect(kept.path == "public/s/" + name.removingPercentEncoding!)
        #expect(kept.address.removingPercentEncoding == "/s/" + name.removingPercentEncoding!)
        #expect(!kept.address.contains("(") && !kept.address.contains(" "))
    }

    private func install(_ bytes: Data, _ address: String, in folder: URL) throws -> (path: String, address: String) {
        try ImportedFile.install(bytes, from: address, siteURL: Self.site, siteDirectory: folder)
    }

    @Test("A file keeps its address on the old site's domain, and gets a new one from another domain")
    func addresses() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = try install(Self.pdf, "https://old.example/s/Spring%20Menu.pdf?x=1", in: folder)
        #expect(kept == ("public/s/Spring Menu.pdf", "/s/Spring%20Menu.pdf"))
        #expect(try Data(contentsOf: folder.appendingPathComponent(kept.path)) == Self.pdf)
        #expect(try install(Self.pdf, "https://old.example/s/Spring%20Menu.pdf", in: folder) == kept)
        #expect(try install(Self.pdf, "https://static1.squarespace.com/a/Prices%202024.pdf", in: folder).address == "/files/prices-2024.pdf")
        #expect(try install(Self.pdf + Data([1]), "https://static1.squarespace.com/b/prices_2024.pdf", in: folder).address == "/files/prices-2024-2.pdf")
        // A name that could leave the folder, or that a server treats in its own way.
        for address in ["https://old.example/a/..%2F..%2Fx.pdf", "https://old.example/.well-known/x.pdf", "https://old.example/_headers/x.pdf"] {
            #expect(try install(Self.pdf, address, in: folder).path.hasPrefix("public/files/"))
        }
    }

    @Test("A file that isn't what its name says, is too large or is of another kind stays behind", arguments: [
        ("menu.pdf", Data("<!doctype html>Not found".utf8)), ("film.mov", Data("anything".utf8)),
        ("letter.docx", Data("%PDF-1.7".utf8)), ("large.pdf", pdf + Data(count: ImportedFile.maximumBytes)),
    ])
    func refused(name: String, bytes: Data) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(throws: ImportedFile.Refusal.self) { try install(bytes, "https://old.example/\(name)", in: folder) }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("The import writes the files and the changed links, and the report says what came and what didn't")
    func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in ["Source", "Config", "assets"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Self.pdf.write(to: root.appendingPathComponent("assets/1"))
        let menu = "https://old.example/s/menu.pdf", gone = "https://old.example/s/gone.pdf", film = "https://old.example/kiln.mov"
        let item = ImportItem(
            sourceURL: "https://old.example/visit", title: "Visit", markdown: "# Visit\n\n[Menu](\(menu)#page=3) [Gone](\(gone)) [Film](\(film))",
            rung: .wxr, hint: .wpPage, files: [menu, gone, film])
        let report = try ImportTransform.run(
            resolved: ResolvedContent(items: [item], homepage: nil, skippedURLs: [], problems: []),
            assets: [CapturedAsset(sourceURL: menu, relativePath: "1")], assetsDirectory: root.appendingPathComponent("assets"),
            siteURL: Self.site, downloadProblems: [ImportProblem(sourceURL: gone, message: "Download failed (status 404)", kind: .fileNotCopied)],
            sourceDirectory: root.appendingPathComponent("Source"), configDirectory: root.appendingPathComponent("Config"),
            now: .distantPast, onStep: { _ in })
        let page = try String(contentsOf: root.appendingPathComponent("Source/src/pages/visit.md"), encoding: .utf8)
        #expect(page.hasSuffix("[Menu](/s/menu.pdf#page=3) [Gone](\(gone)) [Film](\(film))"))
        #expect(report.installedFilePaths == ["public/s/menu.pdf"])
        #expect(report.writeProblems.map(\.sourceURL) == [gone, film])
        let summary = ImportSummaryModel(report: report)
        #expect(summary.countLines == ["1 page", "1 file"])
        #expect(summary.notSaved.files == 2 && !summary.notSaved.isEmpty)
        #expect(summary.attentionLine == nil)
        #expect(summary.problemDetail?.contains("status 404") == true)
        #expect(summary.problemDetail?.contains("files of this kind") == true)
    }

    @Test("Each picture is made ready before it goes into the site")
    func pictures() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let addresses = ["large", "small", "secret"].map { "https://old.example/\($0).jpg" }
        for name in ["large", "small", "secret"] { try Data(name.utf8).write(to: root.appendingPathComponent(name)) }
        let snapshot = ImportSnapshot(
            siteURL: Self.site, probes: SiteProbes(), pages: [],
            assets: addresses.map { CapturedAsset(sourceURL: $0, relativePath: URL(string: $0)!.deletingPathExtension().lastPathComponent) },
            conversions: [:])
        let result = AssetLocalizer.localize(
            markdown: addresses.map { "![](\($0))" }.joined(), imageURLs: addresses, itemSlug: "a",
            snapshot: snapshot, snapshotDirectory: root, siteDirectory: root,
            prepare: { $0 == Data("secret".utf8) ? .refused("no") : .ready(Self.jpeg, madeSmaller: $0 == Data("large".utf8)) })
        #expect(result.markdown == "![](/images/link-a-1.jpg)![](/images/link-a-2.jpg)![](https://old.example/secret.jpg)")
        #expect(result.madeSmaller == 1)
        #expect(result.problems.map(\.kind) == [.imageNotCopied])
        #expect(try Data(contentsOf: root.appendingPathComponent("public/images/link-a-1.jpg")) == Self.jpeg)
    }

    @Test("A post with a password doesn't bring its files")
    func password() async throws {
        struct Converter: ImportHTMLConverter {
            func convert(html: String) async -> (markdown: String, images: [String]) { (html, []) }
        }
        let entry = WXREntry(
            title: "P", link: "https://old.example/p", postType: "post", status: "publish", published: nil,
            contentEncoded: "[Menu](https://old.example/s/menu.pdf)", excerptEncoded: nil, hasPassword: true)
        let file = (channel: WXRChannel(title: nil, link: Self.site), entries: [entry])
        #expect(await WXRRung.items(from: [file], convert: Converter()).items.map(\.files) == [[]])
    }

    @Test("A download follows a redirect to a public address only", arguments: [
        ("https://cdn.example/menu.pdf", true), ("http://127.0.0.1/admin", false), ("http://192.168.1.1/", false), ("file:///etc/passwd", false),
    ])
    func redirects(address: String, isFollowed: Bool) async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let start = try #require(URL(string: "https://old.example/s/menu.pdf")), next = try #require(URL(string: address))
        let response = try #require(HTTPURLResponse(url: start, statusCode: 302, httpVersion: nil, headerFields: nil))
        let followed = await withCheckedContinuation { continuation in
            WXRAssetDownloader.SafeRedirects().urlSession(
                session, task: session.dataTask(with: start), willPerformHTTPRedirection: response,
                newRequest: URLRequest(url: next)) { continuation.resume(returning: $0 != nil) }
        }
        #expect(followed == isFollowed)
    }
}
