import Testing
import Foundation
import AppIntents
@testable import AnglesiteCore
@testable import AnglesiteIntents

/// Covers `EditContentIntent` (B.5 / #149) and the new `ContentDialogs.edit*` helpers.
///
/// The intent tests verify that `perform()` (a) decodes the entity's stored selector, (b) builds
/// the right `EditMessage`, and (c) routes it through `IntentEditBridge` for the entity's siteID.
/// Dialog wording is covered exhaustively in the separate `ContentDialogs.edit*` suite below —
/// `IntentResult & ProvidesDialog`'s underlying value is opaque, so reaching into it from a test
/// is fragile; testing the pure dialog helpers directly is the same coverage without that fragility.
extension AppIntentsTests {

    @Suite("EditContentIntent", .serialized)
    struct EditContentIntentTests {
        /// Returns a minimal text edit so `perform()` advances past the interpreter to the bridge.
        struct PassthroughInterpreter: EditInterpreting {
            func interpret(instruction: String, element: InterpretedElementContext) async throws -> InterpretedEdit {
                InterpretedEdit(kind: .text, newText: "stub", attributeName: nil, attributeValue: nil,
                                styleProperty: nil, styleValue: nil, summary: "stub edit")
            }
        }

        actor RecordingRouter: EditRouter {
            private(set) var received: [EditMessage] = []
            let reply: EditReply
            init(reply: EditReply) { self.reply = reply }
            func apply(_ message: EditMessage) async -> EditReply {
                received.append(message)
                return reply
            }
        }

        private static func fixture(
            siteID: String = "s1",
            displayName: String = "h1 \u{2014} Welcome",
            pagePath: String = "/about/",
            selectorTag: String = "H1"
        ) -> ElementEntity {
            let selector: JSONValue = .object([
                "tag": .string(selectorTag),
                "classes": .array([]),
                "nthChild": .int(1),
            ])
            return ElementEntity(
                id: ElementEntity.makeID(siteID: siteID, elementID: "v-1"),
                displayName: displayName,
                siteID: siteID,
                selector: ElementEntity.encodeSelector(selector),
                pagePath: pagePath
            )
        }

        private static func bridge(
            router: EditRouter,
            id: String = "fixed"
        ) -> IntentEditBridge {
            IntentEditBridge(routerProvider: { _ in router }, makeID: { id })
        }

        @Test("perform builds an EditMessage from the entity + instruction")
        func perform_buildsEditMessage() async throws {
            let router = RecordingRouter(reply: EditReply(
                id: "fixed", status: .applied, message: nil, file: "src/pages/about.astro"
            ))
            let intent = EditContentIntent()
            intent.element = Self.fixture()
            intent.instruction = "make it bigger"

            try await EditInterpreterOverride.$scoped.withValue(PassthroughInterpreter()) {
                try await IntentEditBridgeOverride.$scoped.withValue(Self.bridge(router: router)) {
                    _ = try await intent.perform()
                }
            }
            let captured = await router.received
            #expect(captured.count == 1)
            let msg = captured[0]
            #expect(msg.path == "/about/")
            #expect(msg.op == "replace-text")
            #expect(msg.value == .string("stub"))  // PassthroughInterpreter's fixed payload
            guard case .object(let dict) = msg.selector else {
                Issue.record("expected .object selector")
                return
            }
            #expect(dict["tag"] == .string("H1"))
        }

        @Test("perform reaches the bridge for any reply status")
        func perform_routesForAllReplyStatuses() async throws {
            for status: EditReply.Status in [.applied, .failed, .ambiguous] {
                let router = RecordingRouter(reply: EditReply(
                    id: "fixed", status: status, message: "msg"
                ))
                let intent = EditContentIntent()
                intent.element = Self.fixture()
                intent.instruction = "change it"
                try await EditInterpreterOverride.$scoped.withValue(PassthroughInterpreter()) {
                    try await IntentEditBridgeOverride.$scoped.withValue(Self.bridge(router: router)) {
                        _ = try await intent.perform()
                    }
                }
                #expect(await router.received.count == 1, "status \(status) didn't reach the router")
            }
        }

        @Test("perform skips the bridge for an unparseable selector")
        func perform_invalidSelectorSkipsBridge() async throws {
            let element = ElementEntity(
                id: "s1:element:v-9",
                displayName: "button \u{2014} Go",
                siteID: "s1",
                selector: "not json at all",
                pagePath: "/contact/"
            )
            let router = RecordingRouter(reply: EditReply(id: "fixed", status: .applied, message: nil))
            let intent = EditContentIntent()
            intent.element = element
            intent.instruction = "submit it"

            try await EditInterpreterOverride.$scoped.withValue(PassthroughInterpreter()) {
                try await IntentEditBridgeOverride.$scoped.withValue(Self.bridge(router: router)) {
                    _ = try await intent.perform()
                }
            }
            #expect(await router.received.isEmpty, "bridge must not be called when selector won't decode")
        }

