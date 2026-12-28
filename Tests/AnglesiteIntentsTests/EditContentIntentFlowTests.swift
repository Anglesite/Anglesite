import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteIntents

@Suite("EditContentIntent interpret→dry-run→confirm→apply")
struct EditContentIntentFlowTests {
    // Router that returns a preview for dry-run calls and an applied reply for real calls,
    // recording each so tests can assert how many of each happened.
    actor PhaseRouter: EditRouter {
        private(set) var dryRuns = 0
        private(set) var applies = 0
        func apply(_ m: EditMessage) async -> EditReply {
            if m.dryRun {
                dryRuns += 1
                return EditReply(id: m.id, status: .preview, message: nil, before: "old", after: "new", op: m.op)
            }
            applies += 1
            return EditReply(id: m.id, status: .applied, message: nil, file: "src/pages/about.astro")
        }
    }

    struct StubInterpreter: EditInterpreting {
        let edit: InterpretedEdit
        func interpret(instruction: String, element: InterpretedElementContext) async throws -> InterpretedEdit {
            edit
        }
    }

    struct FailingInterpreter: EditInterpreting {
        func interpret(instruction: String, element: InterpretedElementContext) async throws -> InterpretedEdit {
            throw EditInterpretationError.unavailable("no AI")
        }
    }

    static func textEdit() -> InterpretedEdit {
        InterpretedEdit(kind: .text, newText: "new", attributeName: nil, attributeValue: nil,
                        styleProperty: nil, styleValue: nil, summary: "s")
    }

    static func fixtureIntent() -> EditContentIntent {
        let i = EditContentIntent()
        i.element = ElementEntity(
            id: "s:element:1",
            displayName: "h1 \u{2014} Hi",
            siteID: "s",
            selector: #"{"tag":"h1","classes":[],"nthChild":1,"textContent":"Hi"}"#,
            pagePath: "/about/"
        )
        i.instruction = "make it shorter"
        return i
    }

    static func bridge(_ router: EditRouter) -> IntentEditBridge {
        IntentEditBridge(routerProvider: { _ in router }, makeID: { "fixed" })
    }

    @Test("confirm path: one dry-run then one apply")
    func confirmPath() async throws {
        let r = PhaseRouter()
        try await IntentEditBridgeOverride.$scoped.withValue(Self.bridge(r)) {
            try await EditInterpreterOverride.$scoped.withValue(StubInterpreter(edit: Self.textEdit())) {
                try await ConfirmationOverride.$scoped.withValue(.confirm) {
                    _ = try await Self.fixtureIntent().perform()
                }
            }
        }
        #expect(await r.dryRuns == 1)
        #expect(await r.applies == 1)
    }

    @Test("the interpreter gets all the words of the selected element, not the selector's short hint")
    func wholeText() async throws {
        actor TextInterpreter: EditInterpreting {
            private(set) var text: String?
            func interpret(instruction: String, element: InterpretedElementContext) async throws -> InterpretedEdit {
                text = element.currentText
                return EditContentIntentFlowTests.textEdit()
            }
        }
        let interpreter = TextInterpreter()
        let intent = Self.fixtureIntent()
        intent.element = ElementEntity(
            id: "s:element:1", displayName: "p \u{2014} Hi", siteID: "s", selector: intent.element.selector,
            pagePath: "/about/", text: "Hi, and welcome to the bakery.")
        try await IntentEditBridgeOverride.$scoped.withValue(Self.bridge(PhaseRouter())) {
            try await EditInterpreterOverride.$scoped.withValue(interpreter) {
                try await ConfirmationOverride.$scoped.withValue(.decline) {
                    _ = try await intent.perform()
                }
            }
        }
        #expect(await interpreter.text == "Hi, and welcome to the bakery.")
    }

    @Test("an attribute change doesn't name the element's words, which the site would replace")
    func attributeLeavesTextOut() async throws {
        actor SelectorRouter: EditRouter {
            private(set) var selectors: [JSONValue?] = []
            func apply(_ m: EditMessage) async -> EditReply {
                selectors.append(m.selector)
                return EditReply(id: m.id, status: m.dryRun ? .preview : .applied, message: nil)
            }
        }
        let router = SelectorRouter()
        let edit = InterpretedEdit(
            kind: .attribute, newText: nil, attributeName: "href", attributeValue: "/menu", styleProperty: nil,
            styleValue: nil, summary: "s")
        try await IntentEditBridgeOverride.$scoped.withValue(Self.bridge(router)) {
            try await EditInterpreterOverride.$scoped.withValue(StubInterpreter(edit: edit)) {
                try await ConfirmationOverride.$scoped.withValue(.confirm) {
                    _ = try await Self.fixtureIntent().perform()
                }
            }
        }
        let expected = JSONValue.object(["tag": .string("h1"), "classes": .array([]), "nthChild": .int(1)])
        #expect(await router.selectors == [expected, expected])
    }

