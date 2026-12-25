import Foundation

/// Carries a publish that a paired iPhone or iPad asked for from the login-item helper, which holds
/// the connection to the device, to the app, which publishes (#1432).
///
/// The helper can't publish by itself: the site's `Config/` folder, the Cloudflare sign-in, and the
/// questions and checks of Publish Site are all the app's. So the helper leaves a request here, and
/// the app writes back what happens. The two are separate sandboxed processes, so this is a folder
/// in the App Group container (``SharedContainer``) with one subfolder for each request:
///
/// - `request.json`: the request, from the helper.
/// - `owner`: the process id of the app that took it. Creating this file is what takes a request, so
///   only one process can.
/// - `updates.jsonl`: one ``RemotePublishUpdate`` a line, from the app.
/// - `stop`: exists once the owner pressed Stop, from the helper.
public struct RemotePublishMailbox: Sendable {
    /// How long a request waits for the app to take it. After that the helper withdraws it, and the
    /// app doesn't take it either: a publish must not start hours after the owner asked for it.
    public static let answerDeadline: TimeInterval = 120

    /// What the device is told when no app took the request in time.
    static let notAnsweredReason =
        "Anglesite on your Mac didn't answer, so nothing was published. Open Anglesite on your Mac, then publish again."
    /// What the device is told when the app ended in the middle of a publish.
    static let appEndedReason =
        "Anglesite on your Mac closed before it could say how the publish ended. Look at your site before you publish again."

    private static let requestFile = "request.json"
    private static let ownerFile = "owner"
    private static let updatesFile = "updates.jsonl"
    private static let stopFile = "stop"

    /// The folder with a subfolder for each request.
    public let directory: URL

    /// Creates a mailbox in `directory`, which doesn't have to exist yet.
    ///
    /// - Parameter directory: The folder that both processes can reach. Tests pass a temporary one.
    public init(directory: URL) {
        self.directory = directory
    }

    /// The mailbox that the app and its helper share, or `nil` when this build has no App Group.
    public static func shared() -> RemotePublishMailbox? {
        SharedContainer.url().map {
            RemotePublishMailbox(directory: $0.appendingPathComponent("RemotePublish", isDirectory: true))
        }
    }

    // MARK: - The helper's side

    /// Leaves `request` for the app.
    ///
    /// - Parameter request: The request to leave.
    /// - Throws: A file error if it couldn't be written. Nothing was asked for then.
    public func submit(_ request: RemotePublishRequest) throws {
        let folder = self.folder(request.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encoder.encode(request).write(
            to: folder.appendingPathComponent(Self.requestFile), options: .atomic)
    }

    /// Asks the app to stop the publish of request `id`.
    public func requestStop(_ id: String) {
        try? Data().write(to: file(Self.stopFile, of: id))
    }

    /// Removes request `id` and everything written about it.
    public func discard(_ id: String) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    /// Follows what the app writes about request `id`. The stream always ends with
    /// ``RemotePublishUpdate/finished(_:)``, also when no app takes the request or the app ends.
    ///
    /// - Parameters:
    ///   - id: The request to follow.
    ///   - pollInterval: How often to look.
    ///   - deadline: How long the app has to take the request.
    ///   - isAlive: Whether a process with this id runs. Tests replace it.
    /// - Returns: The updates, in order.
    public func updates(
        for id: String,
        pollInterval: Duration = .milliseconds(300),
        deadline: Duration = .seconds(RemotePublishMailbox.answerDeadline),
        isAlive: @escaping @Sendable (Int32) -> Bool = { RemotePublishMailbox.isProcessAlive($0) }
    ) -> AsyncStream<RemotePublishUpdate> {
        let (stream, continuation) = AsyncStream<RemotePublishUpdate>.makeStream()
        let follower = Task {
            defer { continuation.finish() }
            var reader = UpdatesReader(file: file(Self.updatesFile, of: id))
            let giveUp = ContinuousClock.now + deadline
            while !Task.isCancelled {
                // Looked at before the updates are read, so that an app that wrote its last update
                // and then ended isn't taken for one that ended in the middle.
                let owner = self.owner(of: id)
                for update in reader.next() {
                    continuation.yield(update)
                    if case .finished = update { return }
                }
                switch owner {
                case .process(let pid) where !isAlive(pid):
                    continuation.yield(.finished(.unconfirmed(reason: Self.appEndedReason)))
                    return
                // Taking the request is what withdraws it: an app that is late then can't take it.
                case .nobody where ContinuousClock.now >= giveUp && claim(id):
                    continuation.yield(.finished(.notPublished(reason: Self.notAnsweredReason, findings: [])))
                    return
                default:
                    break
                }
                try? await Task.sleep(for: pollInterval)
            }
        }
        continuation.onTermination = { _ in follower.cancel() }
        return stream
    }

    // MARK: - The app's side

    /// The requests that no process has taken yet and that are still young enough to carry out,
    /// oldest first.
    ///
    /// - Parameter now: The current time. Tests pass their own.
    public func waitingRequests(now: Date = .now) -> [RemotePublishRequest] {
        requestIDs().compactMap { id -> RemotePublishRequest? in
            guard case .nobody = owner(of: id),
                  let data = try? Data(contentsOf: file(Self.requestFile, of: id)),
                  let request = try? Self.decoder.decode(RemotePublishRequest.self, from: data),
                  request.id == id,
                  now.timeIntervalSince(request.requestedAt) < Self.answerDeadline
            else { return nil }
            return request
        }
        .sorted { $0.requestedAt < $1.requestedAt }
    }

    /// Takes request `id` for this process.
    ///
    /// - Parameter id: The request to take.
    /// - Returns: `false` when another process has it, or it is gone.
    public func claim(_ id: String) -> Bool {
        let pid = Data(String(ProcessInfo.processInfo.processIdentifier).utf8)
        return (try? pid.write(to: file(Self.ownerFile, of: id), options: .withoutOverwriting)) != nil
    }

    /// Whether the owner pressed Stop for request `id`.
    public func stopRequested(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: file(Self.stopFile, of: id).path)
    }

