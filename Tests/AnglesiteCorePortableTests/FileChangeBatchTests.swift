import AnglesiteCore
import Foundation
import Testing

/// Which changes of files are changes that a publish sends.
@Suite("FileChangeBatch.changesSite")
struct FileChangeBatchTests {
    private let root = URL(fileURLWithPath: "/tmp/site-root")

    @Test("a full-rescan batch is always relevant, even with no paths")
    func fullRescanIsAlwaysRelevant() {
        let batch = FileChangeBatch(paths: [], needsFullRescan: true)
        #expect(batch.changesSite(in: root))
    }

    @Test("a change under an ignored top-level directory (.git) is not relevant")
    func gitDirectoryIsIgnored() {
        let batch = FileChangeBatch(
            paths: [root.appendingPathComponent(".git/index")], needsFullRescan: false
        )
        #expect(!batch.changesSite(in: root))
    }

    @Test("a change under each other ignored top-level directory is not relevant")
    func otherIgnoredDirectoriesAreIgnored() {
        for ignored in [".astro", "dist", "node_modules"] {
            let batch = FileChangeBatch(
                paths: [root.appendingPathComponent("\(ignored)/generated.js")], needsFullRescan: false
            )
            #expect(
                !batch.changesSite(in: root),
                "expected \(ignored) to be filtered out"
            )
        }
    }

    @Test("a change under src/ is relevant")
    func sourceChangeIsRelevant() {
        let batch = FileChangeBatch(
            paths: [root.appendingPathComponent("src/pages/about.astro")], needsFullRescan: false
        )
        #expect(batch.changesSite(in: root))
    }

    @Test("a batch mixing an ignored path and a relevant path is relevant")
    func mixedBatchIsRelevantIfAnyPathQualifies() {
        let batch = FileChangeBatch(
            paths: [
                root.appendingPathComponent(".git/index"),
                root.appendingPathComponent("src/pages/about.astro"),
            ],
            needsFullRescan: false
        )
        #expect(batch.changesSite(in: root))
    }

    @Test("a change outside sourceDirectory entirely is not relevant")
    func pathOutsideRootIsNotRelevant() {
        let batch = FileChangeBatch(
            paths: [URL(fileURLWithPath: "/tmp/somewhere-else/file.txt")], needsFullRescan: false
        )
        #expect(!batch.changesSite(in: root))
    }

    @Test("a change directly at sourceDirectory's root (no relative component) is relevant")
    func changeAtRootIsRelevant() {
        let batch = FileChangeBatch(paths: [root], needsFullRescan: false)
        #expect(batch.changesSite(in: root))
    }
}
