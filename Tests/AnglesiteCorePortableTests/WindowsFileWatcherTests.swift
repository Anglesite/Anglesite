#if os(Windows)
import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore

/// The Windows side of `SiteFileWatching`, with real folders.
@Suite("WindowsFileWatcher")
final class WindowsFileWatcherTests {
    private final class Batches: @unchecked Sendable {
        private let lock = NSLock()
        private var batches: [FileChangeBatch] = []
        func add(_ batch: FileChangeBatch) { lock.withLock { batches.append(batch) } }
        var all: [FileChangeBatch] { lock.withLock { batches } }
        var needsFullRescan: Bool { all.contains(where: \.needsFullRescan) }
        func has(_ file: URL) -> Bool { all.contains { $0.paths.contains { $0.path == file.path } } }
    }

    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("w-watch-\(UUID().uuidString)", isDirectory: true)
    private let batches = Batches()
    private let watcher = WindowsFileWatcher()

    init() throws {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("src/content"), withIntermediateDirectories: true)
    }

    deinit {
        watcher.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func start() throws { try watcher.start(root: root) { [batches] in batches.add($0) } }

    @Test("a new, changed and deleted file in a subfolder is reported by its path", .timeLimit(.minutes(1)))
    func files() async throws {
        let file = root.appendingPathComponent("src/content/Über uns.md")
        try start()
        try Data("one".utf8).write(to: file)
        try await waitUntil("the new file", timeout: .seconds(10)) { batches.has(file) }
        #expect(!batches.needsFullRescan)
        #expect(SiteIndexPaths.relativePOSIXPath(of: try #require(batches.all.first?.paths.first), under: root) == "src/content/Über uns.md")

        let count = batches.all.count
        try FileManager.default.removeItem(at: file)
        try await waitUntil("the deleted file", timeout: .seconds(10)) { batches.all.count > count }
        #expect(!batches.needsFullRescan)
    }

    @Test("a folder that appears or goes asks for a full rescan", .timeLimit(.minutes(1)))
    func folders() async throws {
        try start()
        let folder = root.appendingPathComponent("src/posts", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try await waitUntil("the new folder", timeout: .seconds(10)) { batches.needsFullRescan }

        // Its files are watched too.
        let file = folder.appendingPathComponent("first.md")
        try Data("x".utf8).write(to: file)
        try await waitUntil("a file in it", timeout: .seconds(10)) { batches.has(file) }

        let count = batches.all.count
        try FileManager.default.removeItem(at: folder)
        try await waitUntil("the deleted folder", timeout: .seconds(10)) {
            batches.all.dropFirst(count).contains(where: \.needsFullRescan)
        }
    }

    @Test("changes in a folder that the index skips are left out", .timeLimit(.minutes(1)))
    func skipped() async throws {
        try start()
        let modules = root.appendingPathComponent("node_modules/pkg", isDirectory: true)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        try Data("noise".utf8).write(to: modules.appendingPathComponent("index.js"))
        // Windows reports changes in order, so this one comes last.
        let file = root.appendingPathComponent("last.md")
        try Data("x".utf8).write(to: file)
        try await waitUntil("the last file", timeout: .seconds(10)) { batches.has(file) }
        #expect(Set(batches.all.flatMap(\.paths).map(\.path)) == [file.path])
        #expect(!batches.needsFullRescan)
    }

    @Test("more changes than Windows can list ask for a full rescan", .timeLimit(.minutes(1)))
    func overflow() async throws {
        let blocked = DispatchSemaphore(value: 0)
        let batches = batches
        try watcher.start(root: root) { batch in
            batches.add(batch)
            if batches.all.count == 1 { blocked.wait() }
        }
        try Data("x".utf8).write(to: root.appendingPathComponent("first.md"))
        try await waitUntil("the first batch", timeout: .seconds(10)) { batches.all.count == 1 }
        // The watcher waits in the callback, so these stay in Windows' own memory of 64 KB.
        for index in 0..<1500 {
            try Data().write(to: root.appendingPathComponent("\(index)-\(String(repeating: "n", count: 60)).md"))
        }
        blocked.signal()
        try await waitUntil("the rescan", timeout: .seconds(10)) { batches.needsFullRescan }
    }

    @Test("nothing comes after stop, and a second start watches again", .timeLimit(.minutes(1)))
    func stopAndStart() async throws {
        try start()
        try Data("x".utf8).write(to: root.appendingPathComponent("before.md"))
        watcher.stop()
        watcher.stop()
        let count = batches.all.count
        try Data("x".utf8).write(to: root.appendingPathComponent("stopped.md"))
        try await Task.sleep(for: .seconds(1)) // sleep-is-subject: nothing may come, so there is no event to wait for
        #expect(batches.all.count == count)

        try start()
        let file = root.appendingPathComponent("after.md")
        try Data("x".utf8).write(to: file)
        try await waitUntil("the file after the second start", timeout: .seconds(10)) { batches.has(file) }
    }

    @Test("a folder that isn't there can't be watched")
    func missing() {
        #expect(throws: WindowsFileWatcher.Failure.self) {
            try watcher.start(root: root.appendingPathComponent("no such folder")) { _ in }
        }
        #expect(PlatformFileWatcher.make() is WindowsFileWatcher)
    }
}
#endif
