import Testing
import Foundation
@testable import AnglesiteCore

struct WorkerNameRenameTests {
    private func makeSource(siteConfig: String) throws -> URL {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try siteConfig.write(to: source.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        return source
    }

    @Test("Updates CF_PROJECT_NAME in .site-config without disturbing other keys")
    func updatesSiteConfig() throws {
        let source = try makeSource(siteConfig: "CF_PROJECT_NAME=old-name\nSITE_NAME=My Site\n")

        try WorkerNameRename.apply(newName: "new-name", siteDirectory: source)

        let config = try String(contentsOf: source.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(config == "CF_PROJECT_NAME=new-name\nSITE_NAME=My Site\n")
    }

    @Test("Rejects an invalid name before touching the file")
    func rejectsInvalidName() throws {
        let source = try makeSource(siteConfig: "CF_PROJECT_NAME=old-name\n")

        #expect(throws: WorkerNameRename.RenameError.invalidName("bad name!")) {
            try WorkerNameRename.apply(newName: "bad name!", siteDirectory: source)
        }
        #expect(try String(contentsOf: source.appendingPathComponent(".site-config"), encoding: .utf8) == "CF_PROJECT_NAME=old-name\n")
    }

    @Test("Records a name only for a site that has none (#2771)", arguments: [
        ("SITE_NAME=Blog\n", "blog"), ("CF_PROJECT_NAME=old-name\n", "old-name"),
    ])
    func recordsMissingName(config: String, expected: String) throws {
        let source = try makeSource(siteConfig: config)

        try WorkerNameRename.recordIfMissing("blog", siteDirectory: source)

        let updated = try String(contentsOf: source.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: updated) == expected)
        #expect(updated.hasPrefix(config))
    }

    @Test("Leaves a file that it can't read alone (#2771)")
    func keepsUnreadableFile() throws {
        let source = try makeSource(siteConfig: "")
        let file = source.appendingPathComponent(".site-config")
        let bytes = Data([0x53, 0x3D, 0xFF, 0xFE, 0x0A])
        try bytes.write(to: file)

        #expect(throws: (any Error).self) { try WorkerNameRename.recordIfMissing("blog", siteDirectory: source) }
        #expect(try Data(contentsOf: file) == bytes)
    }
}
