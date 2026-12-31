import Foundation
import Observation

/// The state behind Website ▸ Forms…: the forms that the owner makes, and whether the site can receive
/// what visitors send with them (#2946).
///
/// A change is written a moment after the owner stops, like in the app's other editors, and committed,
/// because a publish leaves out what isn't.
@MainActor
@Observable
public final class SiteFormsModel {
    /// Asks whether the Cloudflare sign-in allows the storage for messages. Replaceable for tests.
    public typealias CheckAccess = @Sendable () async -> InboxCaptureAccess
    /// Waits until the owner has stopped changing things. Throws when there is another change.
    public typealias Pause = @Sendable () async throws -> Void

    private struct Site {
        let sourceDirectory: URL
        let configDirectory: URL
        let commit: SettingsCommitter
    }

    /// The forms of the site, the contact form first.
    public private(set) var forms: [SiteForm] = []
    /// The form that the window shows.
    public var selectedFormID: String? { didSet { if oldValue != selectedFormID { selectedFieldID = selectedForm?.fields.first?.id } } }
    /// The field that the owner changes now.
    public var selectedFieldID: String?
    /// Whether the site can have forms: only the site's own Worker takes what visitors send.
    public private(set) var isAvailable = false
    /// Whether the site keeps what visitors send (Inbox Capture), from the next publish on.
    public private(set) var isReceiving = false
    /// What the last check of the Cloudflare sign-in found; `nil` before one.
    public private(set) var access: InboxCaptureAccess?
    /// What the check for Turnstile found, after the owner turned it on for a form; `nil` before one.
    public private(set) var turnstileAccess: InboxCaptureAccess?
    /// Whether a publish has made the site's Turnstile widget.
    public private(set) var hasTurnstileWidget = false
    /// Why the forms can't be read, for Show Details. Then nothing is written, so that a file that a
    /// person or a later version of the app changed isn't lost.
    public private(set) var loadFailure: String?
    /// Why the last change couldn't be saved, for Show Details.
    public private(set) var saveFailure: String?
    /// Tells the window that the site started to receive messages.
    @ObservationIgnored public var onStartReceiving: @MainActor (SiteSettings) async -> Void = { _ in }

    private var site: Site?
    /// The contact form as it is until the owner changes it. It isn't in the file then.
    private var unchangedContact: SiteForm?
    private var isDirty = false
    private var pending: Task<Void, Never>?
    private var lastSave: Task<Void, Never>?
    private let checkAccess: CheckAccess
    private let checkTurnstileAccess: CheckAccess
    private let pause: Pause
    private let commit: SettingsCommitter.Commit?

    /// Creates a model with no site.
    /// - Parameters:
    ///   - checkAccess: Replaceable for tests; asks Cloudflare otherwise.
    ///   - checkTurnstileAccess: The same, for the permission that Turnstile needs.
    ///   - pause: Replaceable for tests; a moment otherwise.
    ///   - commit: Replaceable for tests; a real commit otherwise.
    public init(checkAccess: CheckAccess? = nil, checkTurnstileAccess: CheckAccess? = nil, pause: Pause? = nil, commit: SettingsCommitter.Commit? = nil) {
        self.checkAccess = checkAccess ?? {
            await InboxCaptureAccess.check(token: try? await CloudflareAPICredentials.resolve())
        }
        self.checkTurnstileAccess = checkTurnstileAccess ?? {
            await InboxCaptureAccess.check(.turnstile, token: try? await CloudflareAPICredentials.resolve())
        }
        self.pause = pause ?? { try await Task.sleep(for: .milliseconds(600)) }
        self.commit = commit
    }

    // MARK: - The site

    /// Shows the site with these directories. A change to the one before is saved first.
    public func configure(sourceDirectory: URL, configDirectory: URL) {
        save()
        site = Site(
            sourceDirectory: sourceDirectory, configDirectory: configDirectory,
            commit: SettingsCommitter(sourceDirectory: sourceDirectory, commit: commit))
        forms = []
        unchangedContact = nil
        selectedFormID = nil
        isAvailable = false
        isReceiving = false
        access = nil
        turnstileAccess = nil
        hasTurnstileWidget = false
        loadFailure = nil
        saveFailure = nil
    }

