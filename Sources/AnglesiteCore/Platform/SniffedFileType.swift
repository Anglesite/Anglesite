import Foundation

/// What a file is, from its first bytes. This is the one place in the app that knows these bytes.
///
/// The patterns are those of the [WHATWG MIME Sniffing standard](https://mimesniff.spec.whatwg.org/#matching-a-mime-type-pattern),
/// so the app and a browser agree about a file. A name or a `Content-Type` can be wrong: a picture saved
/// with the extension of another kind, or a web page that says that the file is gone.
///
/// The standard lets a program add types that it doesn't have, but no other bytes for a type that it
/// does have. The types after `zip` are such additions. Text, HTML, XML (so SVG too) and fonts are not
/// here, because nothing in the app asks for them.
public enum SniffedFileType: String, Sendable, CaseIterable {
    case icon = "image/x-icon"
    case bmp = "image/bmp"
    case gif = "image/gif"
    case webp = "image/webp"
    case png = "image/png"
    case jpeg = "image/jpeg"

    case aiff = "audio/aiff"
    case mp3 = "audio/mpeg"
    case ogg = "application/ogg"
    case midi = "audio/midi"
    case avi = "video/avi"
    case wave = "audio/wave"
    case mp4 = "video/mp4"
    case webm = "video/webm"

    case pdf = "application/pdf"
    case zip = "application/zip"

    case avif = "image/avif"
    case heic = "image/heic"
    case tiff = "image/tiff"
    case flac = "audio/flac"
    case aac = "audio/aac"
    /// Sound in an MP4 container that doesn't say so with an `mp4` brand, such as one from `ffmpeg`.
    case m4a = "audio/mp4"
    case quickTime = "video/quicktime"
    /// The container of Word, Excel and PowerPoint files from before 2007.
    case oldOffice = "application/x-ole-storage"

    /// How many bytes the standard reads of a file. The longest pattern, two MP3 frames, fits in exactly
    /// this many.
    public static let headerLength = 1445

    /// The MIME type, such as `image/png`.
    public var mimeType: String { rawValue }

    /// Whether this is a picture.
    public var isImage: Bool { rawValue.hasPrefix("image/") }

    /// Finds the type of a file.
    ///
    /// - Parameter data: The file, or at least its first ``headerLength`` bytes.
    /// - Returns: `nil` when the bytes fit no type here.
    public init?(sniffing data: Data) {
        let bytes = [UInt8](data.prefix(Self.headerLength))
        guard let found = Self.match(bytes) else { return nil }
        self = found
    }

