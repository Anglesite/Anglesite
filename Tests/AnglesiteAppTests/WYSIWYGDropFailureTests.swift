import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteBridgeCore
@testable import AnglesiteCore

/// #2334: a drop onto the edit preview that doesn't work tells the owner so, and a failed picture
/// drop leaves no new file in the site.
@Suite("WYSIWYG drop failures")
@MainActor
struct WYSIWYGDropFailureTests {
    /// Recognized by the ingestor's PNG signature sniff; too short to decode, so it is kept as is.
    static let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0])
    static let rootTarget = WYSIWYGDropTargetPayload(parentId: rootParentID, slot: "main", index: 0)

    struct PageUnreachable: Error, LocalizedError {
        var errorDescription: String? { "web content process went away" }
    }

    static func makeController() -> WYSIWYGCanvasController {
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: [], blocks: [:])
        let manifest = BlockManifest(blocks: [
            .init(path: "src/components/Callout.astro", componentName: "Callout", name: "Callout"),
            .init(path: "src/components/effects/RaisedSign.astro", componentName: "RaisedSign", name: "Raised Sign"),
        ])
        return WYSIWYGCanvasController(
            initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial), manifest: manifest)
    }

    static func palettePayload(_ componentName: String) throws -> WYSIWYGPaletteDragPayload {
        WYSIWYGPaletteDragPayload(
            try #require(makeController().blockPalette.first { $0.componentName == componentName }))
    }

    static func makeSite() throws -> URL {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: site.appendingPathComponent("src/pages"), withIntermediateDirectories: true)
        return site
    }

    static func images(in site: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: site.appendingPathComponent("public/images").path)) ?? []
    }

    // MARK: Finding the drop target

    @Test("a page that can't be reached gives a reason, and the reason is logged")
    func targetPageUnreachable() async {
        let logCenter = LogCenter()
        let result = await resolveWYSIWYGDropTarget(at: CGPoint(x: 10, y: 20), logCenter: logCenter) { _ in
            throw PageUnreachable()
        }
        guard case .failure(.pageUnreachable(let reason)) = result else {
            Issue.record("expected .pageUnreachable, got \(result)")
            return
        }
        #expect(reason.contains("web content process went away"))
        let lines = await logCenter.snapshot()
        #expect(lines.contains { $0.stream == .stderr && $0.text.contains("dropTargetAt evaluation failed") })
    }

    @Test("a page with no block editor yet reads as not ready")
    func targetEditorNotReady() async {
        let nullAnswer = await resolveWYSIWYGDropTarget(at: .zero, logCenter: LogCenter()) { _ in "null" }
        #expect(nullAnswer == .failure(.editorNotReady))
        let noAnswer = await resolveWYSIWYGDropTarget(at: .zero, logCenter: LogCenter()) { _ in nil }
        #expect(noAnswer == .failure(.editorNotReady))
    }

    @Test("an answer that isn't a target reads as unreadable")
    func targetUnreadable() async {
        let result = await resolveWYSIWYGDropTarget(at: .zero, logCenter: LogCenter()) { _ in "{\"slot\":1}" }
        guard case .failure(.unreadableAnswer(let reason)) = result else {
            Issue.record("expected .unreadableAnswer, got \(result)")
            return
        }
        #expect(reason.contains("{\"slot\":1}"))
    }

    @Test("a good answer decodes into a target and logs nothing")
    func targetDecodes() async throws {
        let logCenter = LogCenter()
        let json = "{\"parentId\":\"\(rootParentID)\",\"slot\":\"main\",\"index\":2}"
        let result = await resolveWYSIWYGDropTarget(at: .zero, logCenter: logCenter) { _ in json }
        let target = try result.get()
        #expect(target.parentId == rootParentID)
        #expect(target.slot == "main")
        #expect(target.index == 2)
        #expect(await logCenter.snapshot().isEmpty)
    }

    // MARK: Palette drops

    @Test("a palette drop with no place to land adds nothing and shows a message")
    func paletteDropWithoutTarget() async throws {
        let controller = Self.makeController()
        let payload = try Self.palettePayload("p")

        await performWYSIWYGPaletteDrop(payload: payload, controller: controller, logCenter: LogCenter()) {
            .failure(.editorNotReady)
        }

        #expect(controller.model.rootIds.isEmpty)
        let failure = controller.dropFailure
        #expect(failure?.summary == "Anglesite couldn't add the block here. Your page is unchanged. Wait until the page finishes loading, then drop it again.")
        #expect(failure?.detail?.contains("dropTargetAt") == true)
    }

    @Test("a refused palette drop shows a message, and a later good drop clears it")
    func paletteDropRefusedThenWorks() async throws {
        let controller = Self.makeController()
        let payload = try Self.palettePayload("p")
        controller.forceTargetVersion = "stale"

        await performWYSIWYGPaletteDrop(payload: payload, controller: controller, logCenter: LogCenter()) {
            .success(Self.rootTarget)
        }
        #expect(controller.model.rootIds.isEmpty)
        #expect(controller.dropFailure?.summary == "Anglesite couldn't add the block here. Your page is unchanged. Try again.")

        controller.forceTargetVersion = nil
        await performWYSIWYGPaletteDrop(payload: payload, controller: controller, logCenter: LogCenter()) {
            .success(Self.rootTarget)
        }
        #expect(controller.model.rootIds.count == 1)
        #expect(controller.dropFailure == nil)
    }

    @Test("a dropped component keeps its manifest name, so its import is right (#2831)")
    func paletteDropKeepsManifestName() async throws {
        let controller = Self.makeController()

        await performWYSIWYGPaletteDrop(
            payload: try Self.palettePayload("RaisedSign"), controller: controller, logCenter: LogCenter()
        ) {
            .success(Self.rootTarget)
        }

        let inserted = try #require(controller.model.rootIds.first.flatMap { controller.model.blocks[$0] })
        #expect(inserted.manifestName == "Raised Sign")
    }

    @Test("a refused insert from the palette or a menu shows a message and is logged, and a later good one clears it (#2831)")
    func paletteInsertRefusedThenWorks() async throws {
        let controller = Self.makeController()
        let logCenter = LogCenter()
        let entry = try #require(controller.blockPalette.first { $0.componentName == "Callout" }).item
        controller.forceTargetVersion = "stale"

        await controller.insertBlock(entry, logCenter: logCenter)
        #expect(controller.model.rootIds.isEmpty)
        #expect(controller.dropFailure?.summary == "Anglesite couldn't add the block here. Your page is unchanged. Try again.")
        #expect(await logCenter.snapshot().contains { $0.text.contains("insert of Callout was refused") })

        controller.forceTargetVersion = nil
        await controller.insertBlock(entry, logCenter: logCenter)
        #expect(controller.model.rootIds.count == 1)
        #expect(controller.dropFailure == nil)
    }

    // MARK: Picture drops

    @Test("a picture drop with no place to land reads and writes nothing")
    func imageDropWithoutTarget() async throws {
        let site = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        let controller = Self.makeController()
        var bytesRead = false

        let dropped = await insertDroppedImage(
            canvas: controller, siteDirectory: site, license: nil, logCenter: LogCenter(),
            resolveTarget: { .failure(.pageUnreachable("gone")) },
            loadBytes: { bytesRead = true; return Self.pngBytes })

        #expect(dropped == nil)
        #expect(!bytesRead)
        #expect(Self.images(in: site).isEmpty)
        #expect(controller.model.rootIds.isEmpty)
        #expect(controller.dropFailure?.summary.hasPrefix("Anglesite couldn't add the image here.") == true)
    }

    @Test("a picture that can't be read writes nothing and shows a message")
    func imageDropUnreadable() async throws {
        let site = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        let controller = Self.makeController()

        let dropped = await insertDroppedImage(
            canvas: controller, siteDirectory: site, license: nil, logCenter: LogCenter(),
            resolveTarget: { .success(Self.rootTarget) }, loadBytes: { nil })

        #expect(dropped == nil)
        #expect(Self.images(in: site).isEmpty)
        #expect(controller.dropFailure == WYSIWYGDropFailure.unreadableImage)
    }

    @Test("bytes that aren't a picture write nothing and show a message")
    func imageDropNotAPicture() async throws {
        let site = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        let controller = Self.makeController()

        let dropped = await insertDroppedImage(
            canvas: controller, siteDirectory: site, license: nil, logCenter: LogCenter(),
            resolveTarget: { .success(Self.rootTarget) }, loadBytes: { Data([0x00, 0x01, 0x02]) })

        #expect(dropped == nil)
        #expect(Self.images(in: site).isEmpty)
        #expect(controller.dropFailure == WYSIWYGDropFailure.notUsableImage)
    }

    @Test("a refused picture insert takes its copy back out of the site")
    func imageDropRefusedRemovesCopy() async throws {
        let site = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        let controller = Self.makeController()
        controller.forceTargetVersion = "stale"
        let spy = CommitSpy()
        controller.mediaSiteDirectory = site
        controller.mediaCommit = spy.commit
        let logCenter = LogCenter()

        let dropped = await insertDroppedImage(
            canvas: controller, siteDirectory: site, license: nil, logCenter: logCenter,
            resolveTarget: { .success(Self.rootTarget) }, loadBytes: { Self.pngBytes })

        #expect(dropped == nil)
        #expect(Self.images(in: site).isEmpty)
        #expect(controller.model.rootIds.isEmpty)
        #expect(controller.dropFailure?.summary == "Anglesite couldn't add the image here. Your page is unchanged. Try again.")
        let lines = await logCenter.snapshot()
        #expect(lines.contains { $0.text.contains("its drop was not added to the page") })
        #expect(await spy.commits.isEmpty)
    }

    @Test("a picture drop that works adds the block, keeps the copy and clears an old message")
    func imageDropWorks() async throws {
        let site = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        let controller = Self.makeController()
        controller.reportDropFailure(WYSIWYGDropFailure.unsupportedFile)
        let spy = CommitSpy()
        controller.mediaSiteDirectory = site
        controller.mediaCommit = spy.commit

        let dropped = try #require(await insertDroppedImage(
            canvas: controller, siteDirectory: site, license: nil, logCenter: LogCenter(),
            resolveTarget: { .success(Self.rootTarget) }, loadBytes: { Self.pngBytes }))

        #expect(controller.model.rootIds == [dropped.blockId])
        #expect(dropped.model.blocks[dropped.blockId]?.props["src"] == .string(dropped.assetPath))
        // No `alt` yet, so the image has a note until the owner says what it shows.
        #expect(dropped.model.blocks[dropped.blockId]?.props["alt"] == nil)
        #expect(Self.images(in: site) == [String(dropped.assetPath.dropFirst("/images/".count))])
        // The page is published with it, so the picture has to be too (#2679).
        #expect(await spy.commits == [["public" + dropped.assetPath]])
        #expect(controller.dropFailure == nil)
    }

    @Test("a dropped SVG goes in as a drawing with its description, and the owner hears what didn't", arguments: [false, true])
    func drawingDrop(isUnsafe: Bool) async throws {
        let site = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        let controller = Self.makeController()
        controller.reportDropFailure(WYSIWYGDropFailure.unsupportedFile)
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\"><desc>A hill</desc>\(isUnsafe ? "<script>a()</script>" : "")<path/></svg>"

        let dropped = try #require(await insertDroppedImage(
            canvas: controller, siteDirectory: site, license: nil, logCenter: LogCenter(),
            resolveTarget: { .success(Self.rootTarget) }, loadBytes: { Data(svg.utf8) }))

        let props = try #require(dropped.model.blocks[dropped.blockId]?.props)
        #expect(props["src"] == .string(dropped.assetPath))
        #expect(props["alt"] == .string("A hill"))
        #expect(Self.images(in: site) == [String(dropped.assetPath.dropFirst("/images/".count))])
        #expect(controller.dropFailure == (isUnsafe ? WYSIWYGDropFailure.drawingMadeSafe : nil))
    }

    @Test("an SVG from Insert ▸ Image… goes in too, and another file is left alone")
    func chosenDrawing() async throws {
        let site = try Self.makeSite()
        defer { try? FileManager.default.removeItem(at: site) }
        let controller = Self.makeController()

        #expect(await !insertChosenDrawing(Data("<html></html>".utf8), canvas: controller, siteDirectory: site, logCenter: LogCenter()))
        #expect(controller.model.rootIds.isEmpty)
        #expect(Self.images(in: site).isEmpty)

        #expect(await insertChosenDrawing(Data("<svg><path/></svg>".utf8), canvas: controller, siteDirectory: site, logCenter: LogCenter()))
        #expect(controller.model.rootIds.count == 1)
        #expect(Self.images(in: site).count == 1)

        controller.forceTargetVersion = "stale"
        #expect(await insertChosenDrawing(Data("<svg/>".utf8), canvas: controller, siteDirectory: site, logCenter: LogCenter()))
        #expect(controller.dropFailure != nil)
        #expect(Self.images(in: site).count == 1)
    }

    // MARK: Owner copy

    @Test("each drop message says what happened, what is safe and what to do, in owner words")
    func ownerCopy() {
        let messages: [OwnerFacingCopy.Failure] = [
            WYSIWYGDropFailure.noPlace(.editorNotReady, subject: .block),
            WYSIWYGDropFailure.noPlace(.pageUnreachable("x"), subject: .image),
            WYSIWYGDropFailure.noPlace(.unreadableAnswer("x"), subject: .sound),
            WYSIWYGDropFailure.unreadableImage,
            WYSIWYGDropFailure.notUsableImage,
            WYSIWYGDropFailure.drawingMadeSafe,
            WYSIWYGDropFailure.unsupportedFile,
            WYSIWYGDropFailure.notSaved(CocoaError(.fileWriteNoPermission), subject: .video),
            WYSIWYGDropFailure.refused(reason: .versionMismatch, message: "stale model version", subject: .image),
            WYSIWYGDropFailure.refused(reason: .invalidTarget, message: nil, subject: .block),
            WYSIWYGDropFailure.refused(reason: .hostError, message: "re-fetch failed", subject: .image),
        ]
        for message in messages {
            #expect(message.summary.hasPrefix("Anglesite"), "\(message.summary)")
            #expect(message.summary.hasSuffix("."), "\(message.summary)")
            for word in ["/", "dropTargetAt", "JSON", "null", "public", "version", "re-fetch"] {
                #expect(!message.summary.contains(word), "\(message.summary)")
            }
        }
    }

    @Test("a host error makes no promise that the page is unchanged")
    func hostErrorPromisesNothing() {
        let failure = WYSIWYGDropFailure.refused(reason: .hostError, message: "edit applied but re-fetch failed", subject: .image)
        #expect(!failure.summary.contains("unchanged"))
        #expect(failure.detail == "host-error: edit applied but re-fetch failed")
    }

    @Test("a set-aside insert shows the message that comes with it")
    func setAsideUsesItsOwnMessage() {
        let failure = WYSIWYGDropFailure.refused(reason: .setAside, message: "Owner-written message.", subject: .block)
        #expect(failure.summary == "Owner-written message.")
    }

    @Test("a dropped file's kind names it in the message")
    func subjectFromKind() {
        #expect(WYSIWYGDropFailure.Subject(.audio) == .sound)
        #expect(WYSIWYGDropFailure.Subject(.video) == .video)
        #expect(WYSIWYGDropFailure.Subject(.image) == .image)
    }

    @Test("any later edit that applies clears an old message")
    func laterEditClears() async {
        let controller = Self.makeController()
        controller.reportDropFailure(WYSIWYGDropFailure.unsupportedFile)

        _ = await controller.submit(.setDesignToken(tokenName: "t", value: "a", previousValue: "b"))

        #expect(controller.dropFailure == nil)
    }

    @Test("a refused edit leaves the message up")
    func refusedEditKeepsMessage() async {
        let controller = Self.makeController()
        controller.reportDropFailure(WYSIWYGDropFailure.unsupportedFile)
        controller.forceTargetVersion = "stale"

        _ = await controller.submit(.setDesignToken(tokenName: "t", value: "a", previousValue: "b"))

        #expect(controller.dropFailure == WYSIWYGDropFailure.unsupportedFile)
    }

    @Test("dismissing the message clears it")
    func dismissClears() {
        let controller = Self.makeController()
        controller.reportDropFailure(WYSIWYGDropFailure.unsupportedFile)
        #expect(controller.dropFailure != nil)
        controller.dismissDropFailure()
        #expect(controller.dropFailure == nil)
    }
}
