// What an image shows, from the editor and from imports to the site's files (ATAG 2.0 B.1.1.2, B.1.2.1, B.2.3.1).
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Image descriptions")
struct ImageDescriptionTests {
    // MARK: - In the page editor

    @Test("no alt, an empty alt and words are three answers", arguments: [
        (nil, ImageDescription.notWritten), (.null, .notWritten), (.string(""), .decoration), (.string("  "), .decoration),
        (.string("A barn"), .words("A barn")),
    ] as [(PropValue?, ImageDescription)])
    func reads(alt: PropValue?, expected: ImageDescription) {
        #expect(ImageDescription(alt: alt) == expected)
    }

    @Test("a text field that the owner clears never makes the image decoration")
    func clearedField() {
        #expect(ImageDescription(typed: "").alt == .null)
        #expect(ImageDescription(typed: " ").alt == .null)
        #expect(ImageDescription(typed: "A ").alt == .string("A "))
        #expect(ImageDescription.decoration.alt == .string(""))
    }

    private func findings(_ componentName: String, _ props: [String: PropValue]) throws -> Int {
        let block = BlockNode(id: "b", kind: .astro, componentName: componentName, props: props, slots: [:], sourceSpan: [0, 0])
        let model = BlockModel(path: "src/pages/index.astro", version: "v1", rootIds: ["b"], blocks: ["b": block])
        let context = GateContext(resolvedTokens: [:], internalRoutes: [], assetRoot: URL(fileURLWithPath: "/tmp"))
        return try AltTextGate.analyze(model: model, context: context).count
    }

    @Test("the note shows on every image that nobody described, and on nothing else")
    func gate() throws {
        let file = PropValue.string("/images/a.jpg")
        #expect(try findings("img", ["src": file]) == 1)
        #expect(try findings("img", ["src": file, "alt": .string("")]) == 0)
        for card in [("Card", "image"), ("TiltCard", "imageSrc")] {
            #expect(try findings(card.0, [card.1: file]) == 1, "\(card.0)")
            #expect(try findings(card.0, [card.1: file, "imageAlt": .string(" ")]) == 1, "\(card.0)")
            #expect(try findings(card.0, [card.1: file, "imageAlt": .string("A barn")]) == 0, "\(card.0)")
            #expect(try findings(card.0, ["title": .string("No image")]) == 0, "\(card.0)")
        }
        // The gallery leaves an empty description out of the page, so it isn't an answer.
        #expect(try findings("GalleryImage", ["src": file, "alt": .string("")]) == 1)
        #expect(try findings("GalleryImage", [:]) == 0)
        for other in ["VideoPlayer", "AudioPlayer", "Embed", "iframe", "script"] {
            #expect(try findings(other, ["src": .string("/media/a")]) == 0, "\(other)")
        }
    }

    @Test("Insert ▸ Image… sends the words, an empty text for decoration, and null for no answer", arguments: [
        (ImageDescription.words("A barn"), JSONValue.string("A barn")), (.decoration, .string("")), (.notWritten, .null),
    ])
    func insertMessage(description: ImageDescription, alt: JSONValue) {
        let message = InsertImageEditBuilder.message(
            path: "/", filename: "a.jpg", mimeType: "image/jpeg", dataURL: "data:", description: description)
        #expect(message.value?.objectValue?["alt"] == alt)
    }

    // MARK: - In photos and albums

    private let photo = ContentTypeRegistry.photo
    private let album = ContentTypeRegistry.album

    private func albumFile(_ images: [String], alts: [String]) -> String {
        var values = TypedContentEditor.Values()
        values["images"] = .list(images)
        values["imageAlts"] = .list(alts)
        return TypedContentEditor.write(values, into: "---\ntitle: Trip\n---\n", descriptor: album)
    }

    @Test("a description with no words is no key at all")
    func emptyDescriptionHasNoKey() {
        let file = "---\nimage: /a.jpg\nimageAlt: A barn\n---\n"
        var values = TypedContentEditor.read(file, descriptor: photo)
        #expect(values["imageAlt"] == .text("A barn"))
        values["imageAlt"] = .text(" ")
        #expect(!TypedContentEditor.write(values, into: file, descriptor: photo).contains("imageAlt"))
        #expect(!albumFile(["/a.jpg", "/b.jpg"], alts: ["", ""]).contains("imageAlts"))
        #expect(!ContentScaffold.renderEntry(descriptor: photo, title: nil, now: Date()).contains("imageAlt"))
    }