    /// Finds the type of a file on disk. Reads no more than ``headerLength`` bytes.
    ///
    /// - Parameter url: The file.
    /// - Returns: `nil` when the bytes fit no type here, or the file can't be read.
    public init?(contentsOf url: URL) {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: Self.headerLength) else { return nil }
        self.init(sniffing: data)
    }

    /// The type to give a picture that comes with a name or a type from somewhere else.
    ///
    /// The bytes decide. A picture of a kind with no pattern here, such as an SVG, keeps its claimed type,
    /// as in the standard.
    ///
    /// - Parameters:
    ///   - data: The file.
    ///   - claimed: The MIME type that its name or its sender gives it.
    /// - Returns: The type, or `nil` when the file isn't a picture or isn't what it claims to be.
    public static func imageType(of data: Data, claimed: String?) -> String? {
        let unlisted = claimed.map { $0.lowercased() }.flatMap {
            $0.hasPrefix("image/") && SniffedFileType(rawValue: $0) == nil && !otherNames.contains($0) ? $0 : nil
        }
        switch SniffedFileType(sniffing: data) {
        case nil: return unlisted
        // The raw files of many cameras start as a TIFF does.
        case .tiff: return unlisted ?? SniffedFileType.tiff.mimeType
        case let found?: return found.isImage ? found.mimeType : nil
        }
    }

    /// Other names of the pictures here, such as those that the system gives an `.ico` and a `.heif` file.
    /// The bytes must show these too.
    private static let otherNames: Set<String> = [
        "image/vnd.microsoft.icon", "image/heif", "image/jpg", "image/x-ms-bmp",
    ]

    // MARK: Patterns

    /// One row of a table in the standard: the bytes, with `nil` for a byte that can have any value.
    private typealias Pattern = (bytes: [UInt8?], type: SniffedFileType)

    private static let imagePatterns: [Pattern] = [
        ([0x00, 0x00, 0x01, 0x00], .icon),
        ([0x00, 0x00, 0x02, 0x00], .icon),
        (ascii("BM"), .bmp),
        (ascii("GIF87a"), .gif),
        (ascii("GIF89a"), .gif),
        (ascii("RIFF") + anyFour + ascii("WEBPVP"), .webp),
        ([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], .png),
        ([0xFF, 0xD8, 0xFF], .jpeg),
        // Not in the standard.
        ([0x49, 0x49, 0x2A, 0x00], .tiff),
        ([0x4D, 0x4D, 0x00, 0x2A], .tiff),
    ]

    private static let otherPatterns: [Pattern] = [
        (ascii("FORM") + anyFour + ascii("AIFF"), .aiff),
        (ascii("ID3"), .mp3),
        (ascii("OggS") + [0x00], .ogg),
        (ascii("MThd") + [0x00, 0x00, 0x00, 0x06], .midi),
        (ascii("RIFF") + anyFour + ascii("AVI "), .avi),
        (ascii("RIFF") + anyFour + ascii("WAVE"), .wave),
        (ascii("%PDF-"), .pdf),
        ([0x50, 0x4B, 0x03, 0x04], .zip),
        // Not in the standard.
        (ascii("fLaC"), .flac),
        ([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1], .oldOffice),
    ]

    private static let anyFour = [UInt8?](repeating: nil, count: 4)

    private static func ascii(_ text: String) -> [UInt8?] { text.utf8.map(Optional.some) }

    private static func match(_ bytes: [UInt8]) -> SniffedFileType? {
        if let picture = first(in: imagePatterns, for: bytes) ?? heif(bytes) { return picture }
        if let other = first(in: otherPatterns, for: bytes) { return other }
        if isMP4(bytes) { return .mp4 }
        if isWebM(bytes) { return .webm }
        if isMP3(bytes) { return .mp3 }
        return otherMedia(bytes)
    }

    private static func first(in patterns: [Pattern], for bytes: [UInt8]) -> SniffedFileType? {
        patterns.first { pattern in
            bytes.count >= pattern.bytes.count && Swift.zip(pattern.bytes, bytes).allSatisfy { $0 == nil || $0 == $1 }
        }?.type
    }

    private static func has(_ text: String, in bytes: [UInt8], at offset: Int) -> Bool {
        bytes.dropFirst(offset).starts(with: text.utf8)
    }

    /// The first four bytes: the size of the `ftyp` box that an MP4, a QuickTime, an AVIF or a HEIC file
    /// starts with.
    private static func boxSize(_ bytes: [UInt8]) -> Int { bytes.prefix(4).reduce(0) { $0 << 8 | Int($1) } }

    /// The standard's [signature for MP4](https://mimesniff.spec.whatwg.org/#signature-for-mp4).
    private static func isMP4(_ bytes: [UInt8]) -> Bool {
        let size = boxSize(bytes)
        guard bytes.count >= 12, bytes.count >= size, size % 4 == 0, has("ftyp", in: bytes, at: 4) else { return false }
        return has("mp4", in: bytes, at: 8) || stride(from: 16, to: size, by: 4).contains { has("mp4", in: bytes, at: $0) }
    }

    /// The standard's [signature for WebM](https://mimesniff.spec.whatwg.org/#signature-for-webm): an EBML
    /// header with `webm` in its DocType element, `42 82`.
    private static func isWebM(_ bytes: [UInt8]) -> Bool {
        guard bytes.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) else { return false }
        for start in 4..<38 where bytes.dropFirst(start).starts(with: [0x42, 0x82]) && start + 2 < bytes.count {
            // The number after it says how long the name is, and its first bit that is 1 how many bytes the
            // number has. Zeros can come before the name.
            let name = bytes.dropFirst(start + 2 + bytes[start + 2].leadingZeroBitCount + 1).drop { $0 == 0 }
            if name.starts(with: "webm".utf8) { return true }
        }
        return false
    }

    /// The standard's [signature for MP3 without ID3](https://mimesniff.spec.whatwg.org/#signature-for-mp3-without-id3):
    /// a frame, and the start of another one directly after it.
    private static func isMP3(_ bytes: [UInt8]) -> Bool {
        guard let length = mp3FrameLength(bytes, at: 0), length >= 4 else { return false }
        return mp3FrameLength(bytes, at: length) != nil
    }

    /// The length of the MP3 frame whose header is at `offset`, or `nil` when none is there.
    ///
    /// The text of the standard has the two lists of bit rates the wrong way round, and takes 144 for
    /// MPEG 2 too. With that, a usual MP3 doesn't match. These are the numbers of the MP3 format itself.
    private static func mp3FrameLength(_ bytes: [UInt8], at offset: Int) -> Int? {
        guard offset + 4 <= bytes.count, bytes[offset] == 0xFF, bytes[offset + 1] & 0xE0 == 0xE0 else { return nil }
        let version = bytes[offset + 1] >> 3 & 3 // 3 is MPEG 1, 2 is MPEG 2, 0 is MPEG 2.5
        let layer = bytes[offset + 1] >> 1 & 3 // 1 is layer III
        let bitRate = Int(bytes[offset + 2] >> 4), sampleRate = Int(bytes[offset + 2] >> 2 & 3)
        guard version != 1, layer == 1, bitRate != 15, sampleRate != 3 else { return nil }
        let bitsPerSecond = (version == 3
            ? [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
            : [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160])[bitRate] * 1000
        let samplesPerSecond = [44_100, 48_000, 32_000][sampleRate] / (version == 3 ? 1 : version == 2 ? 2 : 4)
        return (version == 3 ? 144 : 72) * bitsPerSecond / samplesPerSecond + Int(bytes[offset + 2] >> 1 & 1)
    }

    /// AVIF and HEIC: an `ftyp` box with one of their brands, as its major brand or as another one. Before
    /// MP4, because such a file can have an `mp4` brand too.
    private static func heif(_ bytes: [UInt8]) -> SniffedFileType? {
        guard has("ftyp", in: bytes, at: 4) else { return nil }
        let brands = [8] + Array(stride(from: 16, to: min(boxSize(bytes), bytes.count, 256) - 3, by: 4))
        func hasBrand(_ names: [String]) -> Bool {
            brands.contains { offset in names.contains { has($0, in: bytes, at: offset) } }
        }
        if hasBrand(["avif", "avis"]) { return .avif }
        return hasBrand(["heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1"]) ? .heic : nil
    }

    /// Sound and video that the standard has no pattern for.
    private static func otherMedia(_ bytes: [UInt8]) -> SniffedFileType? {
        if has("ftypqt  ", in: bytes, at: 4) { return .quickTime }
        if has("ftypM4A ", in: bytes, at: 4) || has("ftypM4B ", in: bytes, at: 4) { return .m4a }
        // AAC in ADTS frames: twelve bits that are 1, then layer 0.
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] & 0xF6 == 0xF0 { return .aac }
        return nil
    }
}
