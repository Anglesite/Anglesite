import Foundation
import Synchronization

/// Reads and writes ISO 8601 timestamps with formatters that every caller shares.
///
/// `ISO8601DateFormatter` is not cheap to build, so there is one per form for the process. It is
/// also not `Sendable`, and Apple does not document it as thread-safe (unlike `DateFormatter`), so
/// each one sits behind a `Mutex` instead of a `nonisolated(unsafe)` mark at each call site (#1825).
enum ISO8601Timestamp {
    /// `2026-06-26T12:00:00Z`: `ISO8601DateFormatter`'s own default options.
    private static let wholeSeconds = Mutex(ISO8601DateFormatter())
    /// `2026-06-26T12:00:00.000Z`: the form JavaScript's `Date.toISOString()` writes.
    private static let fractionalSeconds = Mutex(makeFractionalSecondsFormatter())

    private static func makeFractionalSecondsFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    /// Parses a full timestamp, with or without fractional seconds. Each formatter rejects the
    /// other's form, so both are tried and their order does not change the result.
    ///
    /// - Parameter text: The timestamp, with no surrounding whitespace.
    /// - Returns: The date, or `nil` for anything else, a bare `YYYY-MM-DD` included.
    static func date(from text: String) -> Date? {
        wholeSeconds.withLock { $0.date(from: text) } ?? fractionalSeconds.withLock { $0.date(from: text) }
    }

    /// Formats `date` in UTC.
    ///
    /// - Parameters:
    ///   - date: The date to write.
    ///   - includingFractionalSeconds: Whether to write milliseconds. Off by default.
    /// - Returns: The timestamp, in a form that `date(from:)` reads back.
    static func string(from date: Date, includingFractionalSeconds: Bool = false) -> String {
        includingFractionalSeconds
            ? fractionalSeconds.withLock { $0.string(from: date) }
            : wholeSeconds.withLock { $0.string(from: date) }
    }
}