    /// Decides ``isAvailable`` and ``isReceiving`` again.
    public func refresh(settings: SiteSettings?) async {
        guard let source = site?.sourceDirectory else { return }
        let available = await Self.canReceive(in: source)
        guard site?.sourceDirectory == source else { return }
        isAvailable = available
        isReceiving = settings?.inboxCaptureEnabled == true
    }

    /// Reads the forms, unless a change waits to be saved.
    public func load() async {
        guard let source = site?.sourceDirectory, !isDirty else { return }
        await lastSave?.value
        let result = await Self.read(in: source)
        guard site?.sourceDirectory == source, !isDirty else { return }
        switch result {
        case .success(let (stored, contact, hasWidget)):
            hasTurnstileWidget = hasWidget
            loadFailure = nil
            unchangedContact = stored.contains { $0.id == SiteForm.contactID } ? nil : contact
            forms = (unchangedContact.map { [$0] } ?? []) + stored
        case .failure(let error):
            loadFailure = String(describing: error)
            unchangedContact = nil
            forms = []
        }
        if selectedForm == nil { selectedFormID = forms.first?.id }
        if selectedField == nil { selectedFieldID = selectedForm?.fields.first?.id }
    }

    // MARK: - Changes

    /// The form that ``selectedFormID`` names.
    public var selectedForm: SiteForm? { forms.first { $0.id == selectedFormID } }
    /// The field that ``selectedFieldID`` names.
    public var selectedField: SiteForm.Field? { selectedForm?.fields.first { $0.id == selectedFieldID } }

    /// Changes the form that is shown.
    public func editForm(_ change: (inout SiteForm) -> Void) {
        guard loadFailure == nil, let index = forms.firstIndex(where: { $0.id == selectedFormID }) else { return }
        var form = forms[index]
        change(&form)
        guard form != forms[index] else { return }
        forms[index] = form
        saveSoon()
    }

    /// Changes the field that is selected.
    public func editField(_ change: (inout SiteForm.Field) -> Void) {
        let id = selectedFieldID
        editForm { form in
            guard let index = form.fields.firstIndex(where: { $0.id == id }) else { return }
            change(&form.fields[index])
        }
    }

    /// Turns the check for robots on or off for the form that is shown. Turning it on also asks
    /// whether the Cloudflare sign-in allows it: an older one may not.
    public func setTurnstile(_ isOn: Bool) async {
        editForm { $0.turnstile = isOn }
        guard isOn, let site else { return }
        let access = await checkTurnstileAccess()
        guard self.site?.configDirectory == site.configDirectory else { return }
        turnstileAccess = access
    }

    /// Makes a form and shows it.
    /// - Parameters:
    ///   - name: What the owner calls it.
    ///   - fields: Its first questions, in the owner's language.
    /// - Returns: The new form, or `nil` when the forms can't be read.
    @discardableResult
    public func addForm(named name: String, fields: [SiteForm.Field]) -> SiteForm? {
        guard loadFailure == nil, site != nil else { return nil }
        let taken = Set(forms.map(\.id)).union([SiteForm.contactID])
        let form = SiteForm(id: SiteForm.newID(for: name, taken: taken), name: name, fields: fields)
        forms.append(form)
        selectedFormID = form.id
        saveSoon()
        return form
    }

    /// Whether the owner can delete `form`. The contact form stays: pages show it by another name.
    public func canDelete(_ form: SiteForm) -> Bool { form.id != SiteForm.contactID }

    /// Deletes the form. The answers that visitors sent with it stay in Form Messages.
    public func delete(_ form: SiteForm) {
        guard canDelete(form), let index = forms.firstIndex(where: { $0.id == form.id }) else { return }
        forms.remove(at: index)
        if selectedFormID == form.id { selectedFormID = forms.isEmpty ? nil : forms[min(index, forms.count - 1)].id }
        saveSoon()
    }

    /// Adds a field to the end of the form that is shown, and selects it.
    public func addField(_ field: SiteForm.Field) {
        editForm { $0.fields.append(field) }
        selectedFieldID = field.id
    }

    /// Deletes the selected field and selects the one after it. Answers that came already stay.
    public func deleteSelectedField() {
        guard let index = selectedForm?.fields.firstIndex(where: { $0.id == selectedFieldID }) else { return }
        editForm { $0.fields.remove(at: index) }
        let fields = selectedForm?.fields ?? []
        selectedFieldID = fields.isEmpty ? nil : fields[min(index, fields.count - 1)].id
    }

