#if canImport(Darwin) || canImport(Glibc)
import Foundation
import Synchronization
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore

@Suite("Rootfs template store")
struct RootfsTemplateStoreTests {
    /// The log of one start.
    private final class Log: Sendable {
        private let storage = Mutex<[String]>([])
        var lines: [String] { storage.withLock { $0 } }
        var percents: [Int] {
            lines.compactMap { if case .progress(let percent)? = ImagePreparationLog.event(in: $0) { percent } else { nil } }
        }
        var output: RootfsTemplateStore.Output { { line, _ in self.storage.withLock { $0.append(line) } } }
    }

    /// An unpack that waits until the test opens it.
    private final class Gate: Sendable {
        private let stream: AsyncStream<Void>
        private let continuation: AsyncStream<Void>.Continuation
        private let entered = Mutex(false)
        var isEntered: Bool { entered.withLock { $0 } }

        init() { (stream, continuation) = AsyncStream.makeStream() }
        func open() { continuation.finish() }
        func wait() async throws {
            entered.withLock { $0 = true }
            for await _ in stream {}
            try Task.checkCancellation()
        }
    }

    private struct Broken: Error {}

    private func withStoreRoot(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("anglesite-rootfs-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root)
    }

    private func names(in root: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
    }

    private func write(_ name: String, in root: URL, age: TimeInterval = 0) throws -> URL {
        let file = root.appendingPathComponent(name)
        try Data("x".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
        return file
    }

    // MARK: The unpack

    @Test("The first start unpacks the image, and the next one uses the result")
    func unpacksOnce() async throws {
        try await withStoreRoot { root in
            let store = RootfsTemplateStore()
            let first = Log(), second = Log()
            let template = try await store.template(digest: "sha256:abc", in: root, onOutput: first.output) { file, report in
                report(.totalItems(2))
                try Data("rootfs".utf8).write(to: file)
                report(.items(1))
                report(.items(1))
            }
            #expect(names(in: root) == ["rootfs-template-sha256-abc.ext4"])
            #expect(try Data(contentsOf: template) == Data("rootfs".utf8))
            #expect(first.lines.first == ImagePreparationLog.started)
            #expect(first.percents == [0, 50, 100])
            #expect(first.lines.last == ImagePreparationLog.finished)

            let again = try await store.template(digest: "sha256:abc", in: root, onOutput: second.output) { _, _ in
                Issue.record("unpacked a second time")
            }
            #expect(again == template)
            #expect(second.lines == ["[boot] reusing cached app rootfs"])
        }
    }

    @Test("Two windows share one unpack, and both see its progress")
    func windowsShare() async throws {
        try await withStoreRoot { root in
            let store = RootfsTemplateStore()
            let gate = Gate()
            let first = Log(), second = Log()
            async let one = store.template(digest: "a", in: root, onOutput: first.output) { file, report in
                report(.totalItems(10))
                report(.items(4))
                try await gate.wait()
                try Data().write(to: file)
                report(.items(6))
            }
            try await waitUntil("the unpack runs") { gate.isEntered }
            async let two = store.template(digest: "a", in: root, onOutput: second.output) { _, _ in
                Issue.record("unpacked a second time")
            }
            try await waitUntil("the second window gets the progress") { !second.percents.isEmpty }
            gate.open()
            let templates = try await [one, two]
            #expect(templates[0] == templates[1])
            #expect(first.percents == [0, 40, 100])
            #expect(second.lines.first == ImagePreparationLog.waiting)
            #expect(second.percents == [40, 100])
            #expect(second.lines.last == ImagePreparationLog.finished)
        }
    }

    @Test("A failed unpack leaves nothing, and the next start tries again")
    func failureIsRetried() async throws {
        try await withStoreRoot { root in
            let store = RootfsTemplateStore()
            await #expect(throws: Broken.self) {
                try await store.template(digest: "a", in: root, onOutput: Log().output) { file, _ in
                    try Data("half".utf8).write(to: file)
                    throw Broken()
                }
            }
            #expect(names(in: root).isEmpty)
            _ = try await store.template(digest: "a", in: root, onOutput: Log().output) { file, _ in
                try Data().write(to: file)
            }
            #expect(names(in: root) == ["rootfs-template-a.ext4"])
        }
    }

    @Test("An unpack that stops fails the start, and the next start doesn't wait for it")
    func stallFails() async throws {
        try await withStoreRoot { root in
            let limit = Duration.milliseconds(50)
            let store = RootfsTemplateStore(stallLimit: limit, stallCheckInterval: .milliseconds(5))
            let gate = Gate()
            await #expect(throws: RootfsTemplateStore.Stalled(limit: limit)) {
                try await store.template(digest: "a", in: root, onOutput: Log().output) { file, _ in
                    try Data("half".utf8).write(to: file)
                    try await gate.wait()
                }
            }
            // The stopped unpack is cancelled, so it also removes its files.
            try await waitUntil("the files are gone") { names(in: root).isEmpty }
            // On a busy machine this one can also go over so short a limit. That it runs is the point.
            let next = Gate()
            next.open()
            _ = try? await store.template(digest: "a", in: root, onOutput: Log().output) { _, _ in
                try await next.wait()
            }
            try await waitUntil("the next unpack runs") { next.isEntered }
        }
    }