    @Test("the descriptions of an album follow their images when only the images change")
    func descriptionsFollowTheirImages() {
        let file = albumFile(["/a.jpg", "/b.jpg", "/c.jpg"], alts: ["A", "", "C"])
        #expect(TypedContentEditor.read(file, descriptor: album)["imageAlts"] == .list(["A", "", "C"]))
        var values = TypedContentEditor.Values()
        values["images"] = .list(["/c.jpg", "/new.jpg", "/a.jpg"])
        let changed = TypedContentEditor.write(values, into: file, descriptor: album)
        #expect(TypedContentEditor.read(changed, descriptor: album)["imageAlts"] == .list(["C", "", "A"]))
    }

    @Test("the rows of an album show one description each, and store none for the last images without one")
    func listRows() {
        #expect(ImageDescriptionList.shown(["A"], count: 2) == ["A", ""])
        #expect(ImageDescriptionList.shown(["A", "B", "C"], count: 1) == ["A"])
        #expect(ImageDescriptionList.stored(["", "B", " ", ""]) == ["", "B"])
        #expect(ImageDescriptionList.stored(["", " "]).isEmpty)
    }

    @Test("a site whose photos refuse the field gets a form and a sync without it")
    func olderSite() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("image-alt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: source) }
        try FileManager.default.createDirectory(at: source.appendingPathComponent("src"), withIntermediateDirectories: true)
        func has(_ fields: String) throws -> Bool {
            try """
            const photos = defineCollection({
              loader: glob({ pattern: "**/*.md", base: "./src/content/photos" }),
              schema: z.object({
                image: z.string(),
            \(fields)    draft: z.boolean().default(false),
              }).strict(),
            });

            export const collections = { photos };
            """.write(to: source.appendingPathComponent("src/content.config.ts"), atomically: true, encoding: .utf8)
            let type = ContentTypeRegistry.site(siteDirectory: source).descriptor(forCollection: "photos")
            return try #require(type).fields.contains { $0.name == "imageAlt" }
        }
        #expect(try !has(""))
        #expect(try has("    imageAlt: z.string().optional(),\n"))
    }

    // MARK: - To and from the phone and followers

