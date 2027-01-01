import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

/// Each of these has one type only, so that the compiler can check the long tables below quickly. With
/// `Data([…])` in each row it gives up on the Windows build.
private func bytes(_ values: UInt8...) -> Data { Data(values) }
private func text(_ string: String) -> Data { Data(string.utf8) }

@Suite("The type of a file by its first bytes")
struct SniffedFileTypeTests {
    @Test("finds each type of the standard", arguments: [
        (bytes(0, 0, 1, 0), .icon), (bytes(0, 0, 2, 0), .icon),
        (text("BM"), .bmp),
        (text("GIF87a"), .gif), (MediaFixture.gif, .gif),
        (MediaFixture.webp, .webp), (MediaFixture.png, .png), (MediaFixture.jpeg, .jpeg),
        (text("FORM\0\0\0\0AIFF"), .aiff), (text("ID3"), .mp3), (text("OggS\0"), .ogg),
        (text("MThd\0\0\0\u{6}"), .midi), (text("RIFF\0\0\0\0AVI "), .avi),
        (text("RIFF\0\0\0\0WAVE"), .wave),
        (MediaFixture.mp4, .mp4), (MediaFixture.box("mp42", "isom"), .mp4), (MediaFixture.webm, .webm),
        (text("%PDF-1.7"), .pdf), (bytes(0x50, 0x4B, 3, 4), .zip),
    ] as [(Data, SniffedFileType)])
    func standard(bytes: Data, type: SniffedFileType) {
        #expect(SniffedFileType(sniffing: bytes) == type)
        #expect(SniffedFileType(sniffing: bytes + Data(count: 3000)) == type)
    }

    @Test("finds the types that the app adds", arguments: [
        (MediaFixture.avif, .avif), (MediaFixture.box("isom", "avif"), .avif),
        (MediaFixture.box("mif1", "avif"), .avif),
        (MediaFixture.heic, .heic), (MediaFixture.box("heic", "mp41"), .heic), (MediaFixture.box("msf1", "hevc"), .heic),
        (bytes(0x49, 0x49, 0x2A, 0), .tiff), (bytes(0x4D, 0x4D, 0, 0x2A), .tiff),
        (text("fLaC"), .flac), (bytes(0xFF, 0xF1, 0x50, 0x80), .aac), (bytes(0xFF, 0xF9, 0x50, 0x80), .aac),
        (MediaFixture.box("M4A ", "isom"), .m4a), (MediaFixture.quickTime, .quickTime),
        (bytes(0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1), .oldOffice),
    ] as [(Data, SniffedFileType)])
    func additions(bytes: Data, type: SniffedFileType) {
        #expect(SniffedFileType(sniffing: bytes) == type)
    }

    @Test("finds no type in other bytes", arguments: [
        Data(), bytes(0xFF, 0xD8), text("GIF8"), text("RIFF\0\0\0\0WEBP"), text("RIFF\0\0\0\0"),
        MediaFixture.webPage, text("<svg onload='x'/>"), bytes(0xFF, 0xFE, 0x68, 0),
        // No brand that says what it is, and a box that is longer than the file.
        MediaFixture.box("isom", "iso2"), bytes(0, 0, 0xFF, 0) + text("ftypmp42\0\0\0\0mp42"),
        // Matroska, which has the same start as WebM.
        bytes(0x1A, 0x45, 0xDF, 0xA3, 0x8B, 0x42, 0x82, 0x88) + text("matroska"),
    ] as [Data])
    func none(bytes: Data) {
        #expect(SniffedFileType(sniffing: bytes) == nil)
    }

    @Test("finds an MP3 with no tag by its first two frames", arguments: [
        // 144 × 128,000 ÷ 44,100, without and with the extra byte, and the largest frame there is.
        ([0xFF, 0xFB, 0x90, 0], 417), ([0xFF, 0xFB, 0x92, 0], 418), ([0xFF, 0xFB, 0xEA, 0], 1441),
        // MPEG 2 and MPEG 2.5.
        ([0xFF, 0xF3, 0x80, 0], 208), ([0xFF, 0xE3, 0x18, 0], 72),
    ] as [([UInt8], Int)])
    func mp3(header: [UInt8], length: Int) {
        #expect(SniffedFileType(sniffing: MediaFixture.mp3(header: header, frameLength: length)) == .mp3)
        #expect(SniffedFileType(sniffing: MediaFixture.mp3(header: header, frameLength: length + 5)) == nil)
        #expect(SniffedFileType(sniffing: Data(header)) == nil)
    }

