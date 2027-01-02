import Foundation

/// Takes what a camera or a phone wrote into a picture out of it, such as the place where it was taken
/// (#569). On Linux and Windows a picture goes into the site as it is, where the Mac makes a new one with
/// `ImageOptimizer`. The pixels don't change.
///
/// What stays: the colors' profile, which way is up, and the names of the author and of the owner of the
/// rights.
enum ImagePersonalData {
    /// The same picture without it.
    ///
    /// - Parameters:
    ///   - image: The file's bytes.
    ///   - type: What they are.
    /// - Returns: The new bytes, or `nil` when it can't be taken out.
    static func removed(from image: Data, type: SniffedFileType) -> Data? {
        let bytes = [UInt8](image)
        return switch type {
        case .jpeg: jpeg(bytes)
        case .png: png(bytes)
        case .webp: webp(bytes)
        // It can be anywhere in the file, and the file says where with offsets.
        case .avif: contains(bytes, "Exif") || contains(bytes, "application/rdf+xml") ? nil : image
        case .gif: contains(bytes, "XMP DataXMP") ? nil : image
        default: nil
        }
    }

    private static func contains(_ bytes: [UInt8], _ text: String) -> Bool {
        Data(bytes).range(of: Data(text.utf8)) != nil
    }

    private static func number(_ bytes: ArraySlice<UInt8>, littleEndian: Bool = false) -> Int {
        (littleEndian ? Array(bytes.reversed()) : Array(bytes)).reduce(0) { $0 << 8 | Int($1) }
    }

    private static func big(_ number: Int, _ count: Int) -> [UInt8] {
        (0..<count).reversed().map { UInt8(truncatingIfNeeded: number >> ($0 * 8)) }
    }

    // MARK: JPEG

    /// Keeps the parts that make the picture. A phone can put more pictures after the first one, each with
    /// its own data, so the file ends at the end of the first.
    private static func jpeg(_ bytes: [UInt8]) -> Data? {
        guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var result: [UInt8] = [0xFF, 0xD8]
        var place = 2
        var hasNewExif = false
        while place + 1 < bytes.count {
            guard bytes[place] == 0xFF else { return nil }
            let marker = bytes[place + 1]
            // Any number of these can come before a marker.
            if marker == 0xFF {
                place += 1
                continue
            }
            if marker == 0xD9 { return Data(result + [0xFF, 0xD9]) }
            guard place + 4 <= bytes.count else { return nil }
            let end = place + 2 + number(bytes[place + 2..<place + 4])
            guard end >= place + 4, end <= bytes.count else { return nil }
            let body = bytes[place + 4..<end]
            switch marker {
            case 0xE1:
                if !hasNewExif, body.starts(with: Array("Exif\0\0".utf8)), let exif = exif(from: Array(body.dropFirst(6))) {
                    let new = Array("Exif\0\0".utf8) + exif
                    result += [0xFF, 0xE1, UInt8((new.count + 2) >> 8), UInt8((new.count + 2) & 0xFF)] + new
                    hasNewExif = true
                }
            case 0xE2: if body.starts(with: Array("ICC_PROFILE\0".utf8)) { result += bytes[place..<end] }
            // JFIF and Adobe say how to read the colors. The other application parts and the comments go.
            case 0xE0, 0xEE: result += bytes[place..<end]
            case 0xE3...0xED, 0xEF, 0xFE: break
            default: result += bytes[place..<end]
            }
            place = end
            guard marker == 0xDA else { continue }
            // The picture itself, in which 0xFF comes only before a 0 or a restart mark.
            let start = place
            while place + 1 < bytes.count, bytes[place] != 0xFF || bytes[place + 1] == 0 || (0xD0...0xD7).contains(bytes[place + 1]) { place += 1 }
            result += bytes[start..<place]
        }
        return nil
    }

