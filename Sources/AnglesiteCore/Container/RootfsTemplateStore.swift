// Only the Mac's container runtime uses this store. It needs `flock`, so it isn't built on Windows.
#if canImport(Darwin) || canImport(Glibc)
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import Synchronization

/// Keeps one unpacked root filesystem (a "template") per container image, for the site boots to clone.
///
/// The unpack is the slow part of the first start after an install or an update that has a new image.
/// So it runs one time per image, all windows of the app share it, its progress goes to the log of
/// each of them, and a start that stops there fails with an error instead of waiting forever.
///
/// The unpack itself comes in as a closure. CI never compiles AnglesiteContainer, so everything that
/// can be wrong around that closure is here, under `swift test`.
public actor RootfsTemplateStore {
    /// Receives the boot-log lines of one start.
    public typealias Output = @Sendable (String, LogCenter.Stream) -> Void

    /// Unpacks an image to a file that doesn't exist yet, and reports its progress as it goes.
    public typealias Unpack = @Sendable (
        _ destination: URL, _ report: @escaping @Sendable (ImagePreparationProgress.Update) -> Void
    ) async throws -> Void

    /// The unpack did nothing for too long.
    public struct Stalled: Error, Equatable, CustomStringConvertible {
        /// The time without progress after which a start gives up.
        public let limit: Duration
        /// The technical reason, for the log and Show Details.
        public var description: String {
            "the unpack of the container image made no progress for \(limit.components.seconds) seconds"
        }
    }

    private struct Job {
        let preparation: Preparation
        let task: Task<Void, Error>
    }

    private static let prefix = "rootfs-template-"
    private static let buildingMarker = ".building-"
    private static let templateSuffix = ".ext4"
    private static let lockSuffix = ".lock"
    /// Older versions of the app wrote a building file with no lock. A writer changes its file all the
    /// time, so a file with no change for this long has no writer.
    private static let unlockedFileLifetime: TimeInterval = 24 * 60 * 60

    private let stallLimit: Duration
    private let stallCheckInterval: Duration
    private var jobs: [URL: Job] = [:]

    /// Creates a store. A process must share one, or two windows can unpack the same image.
    ///
    /// - Parameters:
    ///   - stallLimit: How long an unpack can go without progress. The longest step without any is the
    ///     first read of the image, which takes seconds. Sleep of the Mac doesn't count.
    ///   - stallCheckInterval: How often a start looks at that.
    public init(stallLimit: Duration = .seconds(300), stallCheckInterval: Duration = .seconds(5)) {
        self.stallLimit = stallLimit
        self.stallCheckInterval = stallCheckInterval
    }

    /// Returns the template of an image, and unpacks the image first if this Mac has none.
    ///
    /// - Parameters:
    ///   - digest: The digest of the image. It is the identity of the template.
    ///   - storeRoot: The folder of the templates.
    ///   - onOutput: Gets the log lines of this start, with the progress (see ``ImagePreparationLog``).
    ///   - unpack: Unpacks the image. Not called if a template exists or another start unpacks it.
    /// - Returns: The template. It never changes, so clone it and don't mount it.
    /// - Throws: ``Stalled``, or the error of `unpack`. The next call tries again.
    public func template(
        digest: String, in storeRoot: URL, onOutput: @escaping Output, unpack: @escaping Unpack
    ) async throws -> URL {
        Self.removeAbandonedFiles(in: storeRoot, onOutput: onOutput)
        let stem = Self.prefix + digest.replacingOccurrences(of: ":", with: "-")
        let template = storeRoot.appendingPathComponent(stem + Self.templateSuffix)
        if FileManager.default.fileExists(atPath: template.path) {
            onOutput("[boot] reusing cached app rootfs", .stdout)
            return template
        }

        let job: Job
        if let existing = jobs[template] {
            onOutput(ImagePreparationLog.waiting, .stdout)
            existing.preparation.add(onOutput)
            job = existing
        } else {
            onOutput(ImagePreparationLog.started, .stdout)
            let preparation = Preparation(output: onOutput)
            let building = storeRoot.appendingPathComponent(
                stem + Self.buildingMarker + UUID().uuidString + Self.templateSuffix)
            job = Job(preparation: preparation, task: Task {
                try await Self.build(template, through: building) { try await unpack($0, preparation.report) }
            })
            jobs[template] = job
        }

        defer {
            // Only this job: after a failure, another window can already have started the next one.
            if jobs[template]?.preparation === job.preparation { jobs[template] = nil }
        }
        do {
            try await wait(for: job)
        } catch {
            // Only a stall cancels the job. So if another window saw the stall first and the job then
            // ended as cancelled, this start gets the same error as that one.
            guard error is Stalled || job.task.isCancelled else { throw error }
            // If the unpack does continue, it ends at its next file and removes what it wrote.
            job.task.cancel()
            throw Stalled(limit: stallLimit)
        }
        onOutput(ImagePreparationLog.finished, .stdout)
        return template
    }

    /// Removes the templates of other images. The sites run from their own clones, so this is safe as
    /// soon as the clone of this start exists. It leaves the files that another process still writes.
    ///
    /// - Parameters:
    ///   - current: The template to keep.
    ///   - onOutput: Gets a log line if this removed something, or couldn't.
    public nonisolated func removeSupersededTemplates(keeping current: URL, onOutput: Output) {
        var removed = 0
        for file in Self.files(in: current.deletingLastPathComponent())
        where file.lastPathComponent != current.lastPathComponent
            && file.lastPathComponent.hasSuffix(Self.templateSuffix)
            && !file.lastPathComponent.contains(Self.buildingMarker) {
            do {
                try FileManager.default.removeItem(at: file)
                removed += 1
            } catch {
                onOutput(ConsoleLevel.warn.marking("[boot] stale rootfs-template cleanup failed for \(file.lastPathComponent): \(error)"), .stderr)
            }
        }
        if removed > 0 {
            onOutput("[boot] reclaimed \(removed) superseded rootfs template(s)", .stdout)
        }
    }

    // MARK: - The unpack

    /// Unpacks into `building` and moves the result to `template`, so a template is always complete.
    private static func build(
        _ template: URL, through building: URL, unpack: (URL) async throws -> Void
    ) async throws {
        let fileManager = FileManager.default
        // The lock comes before the file: a building file with a free lock has lost its writer.
        let lockFile = lockFile(of: building)
        let lock = FileLock(lockFile, create: true)
        defer {
            try? fileManager.removeItem(at: building)
            try? fileManager.removeItem(at: lockFile)
            withExtendedLifetime(lock) {}
        }
        try await unpack(building)

        // Another process of the app can finish first. Its template is equal, because the digest is the
        // identity, so use it. The move can also lose that race, after the look.
        guard !fileManager.fileExists(atPath: template.path) else { return }
        do {
            try fileManager.moveItem(at: building, to: template)
        } catch {
            guard fileManager.fileExists(atPath: template.path) else { throw error }
        }
    }

    /// Waits for the job, or for the moment that it has made no progress for `stallLimit`.
    ///
    /// Not a task group: a group waits for all its children, and a job that hangs never ends. It also
    /// doesn't end when the caller is cancelled, as before: the runtime itself stops a start that it no
    /// longer needs, and the unpack is useful for the next one.
    private func wait(for job: Job) async throws {
        let limit = stallLimit
        let interval = stallCheckInterval
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once(continuation)
            let watcher = Task {
                while job.preparation.idleTime < limit {
                    try await Task.sleep(for: interval, clock: .suspending)
                }
                once.resume(with: .failure(Stalled(limit: limit)))
            }
            Task {
                let result = await job.task.result
                watcher.cancel()
                once.resume(with: result)
            }
        }
    }

    /// Resumes a continuation with the first result only.
    private final class Once: Sendable {
        private let continuation: Mutex<CheckedContinuation<Void, Error>?>

        init(_ continuation: CheckedContinuation<Void, Error>) {
            self.continuation = Mutex(continuation)
        }

        func resume(with result: Result<Void, Error>) {
            continuation.withLock { waiting in
                defer { waiting = nil }
                return waiting
            }?.resume(with: result)
        }
    }

    /// The progress of one unpack, for all the starts that wait for it.
    private final class Preparation: Sendable {
        private struct State {
            var progress = ImagePreparationProgress()
            var loggedPercent: Int?
            var lastUpdate = SuspendingClock.now
            var outputs: [Output]
        }

        /// Fifty lines for one unpack: enough to see it move, and few enough to read the rest of the log.
        private static let percentStep = 2

        private let state: Mutex<State>

        init(output: @escaping Output) {
            state = Mutex(State(outputs: [output]))
        }

        var idleTime: Duration { SuspendingClock.now - state.withLock { $0.lastUpdate } }

        func add(_ output: @escaping Output) {
            let percent = state.withLock { state in
                state.outputs.append(output)
                return state.loggedPercent
            }
            if let percent { output(ImagePreparationLog.progress(percent), .stdout) }
        }

        @Sendable func report(_ update: ImagePreparationProgress.Update) {
            let news: (percent: Int, outputs: [Output])? = state.withLock { state in
                state.progress.add(update)
                state.lastUpdate = .now
                guard let percent = state.progress.percent,
                      percent >= state.loggedPercent.map({ min($0 + Self.percentStep, 100) }) ?? 0,
                      percent != state.loggedPercent else { return nil }
                state.loggedPercent = percent
                return (percent, state.outputs)
            }
            guard let news else { return }
            for output in news.outputs { output(ImagePreparationLog.progress(news.percent), .stdout) }
        }
    }

    // MARK: - Abandoned files

    /// Removes the building files whose writer is gone: a forced quit or a crash ends the app before it
    /// can remove its own, and each one takes more than 1 GB.
    ///
    /// The writer holds a lock on the file beside its building file, and the system frees that lock when
    /// the process ends, however it ends. So a lock that this can take shows an abandoned file, and one
    /// that it can't take shows a file that this app, or another copy of it, still writes.
    static func removeAbandonedFiles(in storeRoot: URL, now: Date = Date(), onOutput: Output) {
        let fileManager = FileManager.default
        func isOld(_ file: URL) -> Bool {
            let changed = try? fileManager.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
            return changed.map { now.timeIntervalSince($0) > unlockedFileLifetime } ?? false
        }

        var removed = 0
        for file in files(in: storeRoot) where file.lastPathComponent.contains(buildingMarker) {
            if file.lastPathComponent.hasSuffix(templateSuffix) {
                let lockFile = lockFile(of: file)
                if fileManager.fileExists(atPath: lockFile.path) {
                    guard let lock = FileLock(lockFile, create: false) else { continue }
                    if (try? fileManager.removeItem(at: file)) != nil { removed += 1 }
                    try? fileManager.removeItem(at: lockFile)
                    withExtendedLifetime(lock) {}
                } else if isOld(file), (try? fileManager.removeItem(at: file)) != nil {
                    removed += 1
                }
            } else if file.lastPathComponent.hasSuffix(lockSuffix), isOld(file),
                      !fileManager.fileExists(atPath: file.deletingPathExtension().path),
                      let lock = FileLock(file, create: false) {
                // A crash between the lock and the building file. The age is for a writer that has made
                // its lock file and not locked it yet.
                try? fileManager.removeItem(at: file)
                withExtendedLifetime(lock) {}
            }
        }
        if removed > 0 {
            onOutput("[boot] removed \(removed) unfinished rootfs file(s) from a start that was interrupted", .stdout)
        }
    }

    private static func lockFile(of building: URL) -> URL {
        building.appendingPathExtension(String(lockSuffix.dropFirst()))
    }

    private static func files(in storeRoot: URL) -> [URL] {
        let contents = try? FileManager.default.contentsOfDirectory(at: storeRoot, includingPropertiesForKeys: nil)
        return (contents ?? []).filter { $0.lastPathComponent.hasPrefix(prefix) }
    }

    /// An exclusive lock on a file, until this is released or the process ends.
    final class FileLock: Sendable {
        let descriptor: Int32

        /// Takes the lock without waiting. Returns `nil` if somebody has it.
        init?(_ file: URL, create: Bool) {
            // O_CLOEXEC: a child process with this descriptor would keep the lock after this one ends.
            let descriptor = open(file.path, O_RDWR | O_CLOEXEC | (create ? O_CREAT : 0), 0o600)
            guard descriptor >= 0 else { return nil }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                close(descriptor)
                return nil
            }
            self.descriptor = descriptor
        }

        deinit {
            // Closing alone isn't enough: a process that starts at this moment has a copy of the
            // descriptor until its program runs, and the copy would keep the lock.
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
    }
}
#endif