        @Test("perform skips the confirmation gate and routes under test scope")
        func perform_confirmationGateSkippedUnderTestScope() async throws {
            let router = RecordingRouter(reply: EditReply(
                id: "fixed", status: .applied, message: nil, file: "src/pages/about.astro"
            ))
            let intent = EditContentIntent()
            intent.element = Self.fixture()
            intent.instruction = "make it shorter"

            // IntentEditBridgeOverride.scoped is set, so the confirmation prompt is skipped
            // (it has no UI surface in tests) and the edit routes as before.
            try await EditInterpreterOverride.$scoped.withValue(PassthroughInterpreter()) {
                try await IntentEditBridgeOverride.$scoped.withValue(Self.bridge(router: router)) {
                    _ = try await intent.perform()
                }
            }
            #expect(await router.received.count == 1, "test-scoped edit must route past the confirmation gate")
        }

        @Test("perform routes per the element's siteID, not a global default")
        func perform_routesPerElementSiteID() async throws {
            actor SpyProvider {
                private(set) var lastAsked: String?
                func record(_ siteID: String) { lastAsked = siteID }
            }
            let spy = SpyProvider()
            let stubRouter = RecordingRouter(reply: EditReply(id: "fixed", status: .applied, message: nil))
            let bridge = IntentEditBridge(
                routerProvider: { siteID in
                    await spy.record(siteID)
                    return stubRouter
                },
                makeID: { "fixed" }
            )
            let intent = EditContentIntent()
            intent.element = Self.fixture(siteID: "/Users/x/Sites/beta")
            intent.instruction = "do the thing"

            try await EditInterpreterOverride.$scoped.withValue(PassthroughInterpreter()) {
                try await IntentEditBridgeOverride.$scoped.withValue(bridge) {
                    _ = try await intent.perform()
                }
            }
            #expect(await spy.lastAsked == "/Users/x/Sites/beta")
        }
    }

    @Suite("ContentDialogs.edit*", .serialized)
    struct ContentEditDialogTests {
        @Test("editApplied names the page, not its file (#2756)") func editApplied_namesThePage() {
            #expect(ContentDialogs.editApplied(displayName: "h1 \u{2014} Hi", page: "the page “About”")
                    == "Edited h1 \u{2014} Hi on the page “About”.")
        }

        @Test("pageName gives the title for an address and for a file")
        func pageName_givesTheTitle() {
            let now = Date(timeIntervalSince1970: 0)
            func page(_ route: String, _ file: String, _ title: String?) -> SiteContentGraph.Page {
                .init(id: "s:page:\(route)", siteID: "s", route: route, filePath: file, title: title, lastModified: now)
            }
            let pages = [
                page("/", "src/pages/index.astro", "Harbor Bakery"),
                page("/about", "src/pages/about.astro", "About"),
                page("/menu", "src/pages/menu.astro", nil),
            ]
            let posts = [SiteContentGraph.Post(
                id: "s:post:hello", siteID: "s", collection: "blog", slug: "hello", title: "Hello",
                draft: false, publishDate: nil, tags: [], filePath: "src/content/blog/hello.md", lastModified: now)]
            func name(_ path: String) -> String { ContentDialogs.pageName(path: path, pages: pages, posts: posts) }
            #expect(name("/about") == "the page “About”")
            #expect(name("/about/") == "the page “About”")
            #expect(name("src/pages/about.astro") == "the page “About”")
            #expect(name("/") == "the home page")
            #expect(name("src/pages/index.astro") == "the home page")
            #expect(name("src/pages/menu.astro") == "the page at /menu")
            #expect(name("/blog/hello/") == "the post “Hello”")
            #expect(name("src/content/blog/hello.md") == "the post “Hello”")
            #expect(name("/unknown/") == "the page at /unknown")
            #expect(name("src/pages/unknown.astro") == "this page")
        }

        @Test("editFailed is owner copy and never quotes the reply message (#2292)")
        func editFailed_isOwnerCopy() {
            let raw = EditReply(id: "x", status: .failed, message: "MCPError.timeout /Users/x", reason: "no-match")
            let text = ContentDialogs.editFailed(raw, displayName: "img \u{2014} hero.jpg")
            #expect(text == "Anglesite couldn't edit img \u{2014} hero.jpg. Nothing was changed. Try again.")
            #expect(!text.contains("MCPError"))
        }

        @Test("editAmbiguous asks to rephrase")
        func editAmbiguous_asksToRephrase() {
            #expect(ContentDialogs.editAmbiguous(displayName: "button \u{2014} Go")
                    == "Not sure how to edit button \u{2014} Go — try rephrasing.")
        }

        @Test("editInvalidSelector") func editInvalidSelector() {
            #expect(ContentDialogs.editInvalidSelector(displayName: "h1 \u{2014} Hi")
                    == "Lost track of h1 \u{2014} Hi — try selecting it again.")
        }

        @Test("editReply dispatches on status") func editReply_dispatchesOnStatus() {
            let applied = EditReply(id: "x", status: .applied, message: nil, file: "f.astro")
            #expect(ContentDialogs.editReply(applied, displayName: "h1", page: "the home page")
                    == "Edited h1 on the home page.")
            let failed = EditReply(id: "x", status: .failed, message: "bad")
            #expect(ContentDialogs.editReply(failed, displayName: "h1")
                    == EditIntentDialogs.editFailed(failed, change: "edit h1"))
            #expect(!ContentDialogs.editReply(failed, displayName: "h1").contains("bad"))
            let ambig = EditReply(id: "x", status: .ambiguous, message: "two")
            #expect(ContentDialogs.editReply(ambig, displayName: "h1")
                    == "Not sure how to edit h1 — try rephrasing.")
        }
    }
}
