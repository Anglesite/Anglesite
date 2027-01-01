import Foundation
import Testing
@testable import AnglesiteCore

@Suite("The PNG copies of a site's drawings")
struct DrawingCopiesTests {
    private let site = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    /// The smallest picture that is a PNG.
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGBgAAAABQABh6FO1AAAAABJRU5ErkJggg==")!

    private func write(_ files: [String: Data]) throws {
        for (path, bytes) in files {
            let file = site.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file)
        }
    }

    private static func svg(_ color: String = "#111111") -> Data {
        Data(##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 450"><rect class="f-primary" fill="\##(color)" width="9" height="9"/></svg>"##.utf8)
    }

    @Test("a copy is made one time, and again when the drawing or the site's colors change")
    func needed() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        #expect(DrawingCopies.needed(siteDirectory: site).isEmpty)
        try write([
            "public/images/a.svg": Self.svg(), "public/images/theme/own.svg": Self.svg(), "public/images/photo.png": Self.png,
            "public/images/empty.svg": Data("<svg/>".utf8), "public/images/broken.svg": Data("<svg".utf8),
        ])
        let copy = try #require(DrawingCopies.needed(siteDirectory: site).first)
        #expect(DrawingCopies.needed(siteDirectory: site).count == 1)
        #expect(copy.path == "public/images/a.svg.png" && copy.size == CGSize(width: 1600, height: 900))

        try write([copy.path: try #require(copy.file(from: Self.png))])
        #expect(DrawingCopies.needed(siteDirectory: site).isEmpty)
        try write(["public/images/a.svg": Data(String(decoding: Self.svg(), as: UTF8.self).replacingOccurrences(of: "height=\"9\"", with: "height=\"8\"").utf8)])
        #expect(DrawingCopies.needed(siteDirectory: site).map(\.path) == [copy.path])
        try write(["public/images/a.svg": Self.svg(), DesignApplyService.globalCSSRelativePath: Data(":root { --color-primary: #123456; }".utf8)])
        #expect(try #require(DrawingCopies.needed(siteDirectory: site).first).svg.contains("#123456"))
    }

    @Test("a picture of the owner's with the same name stays")
    func ownersFile() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        try write(["public/images/a.svg": Self.svg(), "public/images/a.svg.png": Self.png, "public/images/b.svg.png": Self.png])
        #expect(DrawingCopies.needed(siteDirectory: site).isEmpty)
        #expect(DrawingCopies.unused(siteDirectory: site).isEmpty)
    }

    @Test("a copy goes with its drawing")
    func unused() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        try write(["public/images/a.svg": Self.svg()])
        let copy = try #require(DrawingCopies.needed(siteDirectory: site).first)
        try write([copy.path: try #require(copy.file(from: Self.png))])
        #expect(DrawingCopies.unused(siteDirectory: site).isEmpty)
        try FileManager.default.removeItem(at: site.appendingPathComponent("public/images/a.svg"))
        #expect(DrawingCopies.unused(siteDirectory: site) == [copy.path])
    }

    @Test("the note is a correct part of the PNG file, and the picture stays")
    func note() throws {
        let copy = DrawingCopies.Copy(path: "a", svg: "<svg/>", background: "#ffffff", size: CGSize(width: 1, height: 1))
        let file = try #require(copy.file(from: Self.png))
        #expect(DrawingCopies.stamp(of: file) == copy.stamp && DrawingCopies.stamp(of: Self.png) == nil)
        let note = file.count - Self.png.count
        #expect(file.prefix(33) + file.dropFirst(33 + note) == Self.png)
        // The known checksum of an empty last chunk shows that the sum is the one of PNG.
        #expect(DrawingCopies.chunk(Data("IEND".utf8)) == Self.png.suffix(12))
        #expect(copy.file(from: Data("GIF89a".utf8)) == nil)
    }

    @Test("a copy is large enough for a link preview, when the drawing's form lets it", arguments: [
        (CGSize(width: 800, height: 450), CGSize(width: 1600, height: 900)), (CGSize(width: 100, height: 100), CGSize(width: 1600, height: 1600)),
        (CGSize(width: 10, height: 1000), CGSize(width: 24, height: 2400)), (CGSize(width: 9000, height: 1), CGSize(width: 2400, height: 1)),
    ])
    func size(drawing: CGSize, copy: CGSize) {
        #expect(DrawingCopies.size(for: drawing) == copy)
    }

    @Test("services get the copy, and every other address stays")
    func picture() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        try write(["public/images/a.svg": Self.svg(), "public/images/a.svg.png": Self.png, "public/images/b.svg": Self.svg()])
        #expect(DrawingCopies.picture(for: "/images/a.svg", siteDirectory: site) == "/images/a.svg.png")
        for path in ["/images/b.svg", "/images/c.svg", "/images/a.svg.png", "https://example.com/a.svg", ""] {
            #expect(DrawingCopies.picture(for: path, siteDirectory: site) == path)
        }
        #expect(DrawingCopies.isCopy(site.appendingPathComponent("public/images/a.svg.png")))
        #expect(!DrawingCopies.isCopy(site.appendingPathComponent("public/images/c.svg.png")))
    }
}
