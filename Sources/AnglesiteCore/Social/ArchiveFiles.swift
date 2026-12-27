#if canImport(Compression)
import Compression
#endif
import Foundation

/// The files in something the owner downloaded: a ZIP file, or the folder it unpacks to (#2693).
/// Safari unpacks a download by itself, so the owner can have either one.
///
/// It reads one file at a time into memory and unpacks nothing to disk. An account archive holds
/// private posts too, and they must not end up in the site or in a temporary folder.
struct ArchiveFiles: Sendable {
    enum Failure: Error, Equatable {
        /// Not a ZIP file, or a download that stopped early.
        case unreadable
        /// The ZIP file is larger than this reader supports (ZIP64). Its folder can still be read.
        case tooLarge
    }

    private enum Storage: Sendable {
        case folder(URL)
        case zip(Data, [String: ZipEntry])
    }

    private struct ZipEntry {
        let method: Int
        let packedSize: Int
        let size: Int
        let headerOffset: Int
    }

    /// Ends the app's access to a file that the owner chose, once nothing reads it any more.
    private final class Access: Sendable {
        private let release: @Sendable () -> Void
        init(_ release: @escaping @Sendable () -> Void) { self.release = release }
        deinit { release() }
    }

    private let storage: Storage
    private let access: Access

    /// - Parameters:
    ///   - url: The ZIP file or the folder.
    ///   - release: Runs when the last copy of this value is gone, and when it can't be made.
    init(at url: URL, release: @escaping @Sendable () -> Void = {}) throws {
        access = Access(release)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw Failure.unreadable
        }
        if isDirectory.boolValue {
            storage = .folder(url)
        } else {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            storage = .zip(data, try Self.entries(in: data))
        }
    }

    /// The size of the file at `path`, or `nil` when there is none.
    func size(of path: String) -> Int? {
        switch storage {
        case .folder(let root):
            guard let url = Self.file(path, in: root),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { return nil }
            return values.fileSize
        case .zip(_, let entries):
            return entries[path]?.size
        }
    }

    /// The contents of the file at `path`, or `nil` when there is none.
    /// - Throws: ``Failure/unreadable`` when it is there but damaged.
    func contents(of path: String) throws -> Data? {
        switch storage {
        case .folder(let root):
            guard size(of: path) != nil, let url = Self.file(path, in: root) else { return nil }
            return try Data(contentsOf: url, options: .mappedIfSafe)
        case .zip(let data, let entries):
            return try entries[path].map { try Self.unpack($0, from: data) }
        }
    }

    /// `path` under `root`, unless it leaves it, also through a symbolic link.
    private static func file(_ path: String, in root: URL) -> URL? {
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        let url = root.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
        return url.path.hasPrefix(root.path + "/") ? url : nil
    }

    // MARK: ZIP

    private static func entries(in data: Data) throws -> [String: ZipEntry] {
        // The end record is the last one, before a comment of 65,535 bytes at most.
        let endSize = 22
        guard data.count >= endSize else { throw Failure.unreadable }
        let first = max(0, data.count - endSize - 0xFFFF)
        guard let end = stride(from: data.count - endSize, through: first, by: -1)
            .first(where: { data.littleEndian($0, 4) == 0x0605_4B50 }) else { throw Failure.unreadable }
        let count = data.littleEndian(end + 10, 2), start = data.littleEndian(end + 16, 4)
        guard count != 0xFFFF, start != 0xFFFF_FFFF else { throw Failure.tooLarge }

        var entries: [String: ZipEntry] = [:]
        var offset = start
        for _ in 0..<count {
            guard offset + 46 <= data.count, data.littleEndian(offset, 4) == 0x0201_4B50 else { throw Failure.unreadable }
            let entry = ZipEntry(
                method: data.littleEndian(offset + 10, 2), packedSize: data.littleEndian(offset + 20, 4),
                size: data.littleEndian(offset + 24, 4), headerOffset: data.littleEndian(offset + 42, 4))
            guard ![entry.packedSize, entry.size, entry.headerOffset].contains(0xFFFF_FFFF) else { throw Failure.tooLarge }
            let nameEnd = offset + 46 + data.littleEndian(offset + 28, 2)
            guard nameEnd <= data.count else { throw Failure.unreadable }
            let name = String(decoding: data.bytes(from: offset + 46, to: nameEnd), as: UTF8.self)
            entries[name] = entry
            offset = nameEnd + data.littleEndian(offset + 30, 2) + data.littleEndian(offset + 32, 2)
        }
        return entries
    }

    private static func unpack(_ entry: ZipEntry, from data: Data) throws -> Data {
        let header = entry.headerOffset
        guard header + 30 <= data.count, data.littleEndian(header, 4) == 0x0403_4B50 else { throw Failure.unreadable }
        let start = header + 30 + data.littleEndian(header + 26, 2) + data.littleEndian(header + 28, 2)
        guard start + entry.packedSize <= data.count else { throw Failure.unreadable }
        let packed = data.bytes(from: start, to: start + entry.packedSize)
        switch entry.method {
        case 0 where packed.count == entry.size: return Data(packed)
        case 8: return try inflate(packed, size: entry.size)
        default: throw Failure.unreadable
        }
    }

    private static func inflate(_ packed: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        // Deflate can't pack better than about 1:1032, so a header that says more is wrong, and must
        // not make the app ask for that much memory.
        guard !packed.isEmpty, size / 1100 <= packed.count else { throw Failure.unreadable }
        #if canImport(Compression)
        var unpacked = Data(count: size)
        let written = unpacked.withUnsafeMutableBytes { target in
            packed.withUnsafeBytes { source in
                // Apple's name for the raw deflate that a ZIP file holds, with no zlib header.
                compression_decode_buffer(
                    target.bindMemory(to: UInt8.self).baseAddress!, size,
                    source.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw Failure.unreadable }
        return unpacked
        #else
        // No Linux app opens an archive yet. A folder works.
        throw Failure.unreadable
        #endif
    }
}

private extension Data {
    /// The unsigned number in the `length` bytes at `offset`, counted from the start. The caller has
    /// checked that they are there.
    func littleEndian(_ offset: Int, _ length: Int) -> Int {
        (0..<length).reduce(0) { $0 | Int(self[startIndex + offset + $1]) << (8 * $1) }
    }

    func bytes(from start: Int, to end: Int) -> Data {
        self[startIndex + start ..< startIndex + end]
    }
}
