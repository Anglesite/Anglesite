import Foundation
import Testing
@testable import AnglesiteAppCore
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

        #expect(fixture.props == ["src": .string(Self.page)])
        #expect(!fixture.config.contains("FRAME_ALLOW"))
        #expect(await fixture.spy.commits.isEmpty)
        // Later, the inspector can ask again.
        let later = fixture.model()
        #expect(!later.isEmbedAllowed)
        later.askToAllowEmbed()
        await later.allowEmbed(try #require(later.embedQuestion))
        #expect(later.isEmbedAllowed)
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
        #expect(fixture.props == ["src": .string(Self.page)])
        #expect(fixture.model().isEmbedRefused)
        #expect(!fixture.config.contains("FRAME_ALLOW"))
    }

    @Test("a page that refuses frames, from a service that the site shows, changes nothing")
    func refusedByAllowedService() async throws {
        let fixture = try Fixture(config: "FRAME_ALLOW=calendar.example.com\n")
        defer { fixture.remove() }
        let model = fixture.model(refuses: true)
        model.embedText = Self.page
        await model.useEmbedText()

        #expect(model.embedProblem != nil)
        #expect(model.embedQuestion == nil)
        #expect(fixture.props.isEmpty)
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
