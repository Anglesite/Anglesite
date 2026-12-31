import Foundation

/// The messages that visitors sent with the site's form, one file each in
/// `<configDirectory>/messages/`.
///
/// They are private, so they stay out of `Source/`: git keeps a file after the owner deletes it, and
/// each backup of the repository would hold it. `Config/` is never in git.
public struct FormMessageStore: Sendable {
    /// A message as the site's Worker staged it.
    public typealias Message = InboxKVClient.Submission

    /// The folder in `Config/` that holds the messages.
    public static let folderName = "messages"

    /// Where the files are. It exists after the first message.
    public let folder: URL

    /// Creates a store for one site. Reads and writes nothing.
    public init(configDirectory: URL) {
        folder = configDirectory.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    /// Writes `message` to its own file. A message that is already there is replaced, so the same one
    /// can arrive two times.
    public func save(_ message: Message) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(message).write(to: file(for: message.id), options: .atomic)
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

    /// Deletes the message with this id for good. There is no other copy.
    public func delete(id: String) throws {
        let file = file(for: id)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }

    /// The file of the message with this id. The id comes from outside the app, so nothing in it can
    /// name another folder.
    private func file(for id: String) -> URL {
        let name = id.unicodeScalars.prefix(100).map { scalar in
            scalar.isASCII && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil) ? String(scalar) : "-"
        }.joined()
        return folder.appendingPathComponent("\(name.isEmpty ? "message" : name).json", isDirectory: false)
    }
}