    @Test("reads a slice of a file from its own start")
    func slice() {
        #expect(SniffedFileType(sniffing: (Data("xx".utf8) + MediaFixture.png).dropFirst(2)) == .png)
    }

    @Test("a picture's type is what it is, and only an unlisted kind keeps the type of its name", arguments: [
        (MediaFixture.jpeg, "image/png", "image/jpeg"), (MediaFixture.png, nil, "image/png"),
        (text("<svg/>"), "image/svg+xml", "image/svg+xml"), (bytes(1), "IMAGE/JXL", "image/jxl"),
        (bytes(0x49, 0x49, 0x2A, 0), "image/x-adobe-dng", "image/x-adobe-dng"),
        (bytes(0x49, 0x49, 0x2A, 0), "image/jpeg", "image/tiff"),
        (MediaFixture.webPage, "image/png", nil), (text("<svg/>"), "image/png", nil),
        (MediaFixture.webPage, "image/heif", nil), (MediaFixture.webPage, "image/vnd.microsoft.icon", nil),
        (MediaFixture.webPage, "image/jpg", nil), (MediaFixture.heic, "image/heif", "image/heic"),
        (text("%PDF-1.7"), "image/svg+xml", nil), (bytes(1), "application/octet-stream", nil), (bytes(1), nil, nil),
    ] as [(Data, String?, String?)])
    func pictures(bytes: Data, claimed: String?, type: String?) {
        #expect(SniffedFileType.imageType(of: bytes, claimed: claimed) == type)
    }

    @Test("a media file's copy gets the extension of what it is", arguments: [
        (.audio, .mp3, "mp3", "mp3"), (.audio, .mp3, "flac", "flac"), (.audio, .wave, "mp3", "wav"),
        (.audio, .ogg, "opus", "opus"), (.audio, .ogg, "mp3", "ogg"), (.audio, .mp4, "m4a", "m4a"), (.audio, nil, "mp3", nil),
        (.audio, .webm, "ogg", nil), (.video, .webm, "webm", "webm"), (.video, .webm, "mp4", "webm"),
        // A phone's video with another name is converted too, which takes its location out.
        (.video, .quickTime, "webm", "mp4"), (.video, nil, "mov", "mp4"), (.video, nil, "webm", nil),
        (.captions, nil, "vtt", "vtt"),
    ] as [(WYSIWYGMediaFileKind, SniffedFileType?, String, String?)])
    func copies(kind: WYSIWYGMediaFileKind, type: SniffedFileType?, name: String, copy: String?) {
        #expect(kind.publishedExtension(of: type, named: name) == copy)
    }

    @Test("a picture with the extension of another kind uploads as what it is")
    func blob() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("hero.png")

        try MediaFixture.jpeg.write(to: file)
        #expect(try StandardSiteImageBlob.prepare(fileURL: file).get().mimeType == "image/jpeg")
        #expect(SniffedFileType(contentsOf: file) == .jpeg)
        #expect(QRCodeLogoLocator.mimeType(for: file, data: MediaFixture.jpeg) == "image/jpeg")

        try MediaFixture.webPage.write(to: file)
        #expect(StandardSiteImageBlob.prepare(fileURL: file) == .failure(.unsupportedFormat(fileName: "hero.png")))
        #expect(QRCodeLogoLocator.mimeType(for: file, data: MediaFixture.webPage) == nil)
        #expect(QRCodeLogoLocator.mimeType(for: folder.appendingPathComponent("logo.svg"), data: Data("<svg/>".utf8)) == "image/svg+xml")

        #expect(StandardSiteImageBlob.prepare(fileURL: folder.appendingPathComponent("gone.png")) == .failure(.fileNotFound))
        #expect(SniffedFileType(contentsOf: folder.appendingPathComponent("gone.png")) == nil)
    }
}
