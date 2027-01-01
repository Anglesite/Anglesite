import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteBridgeCore
@testable import AnglesiteCore

/// #2366: choosing and dropping files for the Audio Player and Video Player blocks.
@Suite("WYSIWYG media files")
@MainActor
struct WYSIWYGMediaFileTests {
    /// `Site.anglesite/Source` (a real package, so unused files have a `Config/` to go to), plus
    /// a folder outside it for the owner's own files.
    struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var site: URL { root.appendingPathComponent("Site.anglesite/Source", isDirectory: true) }
        var holding: URL { root.appendingPathComponent("Site.anglesite/Config/media-holding", isDirectory: true) }

        init() throws {
            try FileManager.default.createDirectory(at: site.appendingPathComponent("src/pages"), withIntermediateDirectories: true)
        }

        /// A sound file, unless `bytes` says something else.
        func ownerFile(_ name: String, bytes: Data = Data("ID3 bytes".utf8)) throws -> URL {
            let url = root.appendingPathComponent(name)
            try bytes.write(to: url)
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

    @Test("choosing a file copies it into the site and sets the prop; Undo takes both back, Redo restores both")
    func chooseFileCopiesSetsAndUndoes() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let (controller, undoManager) = Self.makeController(componentName: "AudioPlayer")
        controller.mediaSiteDirectory = fixture.site
        let spy = CommitSpy()
        controller.mediaCommit = spy.commit
        let model = WYSIWYGInspectorModel(controller: controller, blockId: "b1", sourceDirectory: fixture.site)
        let descriptor = try #require(model.descriptors.first { $0.name == "src" })
        let published = fixture.site.appendingPathComponent("public/audio/episode-1.mp3")
        let held = fixture.holding.appendingPathComponent("audio/episode-1.mp3")

        let chose = await model.chooseFile(at: try fixture.ownerFile("Episode 1.mp3"), for: descriptor)

        #expect(chose)
        #expect(model.stringValue(for: "src") == "/audio/episode-1.mp3")
        #expect(model.fileStatus(for: "src") == .onSite(fileName: "episode-1.mp3"))
        #expect(FileManager.default.fileExists(atPath: published.path), "the live page model uses it, so it stays")
        #expect(undoManager.undoActionName == "Choose File")

        undoManager.undo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(controller.model.blocks["b1"]?.props["src"] == nil || controller.model.blocks["b1"]?.props["src"] == .null)
        #expect(!undoManager.canUndo, "one step covers the prop change and the copy")
        #expect(!FileManager.default.fileExists(atPath: published.path), "an unused copy isn't published")
        #expect(FileManager.default.fileExists(atPath: held.path))

        undoManager.redo()
        await controller.undoCoordinator.pendingPerform?.value
        #expect(model.stringValue(for: "src") == "/audio/episode-1.mp3")
        #expect(FileManager.default.fileExists(atPath: published.path), "Redo puts the file back")
        // Choose, Undo and Redo each reach the next publish (#2679).
        #expect(await spy.commits == Array(repeating: ["public/audio/episode-1.mp3"], count: 3))
    }

    @Test("choosing a different file takes the replaced sound file out of the published site")
    func replacingHoldsBackTheOldFile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let old = fixture.site.appendingPathComponent("public/audio/old.mp3")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old)
        let (controller, _) = Self.makeController(componentName: "AudioPlayer", props: ["src": .string("/audio/old.mp3")])
        controller.mediaSiteDirectory = fixture.site
        let model = WYSIWYGInspectorModel(controller: controller, blockId: "b1", sourceDirectory: fixture.site)
        let descriptor = try #require(model.descriptors.first { $0.name == "src" })

        #expect(await model.chooseFile(at: try fixture.ownerFile("new.mp3"), for: descriptor))

        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fixture.holding.appendingPathComponent("audio/old.mp3").path))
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
        let spy = CommitSpy()
        controller.mediaSiteDirectory = fixture.site
        controller.mediaCommit = spy.commit

        await insertDroppedMedia(
            try fixture.ownerFile("Shop Tour.webm", bytes: MediaFixture.webm), kind: .video, canvas: controller, siteDirectory: fixture.site
        ) { .success(WYSIWYGDropTargetPayload(parentId: rootParentID, slot: "main", index: 0)) }

        let newId = try #require(controller.model.rootIds.first)
        let block = try #require(controller.model.blocks[newId])
        #expect(block.componentName == "VideoPlayer")
        #expect(block.manifestName == "Video Player")
        #expect(block.props["src"] == .string("/video/shop-tour.webm"))
        #expect(controller.selectedBlockId == newId)
        #expect(undoManager.undoActionName == "Add Video")
        #expect(await spy.commits == [["public/video/shop-tour.webm"]])
        #expect(controller.dropFailure == nil)
    }

    @Test("dropping a file with other bytes than its name says adds nothing, and says why")
    func dropOfWrongBytesIsRefused() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        await insertDroppedMedia(
            try fixture.ownerFile("song.mp3", bytes: MediaFixture.webPage), kind: .audio, canvas: controller, siteDirectory: fixture.site
        ) { .success(WYSIWYGDropTargetPayload(parentId: rootParentID, slot: "main", index: 0)) }

        #expect(controller.model.rootIds.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.site.appendingPathComponent("public").path))
        #expect(controller.dropFailure == WYSIWYGDropFailure.unsupportedFile)
    }

    @Test("a drop with no place to land inserts nothing and copies nothing into the site")
    func dropWithoutTargetInsertsNothing() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))

        await insertDroppedMedia(
            try fixture.ownerFile("episode.mp3"), kind: .audio, canvas: controller, siteDirectory: fixture.site
        ) { .failure(.editorNotReady) }

        #expect(controller.model.rootIds.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.site.appendingPathComponent("public").path))
        // #2334: the owner sees why, instead of nothing happening.
        #expect(controller.dropFailure?.summary == "Anglesite couldn't add the sound here. Your page is unchanged. Wait until the page finishes loading, then drop it again.")
    }
}
