import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("WYSIWYGMediaAssetImporter")
struct WYSIWYGMediaAssetImporterTests {
    /// A throwaway site directory plus a separate folder for the "owner's" source files.
    struct Fixture {
        let root: URL
        var site: URL { root.appendingPathComponent("Source", isDirectory: true) }
        var outside: URL { root.appendingPathComponent("Desktop", isDirectory: true) }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("Source"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("Desktop"), withIntermediateDirectories: true)
        }

        func source(_ name: String, contents: String) throws -> URL {
            try source(name, bytes: Data(contents.utf8))
        }

        func source(_ name: String, bytes: Data) throws -> URL {
            let url = outside.appendingPathComponent(name)
            try bytes.write(to: url)
            return url
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test("copies an audio file into public/audio with a tidied name")
    func copiesAudio() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = try fixture.source("My Episode #1.MP3", contents: "ID3 audio")

        let path = try await WYSIWYGMediaAssetImporter.importFile(at: source, kind: .audio, siteDirectory: fixture.site)

        #expect(path == "/audio/my-episode-1.mp3")
        let copy = fixture.site.appendingPathComponent("public/audio/my-episode-1.mp3")
        #expect(try String(contentsOf: copy, encoding: .utf8) == "ID3 audio")
        #expect(FileManager.default.fileExists(atPath: source.path), "the owner's own file stays where it was")
    }

    @Test("puts videos and their captions in public/video")
    func videoAndCaptionsShareAFolder() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        // WebM is copied as it is (AVFoundation can't read it); see the re-export tests below.
        let video = try await WYSIWYGMediaAssetImporter.importFile(
            at: try fixture.source("Tour.webm", bytes: MediaFixture.webm), kind: .video, siteDirectory: fixture.site)
        let captions = try await WYSIWYGMediaAssetImporter.importFile(
            at: try fixture.source("Tour.vtt", contents: "WEBVTT"), kind: .captions, siteDirectory: fixture.site)

