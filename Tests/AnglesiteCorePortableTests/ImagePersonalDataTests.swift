import Foundation
import Testing
@testable import AnglesiteCore

/// The bytes here are real parts of each format with made-up content, and no picture is decoded.
@Suite("What a camera wrote into a picture")
struct ImagePersonalDataTests {
    private static func big(_ number: Int, _ count: Int) -> [UInt8] { (0..<count).reversed().map { UInt8(truncatingIfNeeded: number >> ($0 * 8)) } }
    private static func little(_ number: Int, _ count: Int) -> [UInt8] { big(number, count).reversed() }
    private static func text(_ text: String) -> [UInt8] { Array(text.utf8) }
    private static func part(_ marker: UInt8, _ body: [UInt8]) -> [UInt8] { [0xFF, marker] + big(body.count + 2, 2) + body }

    /// An Exif part as an iPhone writes it: the direction, the maker, the copyright and the place.
    private static func exif(littleEndian: Bool, copyright: String? = "(c) Ada\0") -> [UInt8] {
        let number = littleEndian ? little : big
        var entries: [(Int, Int, Int, [UInt8])] = [(0x010F, 2, 4, text("Cam\0")), (0x0112, 3, 1, number(6, 2) + [0, 0])]
        if let copyright { entries.append((0x8298, 2, copyright.utf8.count, number(8 + 2 + 4 * 12 + 4, 4))) }
        entries.append((0x8825, 4, 1, number(200, 4)))
        let table = entries.flatMap { number($0.0, 2) + number($0.1, 2) + number($0.2, 4) + $0.3 }
        return text("Exif\0\0") + text(littleEndian ? "II" : "MM") + number(42, 2) + number(8, 4) + number(entries.count, 2)
            + table + number(0, 4) + text(copyright ?? "") + text("GPS 37.35 N 121.95 W")
    }

    private static let scan: [UInt8] = part(0xDA, [1, 1, 0, 0, 63, 0]) + [0x12, 0xFF, 0x00, 0x34, 0xFF, 0xD0, 0x56]

    @Test("a JPEG keeps its picture, its colors, its direction and its copyright, and nothing else", arguments: [true, false])
    func jpeg(littleEndian: Bool) throws {
        let (jfif, profile) = (Self.part(0xE0, Self.text("JFIF\0")), Self.part(0xE2, Self.text("ICC_PROFILE\0abc")))
        let table = Self.part(0xDB, [0, 1, 2])
        let photo = [0xFF, 0xD8] + jfif + Self.part(0xE1, Self.exif(littleEndian: littleEndian))
            + Self.part(0xE1, Self.text("http://ns.adobe.com/xap/1.0/\0<GPS>")) + profile + Self.part(0xE2, Self.text("MPF\0xyz"))
            + Self.part(0xED, Self.text("Photoshop 3.0\0City")) + Self.part(0xFE, Self.text("a comment"))
            + table + Self.scan + Self.part(0xC4, [7]) + Self.scan + [0xFF, 0xD9]
        // The second picture of the file has its own data.
        let second = [0xFF, 0xD8] + Self.part(0xE1, Self.exif(littleEndian: littleEndian)) + Self.scan + [0xFF, 0xD9]

        let clean = try #require(ImagePersonalData.removed(from: Data(photo + second), type: .jpeg))
        let name = Self.text("(c) Ada\0")
        let newExif = Self.part(0xE1, Self.text("Exif\0\0MM") + [0, 42] + Self.big(8, 4) + Self.big(2, 2)
            + Self.big(0x0112, 2) + Self.big(3, 2) + Self.big(1, 4) + [0, 6, 0, 0]
            + Self.big(0x8298, 2) + Self.big(2, 2) + Self.big(8, 4) + Self.big(38, 4) + Self.big(0, 4) + name)
        #expect([UInt8](clean) == [0xFF, 0xD8] + jfif + newExif + profile + table + Self.scan + Self.part(0xC4, [7]) + Self.scan + [0xFF, 0xD9])
        #expect(ImagePersonalData.removed(from: clean, type: .jpeg) == clean)
    }

    @Test("a damaged JPEG isn't used", arguments: [
        [0xFF, 0xD8], [0xFF, 0xD8, 0xFF, 0xE1, 0xFF, 0xFF, 1], [0xFF, 0xD8, 0xFF, 0xE1, 0, 0, 1, 2], [0xFF, 0xD8, 0x00, 0x01, 0, 4, 1, 2], [1, 2, 3],
    ] as [[UInt8]])
    func damaged(bytes: [UInt8]) {
        #expect(ImagePersonalData.removed(from: Data(bytes), type: .jpeg) == nil)
    }

