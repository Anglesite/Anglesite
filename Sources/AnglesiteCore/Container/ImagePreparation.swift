import Foundation

/// How far the unpack of a container image is.
///
/// The unpack counts files and bytes, first all of them and then the ones that are done. A Debug
/// build spends nearly all of its time per file and an optimized build per byte, so ``fraction``
/// uses both.
public struct ImagePreparationProgress: Sendable, Equatable {
    /// One step of the count. Every value is added to the count before it.
    public enum Update: Sendable, Equatable {
        /// Files that the image has.
        case totalItems(Int)
        /// Bytes that the files of the image have.
        case totalBytes(Int64)
        /// Files that are done.
        case items(Int)
        /// Bytes that are done.
        case bytes(Int64)
    }

    private var totalItems = 0
    private var totalBytes: Int64 = 0
    private var items = 0
    private var bytes: Int64 = 0

    /// The part of ``fraction`` that comes from the number of files. Measured with the real image:
    /// with this value a Debug unpack moves the bar at an even speed.
    private static let itemShare = 0.75

    /// Creates a count that has seen nothing yet.
    public init() {}

    /// Adds one step to the count.
    public mutating func add(_ update: Update) {
        switch update {
        case .totalItems(let count): totalItems += count
        case .totalBytes(let count): totalBytes += count
        case .items(let count): items += count
        case .bytes(let count): bytes += count
        }
    }

    /// From 0 to 1, or `nil` while the totals aren't known.
    public var fraction: Double? {
        guard totalItems > 0 else { return nil }
        let itemPart = min(Double(items) / Double(totalItems), 1)
        let bytePart = totalBytes > 0 ? min(Double(bytes) / Double(totalBytes), 1) : itemPart
        return itemPart * Self.itemShare + bytePart * (1 - Self.itemShare)
    }

    /// ``fraction`` in whole percent, rounded down.
    public var percent: Int? { fraction.map { Int($0 * 100) } }
}

/// The boot-log lines about the unpack of a container image. The site window reads its progress from
/// the same log that the owner can open, so the writer and the reader of these lines are together here.
public enum ImagePreparationLog {
    /// This start unpacks the image.
    public static let started = "[boot] preparing app rootfs for this image (first launch only)"
    /// Another window of the app already unpacks it, and this start waits.
    public static let waiting = "[boot] waiting for another window to prepare the app rootfs"
    /// The unpack is complete.
    public static let finished = "[boot] app rootfs is ready"
    private static let progressPrefix = "[boot] preparing app rootfs: "

    /// The line for a progress of `percent`.
    public static func progress(_ percent: Int) -> String { "\(progressPrefix)\(percent)%" }

    /// What a log line says about the unpack.
    public enum Event: Sendable, Equatable {
        /// The unpack began, here or in another window of the app.
        case started
        /// The unpack reached this percentage.
        case progress(Int)
        /// The unpack is complete.
        case finished
    }

    /// The event in `line`, or `nil` for a line about something else.
    public static func event(in line: String) -> Event? {
        switch line {
        case started, waiting: return .started
        case finished: return .finished
        default:
            guard line.hasPrefix(progressPrefix), line.hasSuffix("%"),
                  let percent = Int(line.dropFirst(progressPrefix.count).dropLast()),
                  (0...100).contains(percent) else { return nil }
            return .progress(percent)
        }
    }
}
