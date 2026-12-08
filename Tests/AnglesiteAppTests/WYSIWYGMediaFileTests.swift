import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// #2366: choosing and dropping files for the Audio Player and Video Player blocks.
@Suite("WYSIWYG media files")
@MainActor
struct WYSIWYGMediaFileTests {
    struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var site: URL { root.appendingPathComponent("Source", isDirectory: true) }

        init() throws {
            try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        }

        func ownerFile(_ name: String, contents: String = "bytes") throws -> URL {
            let url = root.appendingPathComponent(name)
            try Data(contents.utf8).write(to: url)
            return url
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    static func makeController(componentName: String, props: [String: PropValue] = [:]) -> (WYSIWYGCanvasController, UndoManager) {
        let node = BlockNode(id: "b1", kind: .astro, componentName: componentName, props: props, slots: [:], sourceSpan: [0, 0])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: ["b1": node])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false // no run loop in a test; see WYSIWYGUndoCoordinator's doc
        controller.undoCoordinator.undoManager = undoManager
        return (controller, undoManager)
    }

    @Test("the Video Player's file props are file kinds, not typed text")
    func videoPlayerDescriptors() {
        let (controller, _) = Self.makeController(componentName: "VideoPlayer")
        let model = WYSIWYGInspectorModel(controller: controller, blockId: "b1")
        let files = model.descriptors.filter { $0.kind == .file }
        #expect(files.map(\.name) == ["src", "poster", "captions"])
        #expect(files.map(\.fileKind) == [.video, .image, .captions])
    }

    @Test("choosing a file copies it into the site and sets the prop, as one undo step")
    func chooseFileCopiesSetsAndUndoes() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let (controller, undoManager) = Self.makeController(componentName: "AudioPlayer")
        let model = WYSIWYGInspectorModel(controller: controller, blockId: "b1", sourceDirectory: fixture.site)
        let descriptor = try #require(model.descriptors.first { $0.name == "src" })

        let chose = await model.chooseFile(at: try fixture.ownerFile("Episode 1.mp3"), for: descriptor)

        #expect(chose)
        #expect(model.stringValue(for: "src") == "/audio/episode-1.mp3")
        #expect(model.fileStatus(for: "src") == .onSite(fileName: "episode-1.mp3"))
        #expect(FileManager.default.fileExists(atPath: fixture.site.appendingPathComponent("public/audio/episode-1.mp3").path))
        #expect(undoManager.undoActionName == "Choose File")

        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(controller.model.blocks["b1"]?.props["src"] == nil || controller.model.blocks["b1"]?.props["src"] == .null)
        #expect(!undoManager.canUndo)
    }

    @Test("choosing the wrong kind of file leaves the prop alone and says what to choose")
    func chooseWrongKind() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let (controller, _) = Self.makeController(componentName: "AudioPlayer", props: ["src": .string("/audio/old.mp3")])
        let model = WYSIWYGInspectorModel(controller: controller, blockId: "b1", sourceDirectory: fixture.site)
        let descriptor = try #require(model.descriptors.first { $0.name == "src" })

        let chose = await model.chooseFile(at: try fixture.ownerFile("notes.pdf"), for: descriptor)

        #expect(!chose)
        #expect(model.stringValue(for: "src") == "/audio/old.mp3")
        let problem = try #require(model.fileChoiceProblems["src"])
        #expect(!problem.contains("/"), "the notice never shows a path")
    }

    @Test("the notice names no path, folder or policy")
    func noticesAreInOwnerTerms() {
        let statuses: [WYSIWYGMediaFileStatus] = [.missing(fileName: "a.mp4"), .notOnSite]
        for status in statuses {
            for kind in WYSIWYGMediaFileKind.allCases {
                let notice = WYSIWYGInspectorView.notice(for: status, kind: kind) ?? ""
                #expect(!notice.isEmpty)
                for word in ["/", "public", "CSP", "path", "media-src"] {
                    #expect(!notice.contains(word), "\(status) \(kind): \(notice)")
                }
            }
        }
        #expect(WYSIWYGInspectorView.notice(for: .none, kind: .video) == nil)
        #expect(WYSIWYGInspectorView.notice(for: .onSite(fileName: "a.mp4"), kind: .video) == nil)
    }

    @Test("dropping a video inserts a Video Player with the file already set")
    func dropInsertsVideoPlayer() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        controller.undoCoordinator.undoManager = undoManager

        await insertDroppedMedia(
            try fixture.ownerFile("Shop Tour.mov"), kind: .video, canvas: controller, siteDirectory: fixture.site
        ) { WYSIWYGDropTargetPayload(parentId: rootParentID, slot: "main", index: 0) }

        let newId = try #require(controller.model.rootIds.first)
        let block = try #require(controller.model.blocks[newId])
        #expect(block.componentName == "VideoPlayer")
        #expect(block.props["src"] == .string("/video/shop-tour.mov"))
        #expect(controller.selectedBlockId == newId)
        #expect(undoManager.undoActionName == "Add Video")
    }

    @Test("a drop with no place to land copies nothing into the page")
    func dropWithoutTargetInsertsNothing() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        await insertDroppedMedia(
            try fixture.ownerFile("episode.mp3"), kind: .audio, canvas: controller, siteDirectory: fixture.site
        ) { nil }

        #expect(controller.model.rootIds.isEmpty)
    }
}
