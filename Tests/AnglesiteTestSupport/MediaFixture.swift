import Foundation

/// The first bytes of pictures, sounds and videos, for code that looks at what a file is and not at its
/// name (`SniffedFileType`).
public enum MediaFixture {
    public static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])
    public static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    public static let gif = Data("GIF89a".utf8)
    public static let webp = Data("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8)
    public static let avif = box("avif", "mif1")
    public static let heic = box("heic", "mif1")
    public static let mp4 = box("isom", "mp41")
    public static let quickTime = box("qt  ", "qt  ")
    /// A WebM video as `ffmpeg` writes it: an EBML header with `webm` in its DocType.
    public static let webm = Data([
        0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x86, 0x81, 0x01, 0x42, 0xF7, 0x81, 0x01, 0x42, 0xF2, 0x81, 0x04,
        0x42, 0xF3, 0x81, 0x08, 0x42, 0x82, 0x84,
    ]) + Data("webm".utf8)
    public static let webPage = Data("<!doctype html><title>404</title>".utf8)

    /// A file that starts with an `ftyp` box with these two brands.
    public static func box(_ major: String, _ other: String) -> Data {
        Data([0, 0, 0, 0x14]) + Data("ftyp\(major)".utf8) + Data([0, 0, 0, 0]) + Data(other.utf8)
    }

    /// An MP3 with no tag: two frames with this header, and zeros for the sound.
    public static func mp3(header: [UInt8], frameLength: Int) -> Data {
        let frame = Data(header) + Data(count: frameLength - header.count)
        return frame + frame
    }
}
