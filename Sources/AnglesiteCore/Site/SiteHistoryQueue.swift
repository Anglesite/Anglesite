import Foundation
import Synchronization

/// Runs the operations that stage files and commit them in one site's repository one at a time, in
/// the order they were asked for.
///
/// In-process commits take whatever is staged, so an operation that stages between another one's
/// staging and its commit has its file recorded in that other commit; and two at once can fail on
/// the repository's lock. The functions that stage and commit take their turn themselves, so a
/// caller can't forget to (#2679).
///
/// An operation must not start another one for the same site and wait for it: that one waits for
/// this one to end.
enum SiteHistoryQueue {
    /// The operations waiting for their turn, by `Source/` path. A path has an entry, maybe an empty
    /// one, while an operation runs there.
    private static let waiting = Mutex<[String: [CheckedContinuation<Void, Never>]]>([:])

    /// Runs `operation` once every operation already asked for in this site has ended.
    ///
    /// - Parameters:
    ///   - sourceDirectory: The site's `Source/` directory.
    ///   - operation: What to run. Cancelling the caller doesn't take it out of the queue.
    /// - Returns: What `operation` returned.
    static func run<Value>(in sourceDirectory: URL, _ operation: () async throws -> Value) async rethrows -> Value {
        let key = key(sourceDirectory)
        await withCheckedContinuation { continuation in
            let free = waiting.withLock { waiting in
                guard waiting[key] != nil else {
                    waiting[key] = []
                    return true
                }
                waiting[key]?.append(continuation)
                return false
            }
            if free { continuation.resume() }
        }
        defer {
            let next = waiting.withLock { waiting -> CheckedContinuation<Void, Never>? in
                guard let queue = waiting[key], !queue.isEmpty else {
                    waiting[key] = nil
                    return nil
                }
                return waiting[key]?.removeFirst()
            }
            next?.resume()
        }
        return try await operation()
    }

    /// One name for a directory, however it was written.
    static func key(_ sourceDirectory: URL) -> String { sourceDirectory.standardizedFileURL.path }
}
