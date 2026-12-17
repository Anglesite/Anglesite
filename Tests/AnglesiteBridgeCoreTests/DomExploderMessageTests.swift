import Testing
import Foundation
@testable import AnglesiteBridgeCore

@Suite("DomExploderMessage")
struct DomExploderMessageTests {
    @Test("the namespace matches the one stage.ts posts to")
    func namespace() {
        #expect(DomExploderMessage.scriptMessageNamespace == "domExploder")
    }

    @Test("decodes open and closed state messages")
    func decodesState() {
        #expect(DomExploderMessage(body: ["type": "state", "open": true] as [String: Any]) == .state(open: true))
        #expect(DomExploderMessage(body: ["type": "state", "open": false] as [String: Any]) == .state(open: false))
    }

    @Test("decodes a pick into its finished Debug Pane line and ignores the other fields")
    func decodesPick() {
        let line = "exploder: main > section:nth-child(2) > div.card (depth 4, 312×88, overflow:hidden)"
        let body: [String: Any] = [
            "type": "pick",
            "summary": [
                "path": "main > section:nth-child(2) > div.card",
                "tag": "div",
                "classes": ["card"],
                "depth": 4,
                "width": 312,
                "height": 88,
                "flags": ["clips": true, "overflow": "hidden", "position": "static", "startsStackingContext": false] as [String: Any],
                "line": line,
            ] as [String: Any],
        ]
        #expect(DomExploderMessage(body: body) == .pick(line: line))
    }

    @Test("an unknown or malformed message decodes to nil")
    func rejectsOtherShapes() {
        #expect(DomExploderMessage(body: nil) == nil)
        #expect(DomExploderMessage(body: NSNull()) == nil)
        #expect(DomExploderMessage(body: "state") == nil)
        #expect(DomExploderMessage(body: ["open": true] as [String: Any]) == nil)
        #expect(DomExploderMessage(body: ["type": "other"] as [String: Any]) == nil)
        #expect(DomExploderMessage(body: ["type": "state"] as [String: Any]) == nil)
        #expect(DomExploderMessage(body: ["type": "state", "open": "yes"] as [String: Any]) == nil)
        #expect(DomExploderMessage(body: ["type": "pick"] as [String: Any]) == nil)
        #expect(DomExploderMessage(body: ["type": "pick", "summary": ["path": "main"]] as [String: Any]) == nil)
        #expect(DomExploderMessage(body: ["type": "pick", "summary": ["line": ""]] as [String: Any]) == nil)
    }
}