    /// A new, small Exif part with the direction and the names, or `nil` when the old one has none of them.
    private static func exif(from tiff: [UInt8]) -> [UInt8]? {
        let isLittle = tiff.starts(with: Array("II".utf8))
        guard tiff.count >= 8, isLittle || tiff.starts(with: Array("MM".utf8)) else { return nil }
        func value(_ place: Int, _ count: Int) -> Int? {
            place >= 0 && place + count <= tiff.count ? number(tiff[place..<place + count], littleEndian: isLittle) : nil
        }
        guard let start = value(4, 4), let count = value(start, 2) else { return nil }
        var direction: Int?
        var names: [(tag: Int, text: [UInt8])] = []
        for entry in (0..<count).map({ start + 2 + $0 * 12 }) {
            guard let tag = value(entry, 2), let type = value(entry + 2, 2), let length = value(entry + 4, 4) else { return nil }
            if tag == 0x0112, type == 3 { direction = value(entry + 8, 2).flatMap { (1...8).contains($0) ? $0 : nil } }
            // The artist and the copyright.
            guard tag == 0x013B || tag == 0x8298, type == 2, (1...2000).contains(length),
                  let place = length > 4 ? value(entry + 8, 4) : entry + 8, place + length <= tiff.count else { continue }
            names.append((tag, Array(tiff[place..<place + length])))
        }
        guard direction != nil || !names.isEmpty else { return nil }

        let entries = (direction == nil ? 0 : 1) + names.count
        var (table, texts) = ([UInt8](), [UInt8]())
        let textStart = 8 + 2 + entries * 12 + 4
        if let direction { table += big(0x0112, 2) + big(3, 2) + big(1, 4) + big(direction, 2) + [0, 0] }
        for name in names.sorted(by: { $0.tag < $1.tag }) {
            table += big(name.tag, 2) + big(2, 2) + big(name.text.count, 4)
            if name.text.count > 4 {
                table += big(textStart + texts.count, 4)
                texts += name.text + (name.text.count.isMultiple(of: 2) ? [] : [0])
            } else {
                table += name.text + Array(repeating: 0, count: 4 - name.text.count)
            }
        }
        return Array("MM".utf8) + [0, 42] + big(8, 4) + big(entries, 2) + table + big(0, 4) + texts
    }

    // MARK: PNG and WebP

    private static func png(_ bytes: [UInt8]) -> Data? {
        var result = Array(bytes.prefix(8))
        var place = 8
        while place + 12 <= bytes.count {
            let end = place + 12 + number(bytes[place..<place + 4])
            guard end <= bytes.count else { return nil }
            let kind = String(decoding: bytes[place + 4..<place + 8], as: UTF8.self)
            let isText = ["tEXt", "zTXt", "iTXt"].contains(kind)
            let keyword = String(decoding: bytes[place + 8..<end - 4].prefix { $0 != 0 }, as: UTF8.self)
            if kind == "eXIf" {
                if let exif = exif(from: Array(bytes[place + 8..<end - 4])) {
                    let part = Array("eXIf".utf8) + exif
                    result += big(exif.count, 4) + part + big(Int(checksum(part)), 4)
                }
            } else if !isText || ["Author", "Copyright", "Title"].contains(keyword) {
                result += bytes[place..<end]
            }
            if kind == "IEND" { return Data(result) }
            place = end
        }
        return nil
    }

    /// The CRC-32 of a part of a PNG (https://www.w3.org/TR/png-3/#5CRC-algorithm).
    private static func checksum(_ bytes: [UInt8]) -> UInt32 {
        ~bytes.reduce(UInt32.max) { crc, byte in
            (0..<8).reduce(crc ^ UInt32(byte)) { crc, _ in crc & 1 == 1 ? crc >> 1 ^ 0xEDB8_8320 : crc >> 1 }
        }
    }

    private static func webp(_ bytes: [UInt8]) -> Data? {
        var chunks: [UInt8] = []
        var header: Int?
        var place = 12
        while place + 8 <= bytes.count {
            let size = number(bytes[place + 4..<place + 8], littleEndian: true)
            let end = place + 8 + size + size % 2
            // The last byte of the file can be missing when it is only there for an even length.
            guard place + 8 + size <= bytes.count else { return nil }
            var chunk = Array(bytes[place..<min(end, bytes.count)])
            switch String(decoding: chunk.prefix(4), as: UTF8.self) {
            case "XMP ": break
            case "EXIF":
                // Some apps put the name of the part in front, as in a JPEG.
                let name = Array("Exif\0\0".utf8)
                let old = chunk[8..<8 + size]
                guard let header, let exif = exif(from: Array(old.starts(with: name) ? old.dropFirst(name.count) : old)) else { break }
                chunks[header] |= 0b0000_1000
                chunks += Array("EXIF".utf8) + big(exif.count, 4).reversed() + exif + (exif.count.isMultiple(of: 2) ? [] : [0])
            case "VP8X" where chunk.count > 8:
                // The flags that say that the file has the two.
                chunk[8] &= ~0b0000_1100
                header = chunks.count + 8
                chunks += chunk
            default: chunks += chunk
            }
            place = end
        }
        guard !chunks.isEmpty else { return nil }
        let size = chunks.count + 4
        return Data(Array("RIFF".utf8) + (0..<4).map { UInt8(truncatingIfNeeded: size >> ($0 * 8)) } + Array("WEBP".utf8) + chunks)
    }
}
