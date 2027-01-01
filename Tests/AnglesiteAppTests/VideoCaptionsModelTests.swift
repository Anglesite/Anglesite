import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteBridgeCore
@testable import AnglesiteCore

/// The captions of a Video Player: the Mac writes a draft, and the owner corrects it.
@Suite("Video captions")
@MainActor
struct VideoCaptionsModelTests {
    private typealias Media = WYSIWYGMediaFileTests

    /// The model doesn't keep its inspector, so the suite does until the test ends.
    private final class Kept { var objects: [AnyObject] = [] }
    private let kept = Kept()

    private struct FakeReader: SpeechReading {
        var heard: Result<[CaptionDraft.Word], SpeechReadingError> = .success([])
        func languages() async -> [Locale] { [Locale(identifier: "es_MX"), Locale(identifier: "en_US")] }
        func language(nearestTo tag: String) async -> Locale? { await languages().first { $0.identifier.hasPrefix(tag.prefix(2)) } }
        func words(in video: URL, language: Locale) async throws -> [CaptionDraft.Word] { try heard.get() }
    }

    private static let heard: [CaptionDraft.Word] = [
        .init(text: "Welcome to Blew Door Bakery. ", start: 0.5, end: 2), .init(text: "Come in.", start: 4, end: 5),
    ]