        #expect(video == "/video/tour.webm")
        #expect(captions == "/video/tour.vtt")
    }

    @Test("choosing the same file twice reuses the one copy")
    func sameFileIsReused() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = try fixture.source("episode.mp3", contents: "ID3 same bytes")

        let first = try await WYSIWYGMediaAssetImporter.importFile(at: source, kind: .audio, siteDirectory: fixture.site)
        let second = try await WYSIWYGMediaAssetImporter.importFile(at: source, kind: .audio, siteDirectory: fixture.site)

        #expect(first == second)
        let contents = try FileManager.default.contentsOfDirectory(atPath: fixture.site.appendingPathComponent("public/audio").path)
        #expect(contents == ["episode.mp3"])
    }

    @Test("a different file with a name already in use gets a new name and never overwrites")
    func differentFileNeverOverwrites() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let existing = fixture.site.appendingPathComponent("public/audio")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: existing.appendingPathComponent("talk.mp3"))
        try Data("second".utf8).write(to: existing.appendingPathComponent("talk-2.mp3"))

        let path = try await WYSIWYGMediaAssetImporter.importFile(
            at: try fixture.source("Talk.mp3", contents: "ID3 third"), kind: .audio, siteDirectory: fixture.site)

        #expect(path == "/audio/talk-3.mp3")
        #expect(try String(contentsOf: existing.appendingPathComponent("talk.mp3"), encoding: .utf8) == "original")
        #expect(try String(contentsOf: existing.appendingPathComponent("talk-2.mp3"), encoding: .utf8) == "second")
        #expect(try String(contentsOf: existing.appendingPathComponent("talk-3.mp3"), encoding: .utf8) == "ID3 third")
    }

    @Test("refuses a file the kind doesn't accept, without writing anything")
    func refusesWrongKind() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = try fixture.source("notes.pdf", contents: "%PDF")

        await #expect(throws: WYSIWYGMediaAssetImporter.ImportError.unsupportedFile(kind: .audio, fileName: "notes.pdf")) {
            try await WYSIWYGMediaAssetImporter.importFile(at: source, kind: .audio, siteDirectory: fixture.site)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.site.appendingPathComponent("public").path))
    }

    @Test("refuses a file with other bytes than its name says, without writing anything")
    func refusesWrongBytes() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = try fixture.source("song.mp3", bytes: MediaFixture.webPage)

        await #expect(throws: WYSIWYGMediaAssetImporter.ImportError.unsupportedFile(kind: .audio, fileName: "song.mp3")) {
            try await WYSIWYGMediaAssetImporter.importFile(at: source, kind: .audio, siteDirectory: fixture.site)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.site.appendingPathComponent("public").path))
    }

    @Test("a sound or a video with the extension of another kind is added with its own")
    func correctsTheExtension() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let sound = try fixture.source("Talk.mp3", contents: "RIFF\0\0\0\0WAVE")
        let video = try fixture.source("Tour.mp4", bytes: MediaFixture.webm)

        #expect(try await WYSIWYGMediaAssetImporter.importFile(at: sound, kind: .audio, siteDirectory: fixture.site) == "/audio/talk.wav")
        #expect(try await WYSIWYGMediaAssetImporter.importFile(at: video, kind: .video, siteDirectory: fixture.site) == "/video/tour.webm")
    }

    @Test("a poster picture goes through the image pipeline into public/images")
    func posterUsesImagePipeline() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = fixture.outside.appendingPathComponent("poster.png")
        try WYSIWYGImageAssetIngestorTests.pngBytes.write(to: source)

        let path = try await WYSIWYGMediaAssetImporter.importFile(at: source, kind: .image, siteDirectory: fixture.site)

        #expect(path.hasPrefix("/images/"))
    }

    @Test("a poster the image pipeline refuses throws instead of returning a path")
    func refusedPosterThrows() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = try fixture.source("poster.png", contents: "not really a png")

        await #expect(throws: WYSIWYGMediaAssetImporter.ImportError.imageRefused(fileName: "poster.png")) {
            try await WYSIWYGMediaAssetImporter.importFile(at: source, kind: .image, siteDirectory: fixture.site)
        }
    }

    @Test("refuses a file over the size limit, without writing anything")
    func refusesTooLarge() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = try fixture.source("long.mp3", contents: "ID3 12 bytes")

        await #expect(throws: WYSIWYGMediaAssetImporter.ImportError.tooLarge(fileName: "long.mp3", byteCount: 12)) {
            try await WYSIWYGMediaAssetImporter.importFile(
                at: source, kind: .audio, siteDirectory: fixture.site, maximumFileSize: 11)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.site.appendingPathComponent("public/audio/long.mp3").path))
    }

    @Test("the size limit is Cloudflare's 25 MiB per published file")
    func sizeLimitMatchesTemplate() {
        #expect(WYSIWYGMediaAssetImporter.maximumFileSize == 26_214_400)
    }

    @Test("refuses a folder and an alias to a missing file")
    func refusesNonFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let folder = fixture.outside.appendingPathComponent("album.mp3", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dangling = fixture.outside.appendingPathComponent("gone.mp3")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: fixture.outside.appendingPathComponent("nowhere.mp3"))

        await #expect(throws: WYSIWYGMediaAssetImporter.ImportError.notAFile(fileName: "album.mp3")) {
            try await WYSIWYGMediaAssetImporter.importFile(at: folder, kind: .audio, siteDirectory: fixture.site)
        }
        await #expect(throws: WYSIWYGMediaAssetImporter.ImportError.notAFile(fileName: "gone.mp3")) {
            try await WYSIWYGMediaAssetImporter.importFile(at: dangling, kind: .audio, siteDirectory: fixture.site)
        }
    }

    @Test("an alias is followed: the site gets a copy of the file, never a link out of the site")
    func followsSymlinks() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let real = try fixture.source("real.mp3", contents: "ID3 audio")
        let alias = fixture.outside.appendingPathComponent("Alias.mp3")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)

        let path = try await WYSIWYGMediaAssetImporter.importFile(at: alias, kind: .audio, siteDirectory: fixture.site)

        let copy = fixture.site.appendingPathComponent("public").appendingPathComponent(String(path.dropFirst()))
        let attributes = try FileManager.default.attributesOfItem(atPath: copy.path)
        #expect(attributes[.type] as? FileAttributeType == .typeRegular)
        #expect(try String(contentsOf: copy, encoding: .utf8) == "ID3 audio")
    }

    @Test(
        "tidies file names to lower-case letters, digits and dashes",
        arguments: [
            ("My Episode #1.MP3", "my-episode-1", "mp3"),
            ("Café Tour.mov", "cafe-tour", "mov"),
            ("  --weird__name--  .vtt", "weird-name", "vtt"),
            ("日本語.mp4", "video", "mp4"),
            ("../../etc/passwd.mp3", "passwd", "mp3"),
        ])
    func tidiesNames(input: String, base: String, fileExtension: String) {
        let name = (input as NSString).lastPathComponent
        let tidied = WYSIWYGMediaAssetImporter.tidiedName(name, fallback: "video")
        #expect(tidied.base == base)
        #expect(tidied.fileExtension == fileExtension)
    }

    @Test("caps a very long name")
    func capsLongNames() {
        let long = String(repeating: "a", count: 200) + ".mp3"
        #expect(WYSIWYGMediaAssetImporter.tidiedName(long, fallback: "audio").base.count
            == WYSIWYGMediaAssetImporter.maximumBaseNameLength)
    }
}

