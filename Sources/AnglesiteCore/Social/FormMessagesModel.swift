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
    /// The site's forms, for the names in the filter and the columns of an export.
    public private(set) var forms: [SiteForm] = []
    /// The form whose messages the window shows; `nil` for all.
    public var filter: String?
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
        forms = []
        filter = nil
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

    /// The messages of the form that ``filter`` names.
    public var shownMessages: [Message] { filter.map { id in messages.filter { $0.formID == id } } ?? messages }

    /// A form that sent messages, for the filter and the export.
    public struct Sender: Identifiable, Equatable, Sendable {
        /// The form's id (``InboxKVClient/Submission/formID``).
        public let id: String
        /// The form's name now, or the one in its newest message when the form is gone.
        public let name: String
    }

    /// The forms that have messages, by name.
    public var senders: [Sender] {
        var names: [String: String] = [:]
        for message in messages where names[message.formID] == nil {
            // The subject of a message from an owner's form is the form's name.
            names[message.formID] = forms.first { $0.id == message.formID }?.name
                ?? (message.form == nil ? SiteForm.contact().name : message.subject)
        }
        return names.map { Sender(id: $0.key, name: $0.value) }
            .sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
    }

    /// The answers to one form as a CSV file.
    /// - Parameters:
    ///   - id: The form's id.
    ///   - received: The title of the column with the time, in the owner's language.
    ///   - yes: What a check box that is on has in its column.
    ///   - no: What one that is off has.
    public func export(form id: String, received: String, yes: String, no: String) -> String {
        FormAnswersCSV(received: received, yes: yes, no: no)
            .text(messages.filter { $0.formID == id }, form: forms.first { $0.id == id })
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
        forms = stored.forms
        messages = stored.messages.filter { !deletedIDs.contains($0.id) }
        if let filter, !messages.contains(where: { $0.formID == filter }) { self.filter = nil }
    }

    // `Config/` can be in iCloud Drive, where a read waits for the download: not on the main actor.
    /// The messages that stay, and the site's forms. Deletes those that a form doesn't keep any longer.
    private nonisolated static func stored(in configDirectory: URL) async -> (messages: [Message], forms: [SiteForm]) {
        // `Source/` is beside `Config/` in the site's package.
        let source = configDirectory.deletingLastPathComponent().appendingPathComponent("Source", isDirectory: true)
        // With no list of forms that can be read, no message is too old.
        let forms = (try? SiteFormsStore(sourceDirectory: source).load()) ?? []
        let store = FormMessageStore(configDirectory: configDirectory)
        let messages = store.messages()
        let expired = Set(FormMessageStore.expired(messages, forms: forms).filter { (try? store.delete(id: $0.id)) != nil }.map(\.id))
        return (messages.filter { !expired.contains($0.id) }, forms)
    }

    private nonisolated static func delete(_ id: String, from configDirectory: URL) async throws {
        try FormMessageStore(configDirectory: configDirectory).delete(id: id)
    }
}