    @Test("Every window that waits for a stopped unpack gets the same error")
    func stallFailsEveryWindow() async throws {
        try await withStoreRoot { root in
            let store = RootfsTemplateStore()
            let gate = Gate()
            let second = Log()
            let start: @Sendable (Log) async -> (any Error)? = { log in
                do {
                    _ = try await store.template(digest: "a", in: root, onOutput: log.output) { _, _ in
                        try await gate.wait()
                        // What the first window that sees a stall does, while these still wait. The real
                        // time limit can't make this order on a busy machine.
                        withUnsafeCurrentTask { $0?.cancel() }
                        try Task.checkCancellation()
                    }
                    return nil
                } catch { return error }
            }
            async let one = start(Log())
            try await waitUntil("the unpack runs") { gate.isEntered }
            async let two = start(second)
            try await waitUntil("the second window waits") { second.lines == [ImagePreparationLog.waiting] }
            gate.open()
            for error in await [one, two] {
                #expect(error is RootfsTemplateStore.Stalled)
            }
        }
    }

    @Test("Another process that finishes first wins, and its template stays")
    func otherProcessWins() async throws {
        try await withStoreRoot { root in
            let template = try await RootfsTemplateStore().template(digest: "a", in: root, onOutput: Log().output) { file, _ in
                try Data("ours".utf8).write(to: file)
                try Data("theirs".utf8).write(to: root.appendingPathComponent("rootfs-template-a.ext4"))
            }
            #expect(try Data(contentsOf: template) == Data("theirs".utf8))
            #expect(names(in: root) == ["rootfs-template-a.ext4"])
        }
    }

    @Test("The templates of other images go, and unfinished files and site files stay")
    func superseded() async throws {
        try await withStoreRoot { root in
            let current = try write("rootfs-template-new.ext4", in: root)
            _ = try write("rootfs-template-old.ext4", in: root)
            _ = try write("rootfs-template-new.building-1.ext4", in: root)
            _ = try write("rootfs-site.ext4", in: root)
            RootfsTemplateStore().removeSupersededTemplates(keeping: current, onOutput: Log().output)
            #expect(names(in: root) == ["rootfs-site.ext4", "rootfs-template-new.building-1.ext4", "rootfs-template-new.ext4"])
        }
    }

    // MARK: Abandoned files

    @Test("A file that a forced quit left goes at the next start, on the same day")
    func abandonedFileGoes() async throws {
        try await withStoreRoot { root in
            _ = try write("rootfs-template-a.building-1.ext4", in: root)
            _ = try write("rootfs-template-a.building-1.ext4.lock", in: root)
            let log = Log()
            RootfsTemplateStore.removeAbandonedFiles(in: root, onOutput: log.output)
            #expect(names(in: root).isEmpty)
            #expect(log.lines == ["[boot] removed 1 unfinished rootfs file(s) from a start that was interrupted"])
        }
    }

    @Test("A file that somebody still writes stays, however old it is")
    func lockedFileStays() async throws {
        try await withStoreRoot { root in
            _ = try write("rootfs-template-a.building-1.ext4", in: root, age: 1_000_000)
            let lockFile = try write("rootfs-template-a.building-1.ext4.lock", in: root, age: 1_000_000)
            var lock = RootfsTemplateStore.FileLock(lockFile, create: false)
            #expect(lock != nil)
            RootfsTemplateStore.removeAbandonedFiles(in: root, onOutput: Log().output)
            #expect(names(in: root).count == 2)

            lock = nil
            RootfsTemplateStore.removeAbandonedFiles(in: root, onOutput: Log().output)
            #expect(names(in: root).isEmpty)
        }
    }

    @Test("A released lock is free, also while a child process still has a copy of its descriptor")
    func releasedLockIsFree() async throws {
        try await withStoreRoot { root in
            let file = try write("rootfs-template-a.building-1.ext4.lock", in: root)
            var lock = try #require(RootfsTemplateStore.FileLock(file, create: false)) as RootfsTemplateStore.FileLock?
            // A process that starts gets a copy of each descriptor, and has it until its program runs.
            let copy = dup(try #require(lock?.descriptor))
            defer { close(copy) }
            #expect(RootfsTemplateStore.FileLock(file, create: false) == nil)
            lock = nil
            #expect(RootfsTemplateStore.FileLock(file, create: false) != nil)
        }
    }

    @Test("The store holds the lock of the file that it unpacks")
    func runningUnpackIsLocked() async throws {
        try await withStoreRoot { root in
            let gate = Gate()
            async let template = RootfsTemplateStore().template(digest: "a", in: root, onOutput: Log().output) { file, _ in
                try Data().write(to: file)
                try await gate.wait()
            }
            try await waitUntil("the unpack runs") { gate.isEntered }
            RootfsTemplateStore.removeAbandonedFiles(in: root, now: .distantFuture, onOutput: Log().output)
            #expect(names(in: root).count == 2)
            gate.open()
            _ = try await template
            #expect(names(in: root) == ["rootfs-template-a.ext4"])
        }
    }

    @Test("A file from an older version, which has no lock, goes only after a day without a change")
    func unlockedFileWaitsADay() async throws {
        try await withStoreRoot { root in
            _ = try write("rootfs-template-a.building-new.ext4", in: root, age: 60 * 60)
            _ = try write("rootfs-template-a.building-old.ext4", in: root, age: 25 * 60 * 60)
            _ = try write("rootfs-template-b.building-new.ext4.lock", in: root)
            _ = try write("rootfs-template-b.building-old.ext4.lock", in: root, age: 25 * 60 * 60)
            RootfsTemplateStore.removeAbandonedFiles(in: root, onOutput: Log().output)
            #expect(names(in: root) == ["rootfs-template-a.building-new.ext4", "rootfs-template-b.building-new.ext4.lock"])
        }
    }
}
#endif
