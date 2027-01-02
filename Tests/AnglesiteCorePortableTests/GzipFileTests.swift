import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Files in the gzip format")
struct GzipFileTests {
    // `printf 'pots and cups' | gzip -n`, and the same with a name in it.
    private static let plain = "H4sIAAAAAAAAAyvILylWSMxLUUguLSgGAMUKxDYNAAAA"
    private static let named = "H4sICDhwOGsAA3BvdHMudHh0ACvILylWSMxLUUguLSgGAMUKxDYNAAAA"

    @Test("A file is read, with a name in it and without", arguments: [plain, named])
    func unpack(packed: String) throws {
        let data = try #require(Data(base64Encoded: packed))
        #expect(GzipFile.isGzip(data))
        #if canImport(Compression)
        #expect(GzipFile.unpack(data, limit: 100) == Data("pots and cups".utf8))
        #endif
        #expect(GzipFile.unpack(data, limit: 5) == nil)
        #expect(GzipFile.unpack(data.prefix(20), limit: 100) == nil)
    }

    @Test("Another file isn't one")
    func others() {
        #expect(!GzipFile.isGzip(Data("<urlset>".utf8)))
        #expect(GzipFile.unpack(Data([0x1F, 0x8B, 8] + Array(repeating: 0xFF, count: 40)), limit: 100) == nil)
    }
}
