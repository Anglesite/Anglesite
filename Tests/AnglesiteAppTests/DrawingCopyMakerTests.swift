import AppKit
import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("Making the PNG copies of drawings")
@MainActor
struct DrawingCopyMakerTests {
    @Test("the copy shows the drawing on the page's color, and goes into the site's history", .timeLimit(.minutes(1)))
    func make() async throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: site) }
        let images = site.appendingPathComponent("public/images")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 160 90"><rect width="80" height="90" fill="#ff0000"/></svg>"##
        try Data(svg.utf8).write(to: images.appendingPathComponent("a.svg"))

        let committed = Committed()
        await DrawingCopyMaker.update(siteDirectory: site) { _, paths, _ in
            await committed.add(paths)
            return nil
        }
        #expect(await committed.paths == ["public/images/a.svg.png"])
        #expect(DrawingCopies.needed(siteDirectory: site).isEmpty)
        let picture = try #require(NSBitmapImageRep(data: try Data(contentsOf: images.appendingPathComponent("a.svg.png"))))
        #expect(picture.pixelsWide == 1600 && picture.pixelsHigh == 900)
        let left = try #require(picture.colorAt(x: 400, y: 450)), right = try #require(picture.colorAt(x: 1200, y: 450))
        #expect(left.redComponent > 0.9 && left.greenComponent < 0.3)
        #expect(right.greenComponent > 0.8)
    }

    private actor Committed {
        var paths: [String] = []
        func add(_ new: [String]) { paths += new }
    }
}