    @Test("a described photo goes to the site as an address with its alt, and comes back")
    func micropubPhoto() throws {
        var values = TypedContentEditor.Values()
        values["image"] = .text("https://example.com/a.jpg")
        values["publishDate"] = .date(Date(timeIntervalSince1970: 0))
        #expect(MicropubComposerProjection.properties(for: photo, values: values, status: .published)["photo"]
                == [.string("https://example.com/a.jpg")])
        values["imageAlt"] = .text("A barn ")
        let sent = MicropubComposerProjection.properties(for: photo, values: values, status: .published)
        #expect(sent["photo"] == [.object(["value": .string("https://example.com/a.jpg"), "alt": .string("A barn")])])
        let read = try #require(MicropubContentSync.values(for: photo, properties: sent, updatedAt: 0, slug: "a"))
        #expect(read["image"] == .text("https://example.com/a.jpg"))
        #expect(read["imageAlt"] == .text("A barn"))
    }

    @Test("each album image keeps its own words, also past a row with no image")
    func micropubAlbum() throws {
        var values = TypedContentEditor.Values()
        values["title"] = .text("Trip")
        values["images"] = .list(["https://e.com/a.jpg", "", "https://e.com/c.jpg", "https://e.com/d.jpg"])
        values["imageAlts"] = .list(["", "lost row", "C"])
        let sent = MicropubComposerProjection.properties(for: album, values: values, status: .published)
        #expect(sent["photo"] == [
            .string("https://e.com/a.jpg"), .object(["value": .string("https://e.com/c.jpg"), "alt": .string("C")]),
            .string("https://e.com/d.jpg"),
        ])
        let read = try #require(MicropubContentSync.values(for: album, properties: sent, updatedAt: 0, slug: "trip"))
        #expect(read["images"] == .list(["https://e.com/a.jpg", "https://e.com/c.jpg", "https://e.com/d.jpg"]))
        #expect(read["imageAlts"] == .list(["", "C", ""]))
    }

    @Test("a post with no alt leaves the description in the file alone")
    func syncKeepsTheMacsWords() throws {
        let properties: [String: [JSONValue]] = ["photo": [.string("/a.jpg")], "published": [.string("2026-07-24T12:00:00Z")]]
        let values = try #require(MicropubContentSync.values(for: photo, properties: properties, updatedAt: 0, slug: "a"))
        #expect(values["imageAlt"] == nil)
        let file = "---\nimage: /a.jpg\nimageAlt: A barn\npublishDate: 2026-07-24T12:00:00Z\n---\n"
        #expect(TypedContentEditor.write(values, into: file, descriptor: photo).contains("imageAlt: A barn"))
    }

    @Test("followers get the description of each image")
    func followers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-alt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, fields) in [
            "photos/a.md": "image: /images/a.jpg\nimageAlt: A barn",
            "albums/b.md": "title: Trip\nimages: [/images/b.jpg, /images/c.jpg]\nimageAlts: [\"\", \"A lake\"]",
        ] {
            let file = root.appendingPathComponent("src/content/\(path)")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "---\n\(fields)\npublishDate: 2026-02-04\n---\nText.\n".write(to: file, atomically: true, encoding: .utf8)
        }
        let plan = OutboxBackfillPlan.build(
            projectRoot: root, siteBase: URL(string: "https://owner.example")!, referenceDate: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(plan.entries.map { $0.attachments.map(\.name) } == [[nil, "A lake"], ["A barn"]])
        let sent = plan.entries.map { ActivityPubOutboxBackfill.activityBody(for: $0)["attachment"] as? [[String: Any]] }
        #expect(sent.map { $0?.map { $0["name"] as? String } } == [[nil, "A lake"], ["A barn"]])
    }

    // MARK: - From another site

    private func importedPhoto(_ photo: String) throws -> ImportItem {
        let mf2 = #"{"items":[{"type":["h-entry"],"properties":{"photo":[\#(photo)],"url":["https://example.com/p/"]}}]}"#
        let snapshot = ImportSnapshot(
            siteURL: "https://example.com", probes: SiteProbes(),
            pages: [CapturedPage(url: "https://example.com/p/", extraction: ExtractionRecord(markdown: "x", mf2JSON: mf2))],
            assets: [], conversions: [:])
        return try #require(MicroformatsRung.items(from: snapshot).items.first)
    }

    @Test("an imported photo keeps the description that the old site had")
    func importedPhotoKeepsItsWords() throws {
        let item = try importedPhoto(#"{"value":"https://example.com/p.jpg","alt":"A \"red\" barn"}"#)
        #expect(item.hint == .photo(image: "https://example.com/p.jpg", alt: #"A "red" barn"#))
        let file = ImportEmitter.emission(
            for: ClassifiedItem(item: item, destination: .collection(name: "photos", slug: "p")), now: Date())
        #expect(file.contents.contains(#"imageAlt: "A \"red\" barn""#))
        for bare in [#""https://example.com/p.jpg""#, #"{"value":"https://example.com/p.jpg","alt":""}"#] {
            #expect(try importedPhoto(bare).hint == .photo(image: "https://example.com/p.jpg"))
        }
    }

    @Test("an EmDash image has the field's words, else the media library's, and never the name of the field")
    func emDashImages() throws {
        let fields = ["photo", "extra"].map { EmDashExport.Field(slug: $0, label: "Main Picture", type: "image") }
        func item(_ collection: String, _ data: [String: JSONValue]) throws -> ImportItem {
            let export = EmDashExport(
                collections: [EmDashExport.Collection(slug: collection, label: collection, fields: fields)],
                entries: [EmDashExport.Entry(collection: collection, id: "1", slug: "a", status: "published", data: data)],
                media: [EmDashExport.Media(id: "m1", storageKey: "a.jpg", alt: "A barn")])
            return try #require(EmDashRung.items(from: export, siteURL: "https://blog.example").items.first)
        }
        let own = JSONValue.object(["src": .string("https://blog.example/b.jpg"), "alt": .string("A lake")])
        let library = JSONValue.object(["id": .string("m1")])
        #expect(try item("photos", ["photo": own]).hint == .photo(image: "https://blog.example/b.jpg", alt: "A lake"))
        guard case .photo(_, let alt) = try item("photos", ["photo": library]).hint else {
            Issue.record("expected a photo")
            return
        }
        #expect(alt == "A barn")
        let bare = JSONValue.object(["src": .string("https://blog.example/c.jpg")])
        #expect(try item("photos", ["photo": own, "extra": bare]).markdown.contains("![](https://blog.example/c.jpg)"))
    }
}