    @Test("decline path: dry-run happens, apply never does")
    func declinePath() async throws {
        let r = PhaseRouter()
        try await IntentEditBridgeOverride.$scoped.withValue(Self.bridge(r)) {
            try await EditInterpreterOverride.$scoped.withValue(StubInterpreter(edit: Self.textEdit())) {
                try await ConfirmationOverride.$scoped.withValue(.decline) {
                    _ = try await Self.fixtureIntent().perform()
                }
            }
        }
        #expect(await r.dryRuns == 1)
        #expect(await r.applies == 0, "a declined edit must never apply")
    }

    @Test("unavailable interpreter: graceful dialog, zero router calls")
    func unavailable() async throws {
        let r = PhaseRouter()
        try await IntentEditBridgeOverride.$scoped.withValue(Self.bridge(r)) {
            try await EditInterpreterOverride.$scoped.withValue(FailingInterpreter()) {
                try await ConfirmationOverride.$scoped.withValue(.confirm) {
                    _ = try await Self.fixtureIntent().perform()
                }
            }
        }
        #expect(await r.dryRuns == 0)
        #expect(await r.applies == 0)
    }

    @Test("dry-run refusal: relayed, no apply")
    func dryRunRefusal() async throws {
        actor RefusingRouter: EditRouter {
            private(set) var applies = 0
            func apply(_ m: EditMessage) async -> EditReply {
                if m.dryRun { return EditReply(id: m.id, status: .failed, message: "no-match") }
                applies += 1
                return EditReply(id: m.id, status: .applied, message: nil)
            }
        }
        let r = RefusingRouter()
        try await IntentEditBridgeOverride.$scoped.withValue(Self.bridge(r)) {
            try await EditInterpreterOverride.$scoped.withValue(StubInterpreter(edit: Self.textEdit())) {
                try await ConfirmationOverride.$scoped.withValue(.confirm) {
                    _ = try await Self.fixtureIntent().perform()
                }
            }
        }
        #expect(await r.applies == 0, "a refused dry-run must not apply")
    }

    @Test("a failed dry-run and a failed apply send the technical text to the Debug pane (#2471 review)")
    func failuresAreLogged() async throws {
        actor FailingRouter: EditRouter {
            let failDryRun: Bool
            init(failDryRun: Bool) { self.failDryRun = failDryRun }
            func apply(_ m: EditMessage) async -> EditReply {
                if m.dryRun {
                    return failDryRun
                        ? EditReply(id: m.id, status: .failed, message: "dry-run boom", reason: "no-match")
                        : EditReply(id: m.id, status: .preview, message: nil, before: "old", after: "new", op: m.op)
                }
                return EditReply(id: m.id, status: .failed, message: "apply boom", reason: "unreachable")
            }
        }
        for failDryRun in [true, false] {
            let siteID = "log-\(UUID().uuidString)"
            let intent = Self.fixtureIntent()
            intent.element = ElementEntity(
                id: "\(siteID):element:1", displayName: "h1 \u{2014} Hi", siteID: siteID,
                selector: #"{"tag":"h1","classes":[],"nthChild":1,"textContent":"Hi"}"#, pagePath: "/about/")
            try await IntentEditBridgeOverride.$scoped.withValue(Self.bridge(FailingRouter(failDryRun: failDryRun))) {
                try await EditInterpreterOverride.$scoped.withValue(StubInterpreter(edit: Self.textEdit())) {
                    try await ConfirmationOverride.$scoped.withValue(.confirm) {
                        _ = try await intent.perform()
                    }
                }
            }
            let lines = await LogCenter.shared.snapshot().filter { $0.source == "shortcuts:\(siteID)" }
            let expected = failDryRun ? "dry-run boom" : "apply boom"
            #expect(lines.contains { $0.text.contains(expected) }, "no Debug-pane line for \(expected)")
        }
    }
}
