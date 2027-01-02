import Foundation
import Testing
@testable import AnglesiteCore

@Suite("An SVG file comes into the site")
struct SiteDrawingTests {
    private let site = FileManager.default.temporaryDirectory.appendingPathComponent("drawing-\(UUID().uuidString)")

    private func add(_ source: String) throws -> SiteDrawing? { try SiteDrawing.add(Data(source.utf8), siteDirectory: site) }

    @Test("The file is written without what isn't safe, and keeps the rest")
    func add() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        let drawing = try #require(try add(#"<svg xmlns="http://www.w3.org/2000/svg"><title>T</title><desc> A  hill </desc><path onclick="a()" d='M0 0'/></svg>"#))
        #expect(drawing.description == "A hill")
        #expect(drawing.removed == [.handler])
        #expect(SiteDrawing.isDrawing(drawing.assetPath))
        let file = WYSIWYGImageAssetIngestor.fileURL(forAssetPath: drawing.assetPath, siteDirectory: site)
        #expect(try String(contentsOf: file, encoding: .utf8) == #"<svg xmlns="http://www.w3.org/2000/svg"><title>T</title><desc> A  hill </desc><path d='M0 0'/></svg>"#)
    }

    @Test("A file that isn't an SVG writes nothing", arguments: ["", "text", "<html></html>", "<svg>"] as [String])
    func notSVG(source: String) throws {
        #expect(try add(source) == nil)
        #expect(!FileManager.default.fileExists(atPath: site.path))
    }

    @Test("The title is the description when there is no other, and a program's own name isn't")
    func descriptions() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        #expect(try add("<svg><title>A hill</title></svg>")?.description == "A hill")
        #expect(try add("<svg><title>A hill</title><desc>Created with Sketch.</desc></svg>")?.description == "A hill")
        #expect(try add("<svg><path/></svg>")?.description == "")
    }

    @Test("It is a Drawing block where the site has one, and a picture where not")
    func block() throws {
        defer { try? FileManager.default.removeItem(at: site) }
        let drawing = try #require(try add("<svg><desc>A hill</desc></svg>"))
        let manifest = BlockManifest(blocks: [.init(path: "src/components/Drawing.astro", componentName: "Drawing", name: "Drawing")])
        let image = WYSIWYGSlashMenuItem(id: "img", title: "Image", symbolName: "photo", block: .init(kind: .astro, componentName: "img"))
        let block = drawing.block(in: WYSIWYGBlockPalette.entries(text: [], image: image, manifest: manifest))
        #expect(block.manifestName == "Drawing")
        #expect(block.props == ["src": .string(drawing.assetPath), "description": .string("A hill")])
        let picture = drawing.block(in: [])
        #expect(picture.componentName == "img")
        #expect(picture.props == ["src": .string(drawing.assetPath), "alt": .string("A hill")])
        let other = SiteDrawing(assetPath: "/images/a.svg", description: "", removed: [])
        #expect(other.block(in: []).props == ["src": .string("/images/a.svg")])
    }

    @Test("A dropped file and a chosen file go the same way")
    func ingest() async throws {
        defer { try? FileManager.default.removeItem(at: site) }
        let svg = Data("<svg><path/></svg>".utf8)
        #expect(try WYSIWYGImageAssetIngestor.ingest(bytes: svg, siteDirectory: site, logCenter: LogCenter())?.hasSuffix(".svg") == true)
        #expect(WYSIWYGMediaFileKind.image.accepts(fileNamed: "Stand.SVG"))
    }

    @Test("A drawing of the site opens again, and nothing outside of the site does")
    func open() throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: site) }
        let bytes = Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9"><script>a()</script><circle r="4"/></svg>"#.utf8)
        let path = try #require(try SiteDrawing.add(bytes, siteDirectory: site)).assetPath
        #expect(SiteDrawing.open(path, siteDirectory: site)?.parts.map(\.kind) == [.circle])
        try bytes.write(to: site.appendingPathComponent("outside.svg"))
        for other in ["/images/none.svg", "/../outside.svg", "https://example.com/a.svg", ""] {
            #expect(SiteDrawing.open(other, siteDirectory: site) == nil)
        }
    }
}