    /// Moves the selected field up (`-1`) or down (`1`).
    public func moveSelectedField(by step: Int) {
        guard canMoveSelectedField(by: step),
              let index = selectedForm?.fields.firstIndex(where: { $0.id == selectedFieldID }) else { return }
        editForm { $0.fields.swapAt(index, index + step) }
    }

    /// Whether there is a place for ``moveSelectedField(by:)``.
    public func canMoveSelectedField(by step: Int) -> Bool {
        guard let fields = selectedForm?.fields, let index = fields.firstIndex(where: { $0.id == selectedFieldID }) else { return false }
        return fields.indices.contains(index + step)
    }

    /// Moves fields as a drag in the list does.
    /// - Parameters:
    ///   - offsets: The places of the fields that move.
    ///   - destination: The place that they go before.
    public func moveFields(from offsets: IndexSet, to destination: Int) {
        editForm { form in
            let moved = offsets.map { form.fields[$0] }
            let place = destination - offsets.count(where: { $0 < destination })
            for offset in offsets.reversed() { form.fields.remove(at: offset) }
            form.fields.insert(contentsOf: moved, at: place)
        }
    }

    // MARK: - Messages

    /// Turns on Inbox Capture, so that the next publish makes the storage for messages. A sign-in that is
    /// known to lack the permission leaves it off, because then the whole publish fails.
    public func startReceiving() async {
        guard let site, !isReceiving else { return }
        let access = await checkAccess()
        guard self.site?.configDirectory == site.configDirectory else { return }
        self.access = access
        guard access != .notAllowed else { return }
        do {
            let settings = try await SiteConfigStore(configDirectory: site.configDirectory).update { $0.inboxCaptureEnabled = true }
            isReceiving = true
            await onStartReceiving(settings)
        } catch {
            saveFailure = String(describing: error)
        }
    }

    /// How many messages the form that is shown would lose at once if it kept them for `months`. The
    /// window asks the owner first.
    public func messagesOlder(than months: Int) async -> Int {
        guard let config = site?.configDirectory, var form = selectedForm else { return 0 }
        form.deleteAfterMonths = months
        return await Self.countExpired(for: form, in: config)
    }

    // MARK: - Saving

    /// Saves the last change now and returns when it is written. For leaving the window.
    public func flush() async {
        save()
        await lastSave?.value
    }

    private func saveSoon() {
        isDirty = true
        pending?.cancel()
        pending = Task { [weak self, pause] in
            guard (try? await pause()) != nil, !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// Writes the forms as they are now, after the write before this one.
    private func save() {
        pending?.cancel()
        pending = nil
        guard isDirty, let site else { return }
        isDirty = false
        let stored = forms.filter { $0 != unchangedContact }
        // From now on it is in the file, also when the owner makes it as it was.
        if stored.contains(where: { $0.id == SiteForm.contactID }) { unchangedContact = nil }
        let previous = lastSave
        lastSave = Task {
            await previous?.value
            let result = await Self.write(stored, in: site.sourceDirectory)
            switch result {
            case .success(let paths):
                site.commit(paths, "anglesite: update forms")
                if self.site?.sourceDirectory == site.sourceDirectory { saveFailure = nil }
            case .failure(let error):
                guard self.site?.sourceDirectory == site.sourceDirectory else { return }
                saveFailure = String(describing: error)
                isDirty = true
            }
        }
    }

    // `Source/` can be in iCloud Drive, where a read waits for the download: not on the main actor.
    private nonisolated static func read(in source: URL) async -> Result<([SiteForm], SiteForm?, Bool), any Error> {
        let store = SiteFormsStore(sourceDirectory: source)
        return Result { try (store.load(), store.unchangedContactForm(), store.hasTurnstileWidget) }
    }

    private nonisolated static func write(_ forms: [SiteForm], in source: URL) async -> Result<[String], any Error> {
        Result { try SiteFormsStore(sourceDirectory: source).save(forms) }
    }

    private nonisolated static func countExpired(for form: SiteForm, in config: URL) async -> Int {
        FormMessageStore.expired(FormMessageStore(configDirectory: config).messages(), forms: [form]).count
    }

    private nonisolated static func canReceive(in source: URL) async -> Bool {
        IntegrationPlanner.hasOwnWorker(sourceDirectory: source)
    }
}
