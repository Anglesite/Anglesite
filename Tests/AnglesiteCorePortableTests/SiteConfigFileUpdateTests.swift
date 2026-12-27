import Foundation
import Testing
@testable import AnglesiteCore

/// `SiteConfigFile.update`, the one way the app changes a site's `.site-config`: writers of
/// different keys never lose each other's lines, and a file that can't be read is never replaced.
struct SiteConfigFileUpdateTests {
    private func tempSite(_ contents: String? = nil) throws -> (site: URL, file: URL) {
        let site = FileManager.default.temporaryDirectory
            .appendingPathComponent("site-config-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        let file = site.appendingPathComponent(".site-config")
        if let contents { try Data(contents.utf8).write(to: file) }
        return (site, file)
    }

    @Test("updates of different keys at the same time all reach the file")
    func overlappingUpdatesKeepEveryKey() async throws {
        let (site, file) = try tempSite("SITE_NAME=Acme\n")
        defer { try? FileManager.default.removeItem(at: site) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<60 {
                group.addTask {
                    try SiteConfigFile.update(in: site) { $0 = SiteConfigFile.upsert([("KEY_\(n)", "\(n)")], into: $0) }
                }
            }
            try await group.waitForAll()
        }
        let lines = Set(try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init))
        #expect(lines == Set(["SITE_NAME=Acme"] + (0..<60).map { "KEY_\($0)=\($0)" }))
    }

    @Test("a file that can't be read is left as it is")
    func unreadableFileIsKept() throws {
        let (site, file) = try tempSite()
        defer { try? FileManager.default.removeItem(at: site) }
        let notText = Data([0x53, 0x3D, 0xFF, 0xFE, 0x0A])
        try notText.write(to: file)
        #expect(throws: (any Error).self) {
            try SiteConfigFile.update(in: site) { $0 = SiteConfigFile.upsert([("LANG", "en")], into: $0) }
        }
        #expect(try Data(contentsOf: file) == notText)
    }

    @Test("a missing file reads as empty, and is made only when there is something to write")
    func missingFile() throws {
        let (site, file) = try tempSite()
        defer { try? FileManager.default.removeItem(at: site) }
        var read: String?
        #expect(try SiteConfigFile.update(in: site) { read = $0 } == false)
        #expect(read == "")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try SiteConfigFile.update(in: site) { $0 = "LANG=en\n" })
        #expect(try String(contentsOf: file, encoding: .utf8) == "LANG=en\n")
    }

    @Test("an edit that changes nothing doesn't write the file")
    func unchangedContentsAreNotWritten() throws {
        let (site, file) = try tempSite("LANG=en\n")
        defer { try? FileManager.default.removeItem(at: site) }
        let old = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        #expect(try SiteConfigFile.update(in: site) { $0 = SiteConfigFile.upsert([("LANG", "en")], into: $0) } == false)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date == old)
    }

    @Test("an edit that throws writes nothing")
    func throwingEditWritesNothing() throws {
        struct Stop: Error {}
        let (site, file) = try tempSite("LANG=en\n")
        defer { try? FileManager.default.removeItem(at: site) }
        #expect(throws: Stop.self) {
            try SiteConfigFile.update(in: site) {
                $0 = "LANG=fr\n"
                throw Stop()
            }
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "LANG=en\n")
    }
}
