import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import AnglesiteTestSupport
@testable import AnglesiteAppCore
@testable import AnglesiteBridgeCore
@testable import AnglesiteCore

@Suite("WYSIWYGInspectorModel")
@MainActor
struct WYSIWYGInspectorModelTests {
    static func makeController(componentName: String, props: [String: PropValue] = [:]) -> (WYSIWYGCanvasController, BlockId) {
        let node = BlockNode(id: "b1", kind: .astro, componentName: componentName, props: props, slots: [:], sourceSpan: [0, 0])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: ["b1": node])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        return (controller, "b1")
    }

    /// A throwaway `Source/` directory with `public/images/test.png` already written — the
    /// license-section tests below point a real `src` at it so `WYSIWYGAssetLocator` and
    /// `LicenseMetadataEmbedder` run against real bytes, not stubs.
    static func makeSiteDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("public/images"), withIntermediateDirectories: true)
        writePNG(to: dir.appendingPathComponent("public/images/test.png"))
        return dir
    }

    static func writePNG(to url: URL) {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                             space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let image = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    @Test("descriptors resolves from the palette entry matching the block's componentName")
    func descriptorsResolveFromPalette() {
        let (controller, blockId) = Self.makeController(componentName: "Callout")
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId)

        #expect(model.descriptors.map(\.name).sorted() == ["title", "variant"])
    }

    @Test("descriptors is empty for a component with no palette match")
    func descriptorsEmptyForUnknownComponent() {
        let (controller, blockId) = Self.makeController(componentName: "SomeUnknownWidget")
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId)

        #expect(model.descriptors.isEmpty)
    }

    @Test("a pop-up button shows the component's default until the page sets the prop")
    func choiceFallsBackToDefault() throws {
        let (controller, blockId) = Self.makeController(componentName: "RaisedSign", props: ["wall": .string("accent")])
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId)
        let choices = Dictionary(uniqueKeysWithValues: model.descriptors.map { ($0.name, model.choice(for: $0)) })

        #expect(choices == ["text": "", "wall": "accent", "letters": "background", "depth": "medium"])
    }

    @Test("the numbers of a progress bar are read from its attributes")
    func numbersFromAttributes() throws {
        let node = BlockNode(
            id: "b1", kind: .element, componentName: "progress", props: ["value": .string("62.5")], slots: [:], sourceSpan: [0, 0])
        let initial = BlockModel(path: "src/pages/index.astro", version: "v0", rootIds: ["b1"], blocks: ["b1": node])
        let controller = WYSIWYGCanvasController(initialModel: initial, transport: StubWYSIWYGHostTransport(model: initial))
        let model = WYSIWYGInspectorModel(controller: controller, blockId: "b1")

        #expect(model.descriptors.map { model.number(for: $0) } == [62.5, 1])
    }

    @Test("a sign's letters get a notice only when the site's own colors make them hard to read")
    func hardToReadLetters() throws {
        let siteDirectory = try Self.makeSiteDirectory()
        let cssURL = siteDirectory.appendingPathComponent(DesignApplyService.globalCSSRelativePath)
        try FileManager.default.createDirectory(at: cssURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ":root { --color-primary: #2563eb; --color-background: #ffffff; --color-surface: #f8fafc; }"
            .write(to: cssURL, atomically: true, encoding: .utf8)

        func hardToRead(_ props: [String: PropValue], in directory: URL?) -> [String] {
            let (controller, blockId) = Self.makeController(componentName: "RaisedSign", props: props)
            let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId, sourceDirectory: directory)
            return model.descriptors.filter { model.isHardToRead($0) }.map(\.name)
        }
        #expect(hardToRead([:], in: siteDirectory).isEmpty)
        #expect(hardToRead(["wall": .string("surface")], in: siteDirectory) == ["letters"])
        // With no site to read, there is nothing to warn about.
        #expect(hardToRead(["wall": .string("surface")], in: nil).isEmpty)
    }

    @Test("setString submits a setProp op and stringValue reflects the committed result")
    func setStringCommitsAndReflects() async throws {
        let (controller, blockId) = Self.makeController(componentName: "Callout", props: ["title": .string("old")])
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId)

        model.setString("new", for: "title")

        try await waitUntil("the fire-and-forget Task's commit") { model.stringValue(for: "title") == "new" }

        #expect(model.stringValue(for: "title") == "new")
    }

    @Test("an image is decoration only when the owner says so, and a cleared field is no answer")
    func imageDescription() async throws {
        let (controller, blockId) = Self.makeController(componentName: "img", props: ["src": .string("/images/a.png")])
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId)
        #expect(model.descriptors.map(\.kind) == [.text, .imageDescription])
        #expect(model.imageDescription(for: "alt") == .notWritten)

        for description in [ImageDescription.words("A barn"), .notWritten, .decoration, .notWritten] {
            model.setImageDescription(description, for: "alt")
            try await waitUntil("the description is on the page") {
                ImageDescription(alt: controller.model.blocks[blockId]?.props["alt"]) == description
            }
        }

        // The owner types a letter and takes it away before the page has it.
        model.setImageDescription(.words("A"), for: "alt")
        model.setImageDescription(.notWritten, for: "alt")
        #expect(model.imageDescription(for: "alt") == .notWritten)
        model.setString("/images/b.png", for: "src")
        try await waitUntil("the later change is on the page") { model.stringValue(for: "src") == "/images/b.png" }
        #expect(ImageDescription(alt: controller.model.blocks[blockId]?.props["alt"]) == .notWritten)
    }

    @Test("boolValue defaults to false for a prop not yet set on the block")
    func boolValueDefaultsFalse() {
        let (controller, blockId) = Self.makeController(componentName: "AudioPlayer")
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId)

        #expect(model.boolValue(for: "download") == false)
    }

    @Test("a switch writes its attribute, and off takes the attribute away")
    func switchWritesAttribute() async throws {
        let (controller, blockId) = Self.makeController(componentName: "AudioPlayer", props: ["download": .string("false")])
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId)
        // To the component, "false" is a text, so the page shows the button.
        #expect(model.boolValue(for: "download"))

        model.setBool(false, for: "download")
        try await waitUntil("the switch is off") { !model.boolValue(for: "download") }
        model.setBool(true, for: "download")
        try await waitUntil("the switch is on") { model.boolValue(for: "download") }
        #expect(controller.model.blocks[blockId]?.props["download"] == .string("true"))
    }

    @Test("licenseSectionState is nil for a non-img block")
    func licenseSectionNilForNonImgBlock() {
        let (controller, blockId) = Self.makeController(componentName: "Callout")
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId)

        #expect(model.licenseSectionState == nil)
    }

    @Test("licenseSectionState is nil for an img block with no src prop")
    func licenseSectionNilForMissingSrc() {
        let (controller, blockId) = Self.makeController(componentName: "img")
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId)

        #expect(model.licenseSectionState == nil)
    }

    @Test("licenseSectionState is disabled for a remote src")
    func licenseSectionDisabledForRemoteSrc() throws {
        let siteDirectory = try Self.makeSiteDirectory()
        let (controller, blockId) = Self.makeController(componentName: "img", props: ["src": .string("https://example.com/x.jpg")])
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId, sourceDirectory: siteDirectory, routePath: "/")

        guard case .disabled = model.licenseSectionState else {
            Issue.record("expected .disabled, got \(String(describing: model.licenseSectionState))")
            return
        }
    }

    @Test("licenseSectionState is unsupportedFormat for a real file with no metadata slot")
    func licenseSectionUnsupportedFormat() throws {
        let siteDirectory = try Self.makeSiteDirectory()
        try Data([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50])
            .write(to: siteDirectory.appendingPathComponent("public/images/test.webp"))
        let (controller, blockId) = Self.makeController(componentName: "img", props: ["src": .string("/images/test.webp")])
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId, sourceDirectory: siteDirectory, routePath: "/")

        #expect(model.licenseSectionState == .unsupportedFormat)
    }

    @Test("licenseSectionState is editable with no current license for an untouched file")
    func licenseSectionEditableNoCurrentLicense() throws {
        let siteDirectory = try Self.makeSiteDirectory()
        let (controller, blockId) = Self.makeController(componentName: "img", props: ["src": .string("/images/test.png")])
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId, sourceDirectory: siteDirectory, routePath: "/")

        guard case .editable(let current, let fileURL, let type) = model.licenseSectionState else {
            Issue.record("expected .editable, got \(String(describing: model.licenseSectionState))")
            return
        }
        #expect(current == nil)
        #expect(fileURL == siteDirectory.appendingPathComponent("public/images/test.png").standardizedFileURL)
        #expect(type == .png)
    }

    @Test("setEmbeddedLicense rewrites the file and licenseSectionState reflects the change")
    func setEmbeddedLicenseRewritesFile() async throws {
        let siteDirectory = try Self.makeSiteDirectory()
        let (controller, blockId) = Self.makeController(componentName: "img", props: ["src": .string("/images/test.png")])
        let spy = CommitSpy()
        controller.mediaSiteDirectory = siteDirectory
        controller.mediaCommit = spy.commit
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId, sourceDirectory: siteDirectory, routePath: "/")
        let license = LicenseRef(url: "https://creativecommons.org/licenses/by/4.0/", name: "CC BY 4.0")

        model.setEmbeddedLicense(license)

        guard case .editable(let current, _, _) = model.licenseSectionState else {
            Issue.record("expected .editable, got \(String(describing: model.licenseSectionState))")
            return
        }
        #expect(current == license)
        // A license rewrite only touches the file's own metadata — the block's `src` prop, and
        // therefore what the page renders, must be untouched (resolved default 4).
        #expect(controller.model.blocks[blockId]?.props["src"] == .string("/images/test.png"))
        // The changed file is in the next publish (#2679).
        try await waitUntil("the picture is committed") { await spy.commits == [["public/images/test.png"]] }
    }

    @Test("licenseSectionState is nil when the route's collection suppresses file embedding")
    func licenseSectionNilWhenCollectionSuppresses() throws {
        let siteDirectory = try Self.makeSiteDirectory()
        try FileManager.default.createDirectory(at: siteDirectory.appendingPathComponent("src/data"), withIntermediateDirectories: true)
        try LicensingStore(sourceDirectory: siteDirectory).save(LicensingPolicy())
        let (controller, blockId) = Self.makeController(componentName: "img", props: ["src": .string("/images/test.png")])
        // "bookmarks" is a non-asserting collection with no override — suppressesFileEmbedding is true.
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId, sourceDirectory: siteDirectory, routePath: "/bookmarks/some-slug/")

        #expect(model.licenseSectionState == nil)
    }

    @Test("a plain element shows its name, its tag, and its attributes, with the ID and class that it doesn't have")
    func elementMetadata() {
        let (controller, blockId) = Self.makeController(
            componentName: "h1", props: ["class": .string("hero"), "lang": .string("fr"), "hidden": .string("")])
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId)

        #expect(model.elementName == "Heading 1")
        #expect(model.elementTag == "h1")
        #expect(model.elementAttributes == [
            .init(name: "id", value: nil), .init(name: "class", value: "hero"),
            .init(name: "hidden", value: ""), .init(name: "lang", value: "fr"),
        ])
    }

    @Test("an attribute that has its own field isn't shown a second time")
    func elementAttributesLeaveOutFields() {
        let (controller, blockId) = Self.makeController(
            componentName: "img", props: ["src": .string("/images/a.png"), "alt": .string("A"), "width": .string("80")])
        let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId)

        #expect(model.elementName == "Image")
        #expect(model.elementAttributes.map(\.name) == ["id", "class", "width"])
    }

    @Test("a component keeps its name and has no tag, and an unknown tag is its own name")
    func elementNames() {
        func metadata(_ name: String) -> (String, String?) {
            let (controller, blockId) = Self.makeController(componentName: name)
            let model = WYSIWYGInspectorModel(controller: controller, blockId: blockId)
            return (model.elementName, model.elementTag)
        }
        #expect(metadata("Hero") == ("Hero", nil))
        #expect(metadata("open-sign") == ("open-sign", nil))
        #expect(metadata("object") == ("object", "object"))
        #expect(metadata("") == ("Text", nil))
        #expect(metadata("ul") == ("Unordered List", "ul"))
        // The Format menu and Metadata say the same.
        for tag in WYSIWYGTextType.text + WYSIWYGTextType.lists {
            #expect(metadata(tag).0 == WYSIWYGSlashMenuItems.title(of: tag))
        }
    }
}
