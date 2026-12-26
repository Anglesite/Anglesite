import Foundation
import Testing
import AnglesiteCore

/// #2831: the `/` menu's items, as `slash-menu.ts` reads them.
struct SlashMenuItemTests {
    @Test("an item is a block with no id, with everything the engine's BlockSpec needs")
    func encodesForTheEngine() throws {
        let item = WYSIWYGSlashMenuItem(
            id: "ul", title: "Bulleted List", keywords: ["bullets"], symbolName: "list.bullet",
            block: .init(kind: .element, componentName: "ul", children: [.init(kind: .text, componentName: "li")]))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = try String(decoding: encoder.encode(item), as: UTF8.self)
        let li = #"{"componentName":"li","kind":"text","props":{},"slots":{},"sourceSpan":[0,0]}"#
        let ul = #"{"children":[\#(li)],"componentName":"ul","kind":"element","props":{},"slots":{},"sourceSpan":[0,0]}"#
        #expect(json == #"{"block":\#(ul),"id":"ul","keywords":["bullets"],"symbolName":"list.bullet","title":"Bulleted List"}"#)
    }
}
