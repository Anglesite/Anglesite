import Foundation
import Testing
@testable import AnglesiteShellCore

@Suite("The place of a window")
struct WindowPlacementTests {
    typealias Frame = WindowPlacement.Frame
    let screen = Frame(x: 0, y: 0, width: 1920, height: 1040)

    @Test("a first window is in the middle, larger on a screen with a larger scale")
    func first() {
        #expect(WindowPlacement.frame(saved: nil, others: [], on: screen, scale: 1)
            == Frame(x: 320, y: 110, width: 1280, height: 820))
        #expect(WindowPlacement.frame(saved: nil, others: [], on: Frame(x: 0, y: 0, width: 3840, height: 2080), scale: 2)
            == Frame(x: 640, y: 220, width: 2560, height: 1640))
    }

    @Test("a second window is not exactly on the first one")
    func cascade() {
        let first = WindowPlacement.frame(saved: nil, others: [], on: screen, scale: 1)
        let second = WindowPlacement.frame(saved: nil, others: [first], on: screen, scale: 1)
        #expect(second == Frame(x: first.x + 32, y: first.y + 32, width: first.width, height: first.height))
    }

    @Test("a window of a larger screen, or of one that is gone, comes back onto this one")
    func otherScreen() {
        let small = Frame(x: 100, y: 50, width: 1000, height: 700)
        #expect(WindowPlacement.frame(saved: Frame(x: 4000, y: -900, width: 2000, height: 1500), others: [], on: small, scale: 1)
            == Frame(x: 100, y: 50, width: 1000, height: 700))
        #expect(WindowPlacement.frame(saved: Frame(x: 200, y: 100, width: 10, height: 10), others: [], on: small, scale: 1)
            == Frame(x: 200, y: 100, width: 480, height: 360))
    }

    @Test("each site has its own place, also after a damaged file")
    func file() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("placements-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let placements = WindowPlacements(fileURL: url)
        #expect(placements.placement(for: "A") == nil)
        let a = WindowPlacement(frame: screen, isMaximized: true, showsPages: false, route: "/about/")
        let b = WindowPlacement(frame: screen)
        try placements.save(a, for: "A")
        try placements.save(b, for: "B")
        #expect(placements.placement(for: "A") == a)
        #expect(placements.placement(for: "B") == b)
        try Data("{".utf8).write(to: url)
        #expect(placements.placement(for: "A") == nil)
        try placements.save(b, for: "A")
        #expect(placements.placement(for: "A") == b)
    }
}