    /// A site with `/video/tour.mp4`, and a page with a player for it.
    private func open(
        _ fixture: Media.Fixture, captions: String? = nil, reader: FakeReader = FakeReader(heard: .success(heard))
    ) throws -> (model: VideoCaptionsModel, inspector: WYSIWYGInspectorModel, controller: WYSIWYGCanvasController, undo: UndoManager) {
        let folder = fixture.site.appendingPathComponent("public/video")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: folder.appendingPathComponent("tour.mp4"))
        var props: [String: PropValue] = ["src": .string("/video/tour.mp4")]
        if let captions {
            try Data(captions.utf8).write(to: folder.appendingPathComponent("tour.vtt"))
            props["captions"] = .string("/video/tour.vtt")
        }
        let (controller, undo) = Media.makeController(componentName: "VideoPlayer", props: props)
        controller.mediaSiteDirectory = fixture.site
        controller.mediaCommit = CommitSpy().commit
        let inspector = WYSIWYGInspectorModel(controller: controller, blockId: "b1", sourceDirectory: fixture.site)
        kept.objects += [inspector, controller, undo]
        return (VideoCaptionsModel(inspector: inspector, siteDirectory: fixture.site, reader: reader), inspector, controller, undo)
    }

    private func text(_ name: String, in fixture: Media.Fixture) -> String? {
        try? String(contentsOf: fixture.site.appendingPathComponent("public/video/\(name)"), encoding: .utf8)
    }

    @Test("the draft is on the site only after the owner checked it, and Undo takes it back")
    func draft() async throws {
        let fixture = try Media.Fixture()
        defer { fixture.remove() }
        let (model, inspector, controller, undo) = try open(fixture)

        await model.draft()
        #expect(model.language == "en-US")
        #expect(model.languages?.count == 2)
        await model.listen()
        #expect(model.step == .checking)
        try #require(model.rows.map(\.cue.text) == ["Welcome to Blew Door Bakery.", "Come in."])
        #expect(text("tour.vtt", in: fixture) == nil)
        #expect(!model.canAdd)

        model.rows[0].cue.text = "Welcome to Blue Door Bakery."
        model.isChecked = true
        await model.add()

        #expect(model.subject == nil)
        #expect(inspector.stringValue(for: "captions") == "/video/tour.vtt")
        #expect(inspector.stringValue(for: "captionsLanguage").isEmpty, "the site is in English too")
        #expect(text("tour.vtt", in: fixture)?.contains("00:00:00.500 --> 00:00:02.000\nWelcome to Blue Door Bakery.\n") == true)
        #expect(undo.undoActionName == "Add Captions")
        undo.undo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(model.captionsFile == nil)
        #expect(text("tour.vtt", in: fixture) == nil)
    }

    @Test("captions in another language than the site say so")
    func otherLanguage() async throws {
        let fixture = try Media.Fixture()
        defer { fixture.remove() }
        let (model, inspector, _, _) = try open(fixture)
        await model.draft()
        model.language = "es-MX"
        await model.listen()
        model.isChecked = true
        await model.add()
        #expect(inspector.stringValue(for: "captionsLanguage") == "es-MX")
        #expect(model.captionsFile != nil)
    }

    @Test("the owner can correct the language, and a file that can't be added changes nothing")
    func language() async throws {
        let fixture = try Media.Fixture()
        defer { fixture.remove() }
        let (model, inspector, controller, _) = try open(fixture)
        #expect(!inspector.descriptors.contains { $0.kind == .language }, "no captions yet")

        let missing = fixture.root.appendingPathComponent("none.vtt")
        #expect(await !inspector.setCaptions(fileAt: missing, language: "es-MX", undoActionName: "Add Captions"))
        #expect(inspector.fileChoiceProblems["captions"] != nil)
        #expect((controller.model.blocks["b1"]?.props["captionsLanguage"] ?? .null) == .null)

        let file = try fixture.ownerFile("es.vtt", bytes: Data("WEBVTT\n\n00:01.000 --> 00:02.000\nHola\n".utf8))
        #expect(await inspector.setCaptions(fileAt: file, language: "ar", undoActionName: "Add Captions"))
        #expect(inspector.descriptors.contains { $0.kind == .language })
        await model.edit()
        #expect(model.language == "ar", "the sheet shows Arabic from right to left")
        model.close()
        inspector.setLanguage("", for: "captionsLanguage")
        try await waitUntil("the page has the site's language again") { inspector.stringValue(for: "captionsLanguage").isEmpty }
        #expect(inspector.captionsLanguage == "en")
    }

    @Test("a correction gets a file of its own, so Undo finds the older captions")
    func edit() async throws {
        let fixture = try Media.Fixture()
        defer { fixture.remove() }
        let original = "WEBVTT\n\nNOTE Ana checked these\n\n00:00:01.000 --> 00:00:02.000 line:0\n<i>Hello</i>\n\n00:00:03.000 --> 00:00:04.000\nGood by\n"
        let (model, inspector, controller, undo) = try open(fixture, captions: original)

        await model.edit()
        #expect(model.step == .checking, "\(String(describing: model.failure))")
        #expect(!model.canAdd, "nothing is changed")
        #expect(!model.hasUnsavedWork)
        try #require(model.rows.count == 2)
        model.rows[1].cue.text = "Goodbye"
        await model.add()

        #expect(inspector.stringValue(for: "captions") == "/video/tour-2.vtt")
        #expect(text("tour-2.vtt", in: fixture) == original.replacing("Good by", with: "Goodbye"))
        #expect(text("tour.vtt", in: fixture) == nil)

        // The first name is free on the site now, but the older captions still have it.
        await model.edit()
        model.remove(0)
        await model.add()
        #expect(inspector.stringValue(for: "captions") == "/video/tour-3.vtt")
        for _ in 1...2 {
            undo.undo()
            await controller.undoCoordinator.pendingPerform?.value
        }
        #expect(text("tour.vtt", in: fixture) == original)
    }

    @Test("a new caption goes at its place in the video, and not over the next one")
    func addRow() async throws {
        let fixture = try Media.Fixture()
        defer { fixture.remove() }
        let (model, _, _, _) = try open(fixture)
        await model.draft()
        await model.listen()
        let id = model.addRow(at: 2.5)
        try #require(model.rows.map(\.id) == [0, id, 1])
        #expect(model.rows[1].cue.end == 4)
        model.remove(id)
        #expect(model.rows.count == 2)
    }

    nonisolated private static let silent: [(Result<[CaptionDraft.Word], SpeechReadingError>, String)] = [
        (.success([]), "no words"), (.failure(.noSound), "no sound"), (.failure(.unreadable), "can't read"),
    ]

    @Test("a video that gives no captions says why", arguments: silent)
    func noCaptions(heard: Result<[CaptionDraft.Word], SpeechReadingError>, reason: String) async throws {
        let fixture = try Media.Fixture()
        defer { fixture.remove() }
        let (model, _, _, _) = try open(fixture, reader: FakeReader(heard: heard))
        await model.draft()
        await model.listen()
        #expect(model.step == .setup)
        #expect(model.failure?.summary.contains(reason) == true)
        #expect(!model.hasUnsavedWork)
    }

    @Test("closing the sheet while the Mac listens leaves nothing")
    func closeEarly() async throws {
        let fixture = try Media.Fixture()
        defer { fixture.remove() }
        let (model, _, _, _) = try open(fixture)
        await model.draft()
        #expect(model.canListen)
        async let listening: Void = model.listen()
        await Task.yield()
        model.close()
        await listening
        #expect(model.subject == nil)
    }
}
