import Foundation
import Observation

/// The state behind Website ▸ Form Messages…: what visitors sent with the site's form, which the
/// owner reads, answers by email and deletes there.
@MainActor
@Observable
public final class FormMessagesModel {
    /// A message from a visitor.
    public typealias Message = FormMessageStore.Message

    /// Asks Cloudflare for new messages. Replaceable for tests.
    public typealias Pull = @Sendable (_ configDirectory: URL) async -> InboxSubmissionSync.Outcome

    /// The messages on this Mac, the newest first.
    public private(set) var messages: [Message] = []
    /// Whether Cloudflare is being asked for new ones now.
    public private(set) var isChecking = false
    /// What the last check did; `nil` before the first one.
    public private(set) var lastCheck: InboxSubmissionSync.Outcome?
    /// Whether the site can have messages: its form stores them, its storage on Cloudflare can still
    /// hold some, or some are here already.
    public private(set) var isAvailable = false
    /// Why a message couldn't be deleted, for Show Details; `nil` when nothing failed.
    public private(set) var deleteFailure: String?

    private var configDirectory: URL?
    /// What the owner deleted since the site opened. A read of the folder that began before a delete
    /// can end after it.
    private var deletedIDs: Set<String> = []
    private let pull: Pull

    /// Creates a model with no site.
    public init(pull: Pull? = nil) {
        self.pull = pull ?? { await InboxSubmissionSync.pullIfConfigured(configDirectory: $0) }
    }

    /// Shows the site with this `Config/` directory.
    public func configure(configDirectory: URL) {
        self.configDirectory = configDirectory
        messages = []
        deletedIDs = []
        lastCheck = nil
        isAvailable = false
        deleteFailure = nil
    }

    /// Decides ``isAvailable`` again, from the site's settings and the messages on this Mac.
    public func refresh(settings: SiteSettings?) async {
        await reload()
        // Turning Inbox Capture off keeps the storage, with the messages that wait there.
        let hasStorage = settings?.provisionedWorkerResources?.inboxKVNamespaceID?.isEmpty == false
        isAvailable = settings?.inboxCaptureEnabled == true || hasStorage || !messages.isEmpty
    }

    /// Shows the messages that are here, then asks Cloudflare for new ones.
    public func check() async {
        guard let configDirectory, !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        await reload()
        let outcome = await pull(configDirectory)
        guard self.configDirectory == configDirectory else { return }
        lastCheck = outcome
        await reload()
    }

    /// Deletes `message` for good. The view asks the owner first.
    public func delete(_ message: Message) async {
        guard let configDirectory else { return }
        do {
            try await Self.delete(message.id, from: configDirectory)
            deletedIDs.insert(message.id)
            messages.removeAll { $0.id == message.id }
        } catch {
            deleteFailure = String(describing: error)
        }
    }

    /// The owner has read why the delete failed.
    public func dismissDeleteFailure() { deleteFailure = nil }

    /// A new email to the visitor who sent `message`, or `nil` when what they gave isn't an email
    /// address.
    public nonisolated static func replyURL(to message: Message) -> URL? {
        let address = message.from.trimmingCharacters(in: .whitespacesAndNewlines)
        // The visitor typed it. Nothing in it can add another recipient.
        guard WorkerComposition.isPlausibleEmailAddress(address),
              address.rangeOfCharacter(from: CharacterSet(charactersIn: ",;:<>()\"\\?&%")) == nil
        else { return nil }
        let subject = message.subject.split(whereSeparator: \.isNewline).joined(separator: " ")
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = address
        components.queryItems = [URLQueryItem(name: "subject", value: "Re: \(subject)")]
        return components.url
    }

    /// When `message` arrived; `nil` when the Worker's time can't be read.
    public nonisolated static func date(of message: Message) -> Date? {
        (try? Date(message.receivedAt, strategy: .iso8601))
            ?? (try? Date(message.receivedAt, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }

    private func reload() async {
        guard let configDirectory else { return }
        let stored = await Self.stored(in: configDirectory)
        guard self.configDirectory == configDirectory else { return }
        messages = stored.filter { !deletedIDs.contains($0.id) }
    }

    // `Config/` can be in iCloud Drive, where a read waits for the download: not on the main actor.
    private nonisolated static func stored(in configDirectory: URL) async -> [Message] {
        FormMessageStore(configDirectory: configDirectory).messages()
    }

    private nonisolated static func delete(_ id: String, from configDirectory: URL) async throws {
        try FormMessageStore(configDirectory: configDirectory).delete(id: id)
    }
}
