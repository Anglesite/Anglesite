#if canImport(Compression)
import Compression
#endif
import Foundation

/// A file in the gzip format (RFC 1952), such as the `sitemap.xml.gz` of a website.
enum GzipFile {
    /// Whether the bytes are such a file.
    static func isGzip(_ data: Data) -> Bool { data.starts(with: [0x1F, 0x8B, 8]) }

    /// What is in the file, or `nil` when it is damaged or larger than `limit`.
    ///
    /// No Linux or Windows app reads one yet, so there it is always `nil`.
    static func unpack(_ data: Data, limit: Int) -> Data? {
        let bytes = Data(data) // The indices start at 0.
        guard isGzip(bytes), bytes.count > 18 else { return nil }
        let flags = bytes[3]
        var start = 10
        if flags & 4 != 0 { start += 2 + Int(bytes[10]) + Int(bytes[11]) << 8 }
        // The name of the file, and a comment.
        for flag in [8, 16] as [UInt8] where flags & flag != 0 {
            guard start < bytes.count, let end = bytes[start...].firstIndex(of: 0) else { return nil }
            start = end + 1
        }
        if flags & 2 != 0 { start += 2 }
        guard start < bytes.count - 8 else { return nil }
        let size = bytes.suffix(4).reversed().reduce(0) { $0 << 8 | Int($1) }
        // Deflate can't pack better than about 1:1032, so an end that says more is wrong.
        guard size > 0, size <= limit, size / 1100 <= bytes.count else { return nil }
        #if canImport(Compression)
        let packed = bytes[start..<(bytes.count - 8)]
        var unpacked = Data(count: size)
        let written = unpacked.withUnsafeMutableBytes { target in
            packed.withUnsafeBytes { source in
                // Apple's name for raw deflate, with no zlib header.
                compression_decode_buffer(
                    target.bindMemory(to: UInt8.self).baseAddress!, size,
                    source.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written == size ? unpacked : nil
        #else
        return nil
        #endif
    }
}
