import Foundation

/// The messages that visitors sent with the site's form, one file each in
/// `<configDirectory>/messages/`.
///
/// They are private, so they stay out of `Source/`: git keeps a file after the owner deletes it, and
/// each backup of the repository would hold it. `Config/` is never in git.
///
/// Cloudflare can still have a message that the owner deleted here: it lists one for up to a minute
/// after its delete, and a delete there can fail. So a delete leaves an empty file with the message's
/// id, and ``save(_:)`` doesn't write that message again.
public struct FormMessageStore: Sendable {
    /// A message as the site's Worker staged it.
    public typealias Message = InboxKVClient.Submission

    /// The folder in `Config/` that holds the messages.
    public static let folderName = "messages"

    /// How long the id of a deleted message stays after Cloudflare stopped listing the message.
    static let deletedIDLifetime: TimeInterval = 24 * 60 * 60

    /// Held while a message is saved or deleted, so that neither happens in the middle of the other.
    /// One for all sites: both take a moment.
    private static let lock = NSLock()

    /// Where the files are. It exists after the first message.
    public let folder: URL

    /// Creates a store for one site. Reads and writes nothing.
    public init(configDirectory: URL) {
        folder = configDirectory.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    /// Writes `message` to its own file. A message that is already there is replaced, so the same one
    /// can arrive two times.
    ///
    /// - Returns: `false` when the owner deleted this message before, so nothing was written.
    @discardableResult
    public func save(_ message: Message) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(message)
        return try Self.lock.withLock {
            if FileManager.default.fileExists(atPath: file(for: message.id, "deleted").path) { return false }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file(for: message.id, "json"), options: .atomic)
            return true
        }
    }

    /// All messages, the newest first. A file that isn't a message is left out.
    public func messages() -> [Message] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { file in
                (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Message.self, from: $0) }
            }
            .sorted { ($0.receivedAt, $0.id) > ($1.receivedAt, $1.id) }
    }

    /// Deletes the message with this id for good. There is no other copy, and the message can't come
    /// back from Cloudflare.
    public func delete(id: String) throws {
        try Self.lock.withLock {
            let file = file(for: id, "json")
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            try Data().write(to: self.file(for: id, "deleted"), options: .atomic)
            try FileManager.default.removeItem(at: file)
        }
    }

    /// The messages that are older than their form keeps them (``SiteForm/deleteAfterMonths``). One whose
    /// time can't be read never is.
    ///
    /// - Parameters:
    ///   - messages: The messages to look at.
    ///   - forms: The site's forms.
    ///   - now: The present time.
    static func expired(_ messages: [Message], forms: [SiteForm], now: Date = Date()) -> [Message] {
        let limits = Dictionary(
            forms.compactMap { form in form.deleteAfterMonths.flatMap { $0 > 0 ? (form.id, $0) : nil } },
            uniquingKeysWith: { first, _ in first })
        guard !limits.isEmpty else { return [] }
        return messages.filter { message in
            guard let months = limits[message.formID], let received = FormMessagesModel.date(of: message),
                  let end = Calendar.current.date(byAdding: .month, value: months, to: received) else { return false }
            return end <= now
        }
    }

    /// Forgets the ids of deleted messages that Cloudflare doesn't have any more.
    ///
    /// - Parameters:
    ///   - listedIDs: The messages that Cloudflare lists now.
    ///   - now: The present time.
    func forgetDeletedIDs(except listedIDs: Set<String>, now: Date = Date()) {
        let listed = Set(listedIDs.map { file(for: $0, "deleted").lastPathComponent })
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "deleted" && !listed.contains(file.lastPathComponent) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
            guard let deleted = attributes?[.modificationDate] as? Date,
                  now.timeIntervalSince(deleted) > Self.deletedIDLifetime else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// A file for the message with this id: the message (`json`), or the mark of a deleted one
    /// (`deleted`). The id comes from outside the app, so nothing in it can
    /// name another folder.
    private func file(for id: String, _ pathExtension: String) -> URL {
        let name = id.unicodeScalars.prefix(100).map { scalar in
            scalar.isASCII && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil) ? String(scalar) : "-"
        }.joined()
        return folder.appendingPathComponent("\(name.isEmpty ? "message" : name).\(pathExtension)", isDirectory: false)
    }
}
