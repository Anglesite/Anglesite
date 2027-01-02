import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteBridgeCore
@testable import AnglesiteCore

/// The parts of the block editor that only the Mac app has. Its logic is tested in `AnglesiteBridgeCoreTests`.
@Suite("Block editor, Mac parts")
@MainActor
struct WYSIWYGMacPartsTests {
    @Test("a panel beside a text goes to the other side, or along, where the screen ends (#2831)")
    func floatingPanelStaysOnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 240, height: 200)
        func origin(_ side: WYSIWYGFloatingPanel.Side, x: CGFloat, y: CGFloat) -> CGPoint {
            WYSIWYGFloatingPanel.frame(size: size, side, text: CGRect(x: x, y: y, width: 40, height: 20), visible: screen).origin
        }
        #expect(origin(.below, x: 100, y: 400) == CGPoint(x: 100, y: 196))
        #expect(origin(.below, x: 100, y: 100) == CGPoint(x: 100, y: 124))
        #expect(origin(.above, x: 100, y: 400) == CGPoint(x: 100, y: 424))
        #expect(origin(.above, x: 900, y: 700) == CGPoint(x: 760, y: 496))
        // No room on either side: over the text, but all of it on the screen.
        let tall = WYSIWYGFloatingPanel.frame(
            size: CGSize(width: 240, height: 700), .above, text: CGRect(x: 100, y: 400, width: 40, height: 20), visible: screen)
        #expect(screen.contains(tall))
    }

    @Test("the text blocks and Image have a title, a symbol and other words that find them (#2831)")
    func slashMenuItems() {
        let items = WYSIWYGSlashMenuItems.textItems + [WYSIWYGSlashMenuItems.image]
        #expect(items.map(\.id) == ["p", "h2", "h3", "ul", "ol", "blockquote", "pre", "hr", "table", "math", "img"])
        for item in items {
            #expect(!item.title.isEmpty && !item.symbolName.isEmpty && !item.keywords.isEmpty, "\(item.id)")
        }
        #expect(WYSIWYGSlashMenuItems.pageItems.map(\.id) == ["p", "h2", "h3", "ul", "ol", "dl", "blockquote", "pre", "address", "hr", "table", "math"])
        #expect((WYSIWYGTextType.text + WYSIWYGTextType.lists).allSatisfy { WYSIWYGSlashMenuItems.title(of: $0) != $0 })
        // The words that these blocks had before still find them.
        let old = ["bul": "ul", "num": "ol", "quote": "blockquote", "code": "pre", "div": "hr", "sub": "h3", "dict": "dl"]
        for (query, id) in old {
            #expect(WYSIWYGSlashMenuItems.pageItems.matching(query).first?.id == id, "\(query)")
        }
        #expect(WYSIWYGSlashMenuItems.heading(5).block == .init(kind: .text, componentName: "h5"))
    }

    @Test("WYSIWYGEngineStrings has text for every entry (#2408)")
    func engineStringsTableIsComplete() {
        // The key set itself is checked against the engine by `strings.test.ts`; here, only that
        // every entry resolves to text (a missing catalog entry still yields its default).
        #expect(WYSIWYGEngineStrings.table.values.allSatisfy { !$0.isEmpty })
    }
}