    /// Where the app writes what happens to request `id`.
    func journal(for id: String) -> RemotePublishJournal {
        RemotePublishJournal(file: file(Self.updatesFile, of: id))
    }

    /// Removes requests that are over: any that is a day old. The helper removes the ones it
    /// followed to the end, so these are what it left behind when a connection was lost.
    ///
    /// - Parameter now: The current time. Tests pass their own.
    public func removeOldRequests(now: Date = .now) {
        for id in requestIDs() {
            let changed = try? FileManager.default.attributesOfItem(atPath: folder(id).path)[.modificationDate] as? Date
            if let changed, now.timeIntervalSince(changed) > 24 * 60 * 60 { discard(id) }
        }
    }

    // MARK: - Files

    private enum Owner {
        case nobody
        /// Someone took it, but the file doesn't have its process id yet.
        case unknown
        case process(Int32)
    }

    private func owner(of id: String) -> Owner {
        guard let data = try? Data(contentsOf: file(Self.ownerFile, of: id)) else { return .nobody }
        return Int32(String(decoding: data, as: UTF8.self)).map(Owner.process) ?? .unknown
    }

    private func requestIDs() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    private func folder(_ id: String) -> URL {
        directory.appendingPathComponent(id, isDirectory: true)
    }

    private func file(_ name: String, of id: String) -> URL {
        folder(id).appendingPathComponent(name, isDirectory: false)
    }

    /// Whether a process with this id runs. `EPERM` means that it does and belongs to someone else.
    ///
    /// - Parameter pid: The process id.
    public static func isProcessAlive(_ pid: Int32) -> Bool {
        #if os(Windows)
        return WindowsProcess.isAlive(pid)
        #else
        return pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
        #endif
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Appends ``RemotePublishUpdate``s to one request's file. Steps and log lines arrive from different
/// tasks, so the lock keeps each on a line of its own.
final class RemotePublishJournal: Sendable {
    private let file: URL
    private let lock = NSLock()

    init(file: URL) {
        self.file = file
    }

    func append(_ update: RemotePublishUpdate) {
        guard var line = try? RemotePublishMailbox.encoder.encode(update) else { return }
        line.append(UInt8(ascii: "\n"))
        lock.withLock {
            guard let handle = try? FileHandle(forWritingTo: file) else {
                // The first update makes the file. When the request was discarded meanwhile, its
                // folder is gone and nobody reads this any more.
                try? line.write(to: file)
                return
            }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }
}

/// Reads the lines that were added to an updates file since the last look.
private struct UpdatesReader {
    let file: URL
    private var offset: UInt64 = 0
    /// The start of a line whose end wasn't written yet.
    private var partial = Data()

    init(file: URL) {
        self.file = file
    }

    mutating func next() -> [RemotePublishUpdate] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil, let added = try? handle.readToEnd() else { return [] }
        offset += UInt64(added.count)
        partial.append(added)
        guard let end = partial.lastIndex(of: UInt8(ascii: "\n")) else { return [] }
        let lines = partial[..<end].split(separator: UInt8(ascii: "\n"))
        let updates = lines.compactMap { try? RemotePublishMailbox.decoder.decode(RemotePublishUpdate.self, from: Data($0)) }
        partial = Data(partial[partial.index(after: end)...])
        return updates
    }
}
