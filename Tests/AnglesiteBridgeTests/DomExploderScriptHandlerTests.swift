import Testing
import Foundation
@testable import AnglesiteBridge
import AnglesiteCore

/// The 3D DOM exploder's script handler (#1999): state messages reach the menu mirror, a pick
/// becomes one Debug Pane line, and a message it can't read is logged as dropped.
@MainActor
@Suite("DomExploderScriptHandler")
struct DomExploderScriptHandlerTests {
    @Test("a state message reaches onStateChange in order and logs nothing")
    func stateMessages() async {
        let logCenter = LogCenter()
        var states: [Bool] = []
        let handler = DomExploderScriptHandler(logCenter: logCenter) { states.append($0) }

        await handler.handle(body: ["type": "state", "open": true] as [String: Any])
        await handler.handle(body: ["type": "state", "open": false] as [String: Any])

        #expect(states == [true, false])
        #expect(await logCenter.snapshot().isEmpty)
    }

    @Test("a pick appends its finished line to the Debug Pane log")
    func pickMessage() async throws {
        let logCenter = LogCenter()
        var states: [Bool] = []
        let handler = DomExploderScriptHandler(logCenter: logCenter) { states.append($0) }
        let line = "exploder: main > div.card (depth 2, 312×88)"

        await handler.handle(body: ["type": "pick", "summary": ["line": line, "depth": 2] as [String: Any]] as [String: Any])

        let logged = try #require(await logCenter.snapshot().first)
        #expect(logged.source == DomExploderScriptHandler.logSource)
        #expect(logged.stream == .stdout)
        #expect(logged.text == line)
        #expect(states.isEmpty)
    }

    @Test("an unreadable message is logged as dropped")
    func droppedMessage() async throws {
        let logCenter = LogCenter()
        let handler = DomExploderScriptHandler(logCenter: logCenter)

        await handler.handle(body: ["type": "teleport"] as [String: Any])

        let logged = try #require(await logCenter.snapshot().first)
        #expect(logged.source == DomExploderScriptHandler.logSource)
        #expect(logged.stream == .stderr)
    }
}
