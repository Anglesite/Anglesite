import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteBridgeCore
@testable import AnglesiteCore

/// #2944: the Embed block's address field, and the question before the site may show a new service.
@Suite("WYSIWYG embed inspector")
@MainActor
struct WYSIWYGEmbedInspectorTests {
    private static let page = "https://calendar.example.com/embed"

    private struct Fixture {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let controller: WYSIWYGCanvasController
        let spy = CommitSpy()

        @MainActor
        init(props: [String: PropValue] = [:], config: String = "SITE_NAME=Shop\nDOMAIN=shop.example\n") throws {
            try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
            try config.write(to: site.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
            controller = WYSIWYGMediaFileTests.makeController(componentName: "Embed", props: props).0
            controller.mediaCommit = spy.commit
        }

        /// The inspector makes a new model when the block's address changes, so a test does too.
        @MainActor
        func model(refuses: Bool = false) -> WYSIWYGInspectorModel {
            let headers = refuses ? ["X-Frame-Options": "DENY"] : [:]
            return WYSIWYGInspectorModel(
                controller: controller, blockId: "b1", sourceDirectory: site,
                embedCheck: EmbedFrameCheck(transport: { request in
                    (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!)
                }))
        }

        var config: String { (try? String(contentsOf: site.appendingPathComponent(".site-config"), encoding: .utf8)) ?? "" }
        @MainActor var props: [String: PropValue] { controller.model.blocks["b1"]?.props ?? [:] }
        func remove() { try? FileManager.default.removeItem(at: site) }
    }

    @Test("a new service is a question first, and changes nothing until the owner allows it")
    func asksFirst() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let model = fixture.model()
        model.embedText = #"<iframe src="\#(Self.page)" title="Classes" width="800"></iframe>"#
        await model.useEmbedText()

        let question = try #require(model.embedQuestion)
        #expect(question.host == "calendar.example.com")
        #expect(fixture.props.isEmpty)
        #expect(!fixture.config.contains("FRAME_ALLOW"))

        await model.allowEmbed(question)
        #expect(model.embedQuestion == nil)
        #expect(fixture.props == ["src": .string(Self.page), "title": .string("Classes")])
        #expect(fixture.config == "SITE_NAME=Shop\nDOMAIN=shop.example\nFRAME_ALLOW=calendar.example.com\n")
        #expect(await fixture.spy.commits == [[".site-config"]])
        #expect(fixture.model().isEmbedAllowed)
    }

    @Test("a link needs no permission")
    func useLink() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let model = fixture.model()
        model.embedText = Self.page
        await model.useEmbedText()
        await model.linkEmbed(try #require(model.embedQuestion))

        #expect(fixture.props == ["src": .string(Self.page), "load": .string("link")])
        #expect(!fixture.config.contains("FRAME_ALLOW"))
        #expect(await fixture.spy.commits.isEmpty)
        // Later, the inspector can ask again.
        let later = fixture.model()
        #expect(!later.isEmbedAllowed)
        #expect(later.isEmbedLink)
        await later.showEmbed()
        await later.allowEmbed(try #require(later.embedQuestion))
        #expect(later.isEmbedAllowed)
        #expect(!later.isEmbedLink)
    }

    @Test("Cancel leaves the block as it was")
    func cancel() async throws {
        let fixture = try Fixture(props: ["src": .string(Self.page)])
        defer { fixture.remove() }
        let model = fixture.model()
        model.embedText = "https://maps.example.com/embed"
        await model.useEmbedText()
        model.cancelEmbedQuestion()
        #expect(model.embedQuestion == nil)
        #expect(model.embedText == Self.page)
        #expect(fixture.props == ["src": .string(Self.page)])
    }

    @Test("a service that the site shows already needs no question, and the owner's title stays")
    func allowedBefore() async throws {
        let fixture = try Fixture(props: ["title": .string("My classes")], config: "FRAME_ALLOW=calendar.example.com\n")
        defer { fixture.remove() }
        let model = fixture.model()
        model.embedText = #"<iframe src="\#(Self.page)" title="Untitled"></iframe>"#
        await model.useEmbedText()
        #expect(model.embedQuestion == nil)
        #expect(fixture.props == ["src": .string(Self.page), "title": .string("My classes")])
    }

    @Test("a page that refuses frames becomes a link, and the inspector still knows why")
    func refused() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let model = fixture.model(refuses: true)
        model.embedText = Self.page
        await model.useEmbedText()
        #expect(model.embedQuestion == nil)
        #expect(fixture.props == ["src": .string(Self.page), "load": .string("link")])
        #expect(fixture.model().isEmbedRefused)
        #expect(!fixture.config.contains("FRAME_ALLOW"))
    }