@Suite("WYSIWYGMediaFileKind")
struct WYSIWYGMediaFileKindTests {
    @Test("a dropped file starts the matching player, and nothing else does")
    func playerForDroppedFile() {
        #expect(WYSIWYGMediaFileKind.player(forFileNamed: "episode.M4A") == .audio)
        #expect(WYSIWYGMediaFileKind.player(forFileNamed: "tour.mov") == .video)
        #expect(WYSIWYGMediaFileKind.player(forFileNamed: "tour.vtt") == nil)
        #expect(WYSIWYGMediaFileKind.player(forFileNamed: "photo.jpg") == nil)
        #expect(WYSIWYGMediaFileKind.player(forFileNamed: "archive.zip") == nil)
    }

    #if canImport(UniformTypeIdentifiers)
    @Test("every kind offers at least one type to the open panel")
    func contentTypesNotEmpty() {
        for kind in WYSIWYGMediaFileKind.allCases {
            #expect(!kind.contentTypes.isEmpty, "\(kind)")
        }
    }
    #endif
}

@Suite("WYSIWYGMediaFileStatus")
struct WYSIWYGMediaFileStatusTests {
    @Test("classifies empty, on-site, missing and off-site values")
    func classifies() throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: site) }
        try FileManager.default.createDirectory(at: site.appendingPathComponent("public/audio"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: site.appendingPathComponent("public/audio/a.mp3"))

        #expect(WYSIWYGMediaFileStatus.check(value: "  ", siteDirectory: site) == .none)
        #expect(WYSIWYGMediaFileStatus.check(value: "/audio/a.mp3", siteDirectory: site) == .onSite(fileName: "a.mp3"))
        #expect(WYSIWYGMediaFileStatus.check(value: "/audio/gone.mp3", siteDirectory: site) == .missing(fileName: "gone.mp3"))
        #expect(WYSIWYGMediaFileStatus.check(value: "/audio", siteDirectory: site) == .missing(fileName: "audio"))
        #expect(WYSIWYGMediaFileStatus.check(value: "https://example.com/a.mp3", siteDirectory: site) == .notOnSite)
        #expect(WYSIWYGMediaFileStatus.check(value: "//example.com/a.mp3", siteDirectory: site) == .notOnSite)
        #expect(WYSIWYGMediaFileStatus.check(value: "/../../a.mp3", siteDirectory: site) == .notOnSite)
    }

    @Test("with no site to check, a site path reads as on the site")
    func noSiteDirectory() {
        #expect(WYSIWYGMediaFileStatus.check(value: "/video/t.mp4", siteDirectory: nil) == .onSite(fileName: "t.mp4"))
        #expect(WYSIWYGMediaFileStatus.check(value: "https://x/t.mp4", siteDirectory: nil) == .notOnSite)
    }
}
