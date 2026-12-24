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
}