    @Test("a refused page stays a link when the site shows its service, before or after")
    func refusedThenAllowed() async throws {
        for config in ["FRAME_ALLOW=calendar.example.com\n", "SITE_NAME=Shop\n"] {
            let fixture = try Fixture(config: config)
            defer { fixture.remove() }
            let model = fixture.model(refuses: true)
            model.embedText = Self.page
            await model.useEmbedText()
            // Another block gets the permission for the same service.
            try SiteConfigFile.update(in: fixture.site) { $0 = SiteConfigFile.allowFrameHost("calendar.example.com", in: $0) }

            let later = fixture.model(refuses: true)
            #expect(later.isEmbedAllowed)
            #expect(later.isEmbedRefused)
            #expect(later.isEmbedLink)
            // The service still refuses.
            await later.showEmbed()
            #expect(later.isEmbedLink)
            #expect(later.isEmbedRefused)

            // The right address of the same service.
            let fixed = fixture.model()
            fixed.embedText = "https://calendar.example.com/share"
            await fixed.useEmbedText()
            #expect(fixture.props == ["src": .string("https://calendar.example.com/share"), "load": .string("scroll")])
        }
    }

    /// Holds each answer until the test lets it go.
    private actor SlowService {
        private var waiting: [String: CheckedContinuation<Void, Never>] = [:]
        func wait(for url: String) async { await withCheckedContinuation { waiting[url] = $0 } }
        func answer(_ url: String) async {
            while waiting[url] == nil { await Task.yield() }
            waiting.removeValue(forKey: url)?.resume()
        }
    }

    private func slowModel(_ fixture: Fixture, _ service: SlowService) -> WYSIWYGInspectorModel {
        WYSIWYGInspectorModel(
            controller: fixture.controller, blockId: "b1", sourceDirectory: fixture.site,
            embedCheck: EmbedFrameCheck(transport: { request in
                await service.wait(for: request.url!.absoluteString)
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
            }))
    }

    @Test("the newest paste wins over one that the app still checks")
    func newestWins() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let service = SlowService()
        let model = slowModel(fixture, service)
        model.embedText = "https://wrong.example.com/"
        let first = Task { await model.useEmbedText() }
        while !model.isCheckingEmbed { await Task.yield() }
        model.embedText = Self.page
        let second = Task { await model.useEmbedText() }
        await service.answer(Self.page)
        await second.value
        #expect(model.embedQuestion?.host == "calendar.example.com")
        await service.answer("https://wrong.example.com/")
        await first.value
        #expect(model.embedQuestion?.host == "calendar.example.com")
        #expect(fixture.props.isEmpty)
    }

    @Test("the question waits when the owner selects another block during the check")
    func questionOutlivesTheModel() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let service = SlowService()
        let model = slowModel(fixture, service)
        model.embedText = Self.page
        let check = Task { await model.useEmbedText() }
        while !model.isCheckingEmbed { await Task.yield() }
        await service.answer(Self.page)
        await check.value

        let later = fixture.model()
        #expect(later.embedText == Self.page)
        await later.allowEmbed(try #require(later.embedQuestion))
        #expect(fixture.props == ["src": .string(Self.page)])
        #expect(later.isEmbedAllowed)
    }

    @Test("text that can't be used changes nothing, and says why")
    func problems() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let model = fixture.model()
        for (text, problem) in [
            ("our calendar", EmbedAddress.Problem.notAnAddress), ("http://calendar.example.com/", .notSecure),
            (#"<script src="https://calendar.example.com/widget.js"></script>"#, .scriptOnly), ("https://shop.example/classes", .ownSite),
        ] {
            model.embedText = text
            await model.useEmbedText()
            #expect(model.embedProblem == WYSIWYGInspectorModel.text(for: problem))
            #expect(model.embedQuestion == nil)
        }
        #expect(fixture.props.isEmpty)
    }

    @Test("the owner can take the permission back for the whole site")
    func stopAllowing() async throws {
        let fixture = try Fixture(props: ["src": .string(Self.page)], config: "FRAME_ALLOW=calendar.example.com\nSITE_NAME=Shop\n")
        defer { fixture.remove() }
        let model = fixture.model()
        #expect(model.isEmbedAllowed)
        await model.stopAllowingEmbed()
        #expect(!model.isEmbedAllowed)
        #expect(fixture.config == "SITE_NAME=Shop\n")
        #expect(fixture.props == ["src": .string(Self.page)])
        #expect(await fixture.spy.commits == [[".site-config"]])
    }

    @Test("the height starts from what the block uses by itself")
    func height() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let model = fixture.model()
        let height = try #require(model.descriptors.first { $0.name == "height" })
        #expect(model.number(for: height) == 480)
        #expect(height.step == 20)
    }
}