    @Test("a PNG loses its camera data and its XMP, and keeps the name of its owner")
    func png() throws {
        func chunk(_ kind: String, _ body: [UInt8]) -> [UInt8] { Self.big(body.count, 4) + Self.text(kind) + body + [9, 9, 9, 9] }
        let start: [UInt8] = [0x89] + Self.text("PNG\r\n") + [0x1A, 0x0A]
        let (header, owner) = (chunk("IHDR", [1, 2, 3]), chunk("tEXt", Self.text("Copyright\0Ada")))
        let image = start + header + chunk("eXIf", [1]) + chunk("iTXt", Self.text("XML:com.adobe.xmp\0<GPS>")) + owner
            + chunk("tEXt", Self.text("Comment\0at home")) + chunk("IDAT", [5]) + chunk("IEND", [])
        let clean = try #require(ImagePersonalData.removed(from: Data(image), type: .png))
        #expect([UInt8](clean) == start + header + owner + chunk("IDAT", [5]) + chunk("IEND", []))
        #expect(ImagePersonalData.removed(from: Data(image.dropLast(14)), type: .png) == nil)
    }

    @Test("a PNG and a WebP keep which way is up")
    func direction() throws {
        let old = Array(Self.exif(littleEndian: true, copyright: nil).dropFirst(6))
        let new = Self.text("MM") + [0, 42] + Self.big(8, 4) + Self.big(1, 2)
            + Self.big(0x0112, 2) + Self.big(3, 2) + Self.big(1, 4) + [0, 6, 0, 0] + Self.big(0, 4)
        let start: [UInt8] = [0x89] + Self.text("PNG\r\n") + [0x1A, 0x0A]
        let end = Self.big(0, 4) + Self.text("IEND") + Self.big(0xAE42_6082, 4)
        let png = start + Self.big(old.count, 4) + Self.text("eXIf") + old + [9, 9, 9, 9] + end
        let cleanPNG = try #require(ImagePersonalData.removed(from: Data(png), type: .png))
        #expect([UInt8](cleanPNG) == start + Self.big(new.count, 4) + Self.text("eXIf") + new + Self.big(0xD667_4B69, 4) + end)

        func file(_ chunks: [UInt8]) -> Data { Data(Self.text("RIFF") + Self.little(chunks.count + 4, 4) + Self.text("WEBP") + chunks) }
        let header = Self.text("VP8X") + Self.little(4, 4) + [0b0000_1000, 0, 0, 0]
        for name in [[], Self.text("Exif\0\0")] {
            let webp = file(header + Self.text("EXIF") + Self.little(name.count + old.count, 4) + name + old)
            #expect(ImagePersonalData.removed(from: webp, type: .webp) == file(header + Self.text("EXIF") + Self.little(new.count, 4) + new))
        }
    }

    @Test("a WebP loses its camera data and its XMP, and its header agrees")
    func webp() throws {
        func chunk(_ kind: String, _ body: [UInt8]) -> [UInt8] {
            Self.text(kind) + Self.little(body.count, 4) + body + (body.count.isMultiple(of: 2) ? [] : [0])
        }
        func file(_ chunks: [UInt8]) -> Data { Data(Self.text("RIFF") + Self.little(chunks.count + 4, 4) + Self.text("WEBP") + chunks) }
        let picture = chunk("VP8 ", [1, 2, 3])
        let image = file(chunk("VP8X", [0b0011_1100, 0, 0, 0]) + picture + chunk("EXIF", [1]) + chunk("XMP ", [2, 2]))
        #expect(ImagePersonalData.removed(from: image, type: .webp) == file(chunk("VP8X", [0b0011_0000, 0, 0, 0]) + picture))
        #expect(ImagePersonalData.removed(from: image.dropLast(), type: .webp) == nil)
    }

    @Test("an AVIF or GIF with such data isn't used, because it can't be taken out")
    func others() {
        #expect(ImagePersonalData.removed(from: Data("ftypavif iinf Exif".utf8), type: .avif) == nil)
        #expect(ImagePersonalData.removed(from: Data("GIF89a XMP DataXMP".utf8), type: .gif) == nil)
        #expect(ImagePersonalData.removed(from: Data("GIF89a".utf8), type: .gif) == Data("GIF89a".utf8))
    }
}
