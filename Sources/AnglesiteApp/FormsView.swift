import SwiftUI
import AnglesiteCore

/// Main-pane editor for the site's forms (Website ▸ Forms…, #2946): the forms on the left, the fields
/// of one in the middle, and what one field asks on the right.
struct FormsView: View {
    let model: SiteFormsModel
    /// Adds a page to the site that shows the form.
    let onAddPage: (SiteForm) async -> ContentCreateResult
    let onDone: () -> Void

    @State private var isNamingForm = false
    @State private var newFormName = ""
    /// The form that the owner asked to delete and hasn't confirmed yet.
    @State private var deleteConfirmation: SiteForm?
    /// What came of the last page that was added.
    @State private var pageMessage: PageMessage?
    @State private var isAddingPage = false
    /// A time limit that would delete messages at once, until the owner confirms it.
    @State private var limitConfirmation: LimitConfirmation?

    private struct LimitConfirmation {
        let months: Int
        let count: Int
    }

    private struct PageMessage {
        let text: String
        var detail: String?
        var isFailure = false
    }

    var body: some View {
        VStack(spacing: 0) {
            MainPaneTakeoverHeader(systemImage: "list.bullet.rectangle", onDone: onDone) { Text("Forms") }
            Divider()
            notices
            if model.loadFailure == nil {
                HStack(spacing: 0) {
                    formList.frame(width: 190)
                    Divider()
                    if let form = model.selectedForm {
                        editor(for: form)
                        Divider()
                        fieldInspector.frame(width: 280)
                    } else {
                        ContentUnavailableView(
                            "No Forms", systemImage: "list.bullet.rectangle",
                            description: Text("Make a form with your own questions. What visitors send comes to Form Messages."))
                    }
                }
            } else {
                Spacer()
            }
        }
        .navigationSubtitle("Forms")
        .task { await model.load() }
        .onDisappear { Task { await model.flush() } }
        .onChange(of: model.selectedFormID) { pageMessage = nil }
        .alert("New Form", isPresented: $isNamingForm) {
            TextField("Name", text: $newFormName)
            Button("Create") { addForm() }
                .disabled(newFormName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("For example, Volunteer sign-up. It's also the subject of the messages.")
        }
        .confirmationDialog(
            "Delete this form?",
            isPresented: Binding(get: { deleteConfirmation != nil }, set: { if !$0 { deleteConfirmation = nil } }),
            titleVisibility: .visible,
            presenting: deleteConfirmation
        ) { form in
            Button("Delete", role: .destructive) { model.delete(form) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Pages with this form show nothing in its place after the next publish. The messages that you have stay in Form Messages.")
        }
        .confirmationDialog(
            "Delete old messages now?",
            isPresented: Binding(get: { limitConfirmation != nil }, set: { if !$0 { limitConfirmation = nil } }),
            titleVisibility: .visible,
            presenting: limitConfirmation
        ) { limit in
            Button("Delete", role: .destructive) {
                model.editForm { $0.deleteAfterMonths = limit.months }
            }
            Button("Cancel", role: .cancel) {}
        } message: { limit in
            Text("^[\(limit.count) message](inflect: true) from this form arrived more than \(limit.months) months ago. There is no other copy, so you can't get them back.")
        }
    }

    // MARK: - The time limit

    /// Sets how long the app keeps the answers. Asks first when some are older than that already.
    private func keepAnswers(forMonths months: Int?) {
        guard let months else { return model.editForm { $0.deleteAfterMonths = nil } }
        Task {
            let count = await model.messagesOlder(than: months)
            if count > 0 {
                limitConfirmation = LimitConfirmation(months: months, count: count)
            } else {
                model.editForm { $0.deleteAfterMonths = months }
            }
        }
    }

    /// The choices, and the one from the file when a person wrote another number there.
    private func limits(for form: SiteForm) -> [Int] {
        Set([3, 6, 12] + (form.deleteAfterMonths.map { [$0] } ?? [])).sorted()
    }

    // MARK: - Notices

    @ViewBuilder
    private var notices: some View {
        if let detail = model.loadFailure {
            notice("Anglesite can't read the forms of this site, so it doesn't change them.", detail: detail)
        } else if let detail = model.saveFailure {
            notice("Anglesite couldn't save the last change.", detail: detail) {
                Button("Try Again") { Task { await model.flush() } }
            }
        }
        if model.access == .notAllowed {
            notice("Your Cloudflare sign-in doesn't allow Anglesite to store messages. Sign in again in Settings ▸ Advanced, then try again.") {
                Button("Try Again") { Task { await model.startReceiving() } }
            }
        } else if !model.isReceiving {
            notice("This site doesn't receive messages yet. Cloudflare keeps each one until Anglesite moves it to this Mac.") {
                Button("Receive Messages") { Task { await model.startReceiving() } }
            }
        } else if model.access == .notSignedIn {
            notice("You aren't signed in to Cloudflare. The form starts to work after you sign in and publish.")
        }
        if model.turnstileAccess == .notAllowed, model.selectedForm?.turnstile == true {
            notice("Your Cloudflare sign-in doesn't allow the check for robots. Sign in again in Settings ▸ Advanced before you publish. Until then the form works without the check.")
        }
    }

    private func notice(_ message: LocalizedStringKey, detail: String? = nil) -> some View {
        notice(message, detail: detail) { EmptyView() }
    }

    private func notice(
        _ message: LocalizedStringKey, detail: String? = nil, @ViewBuilder action: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.status(.warning))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                action()
            }
            if let detail { FailureDetailsView(detail: detail) }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    // MARK: - The forms

    private var formList: some View {
        VStack(spacing: 0) {
            // What the owner typed is shown `verbatim`: it is never a localization key or Markdown.
            List(model.forms, selection: Bindable(model).selectedFormID) { form in
                Text(verbatim: form.name.isEmpty ? String(localized: "Untitled") : form.name)
                    .contextMenu {
                        if model.canDelete(form) {
                            Button("Delete…", role: .destructive) { deleteConfirmation = form }
                        }
                    }
            }
            .listStyle(.sidebar)
            .accessibilityLabel(Text("Forms"))
            Divider()
            HStack {
                Button("New Form…", systemImage: "plus") {
                    newFormName = ""
                    isNamingForm = true
                }
                Button("Delete Form…", systemImage: "minus") { deleteConfirmation = model.selectedForm }
                    .disabled(model.selectedForm.map { !model.canDelete($0) } ?? true)
                Spacer()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    private func addForm() {
        model.addForm(
            named: newFormName.trimmingCharacters(in: .whitespacesAndNewlines),
            fields: [
                .init(type: .text, label: String(localized: "Your name"), required: true),
                .init(type: .email, label: String(localized: "Your email"), required: true),
            ])
    }

    // MARK: - One form

    private func editor(for form: SiteForm) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField("Name", text: text(\.name))
                TextField("Button", text: text(\.button))
                TextField("After sending, say", text: text(\.thanks), axis: .vertical)
                Toggle("Check for robots", isOn: Binding(
                    get: { form.turnstile }, set: { isOn in Task { await model.setTurnstile(isOn) } }))
                Group {
                    if form.turnstile, !model.hasTurnstileWidget {
                        Text("The check starts when you publish. Cloudflare Turnstile then looks at the visitor's browser, and it needs JavaScript.")
                    } else {
                        Text("Use this if you get spam. Cloudflare Turnstile then looks at the visitor's browser, and it needs JavaScript.")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Picker("Delete answers", selection: Binding(
                    get: { form.deleteAfterMonths }, set: { keepAnswers(forMonths: $0) })
                ) {
                    Text("Never, I do it myself").tag(Int?.none)
                    ForEach(limits(for: form), id: \.self) { months in
                        Text("\(months) months after they arrive").tag(Optional(months))
                    }
                }
                if form.deleteAfterMonths != nil {
                    Text("Anglesite deletes them from this Mac. A copy that you sent by email or exported stays.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.columns)
            .padding()

            List(selection: Bindable(model).selectedFieldID) {
                Section("Fields") {
                    ForEach(form.fields) { field in fieldRow(field) }
                        .onMove { model.moveFields(from: $0, to: $1) }
                }
            }
            .onDeleteCommand { model.deleteSelectedField() }
            .overlay {
                if form.fields.isEmpty { Text("This form has no fields, so the site doesn't show it.").foregroundStyle(.secondary) }
            }

            HStack {
                Menu("Add Field") {
                    ForEach(SiteForm.FieldType.allCases) { type in
                        Button(type.title, systemImage: type.symbolName) { model.addField(type.newField) }
                    }
                }
                .fixedSize()
                Spacer()
                Group {
                    Button("Move Field Up", systemImage: "arrow.up") { model.moveSelectedField(by: -1) }
                        .disabled(!model.canMoveSelectedField(by: -1))
                    Button("Move Field Down", systemImage: "arrow.down") { model.moveSelectedField(by: 1) }
                        .disabled(!model.canMoveSelectedField(by: 1))
                    Button("Delete Field", systemImage: "trash") { model.deleteSelectedField() }
                        .disabled(model.selectedField == nil)
                }
                .labelStyle(.iconOnly)
            }
            .padding([.horizontal, .bottom])

            Divider()
            pageSection(for: form).padding()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func fieldRow(_ field: SiteForm.Field) -> some View {
        HStack {
            Image(systemName: field.type.symbolName).frame(width: 20).accessibilityHidden(true)
            Text(verbatim: field.label.isEmpty ? String(localized: "Untitled") : field.label)
            Spacer()
            if !field.isComplete {
                Text("Not on the site yet").font(.caption).foregroundStyle(.secondary)
            } else if field.required {
                Text("Required").font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: field.type.title).font(.caption).foregroundStyle(.secondary)
        }
        .tag(field.id)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func pageSection(for form: SiteForm) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("To put the form on a page, choose Insert ▸ Form in the page editor.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Add a Page with This Form") { addPage(for: form) }
                    .disabled(isAddingPage || !form.isComplete)
            }
            if let pageMessage {
                if pageMessage.isFailure {
                    StatusLabel(pageMessage.text, tone: .danger).font(.callout)
                } else {
                    Text(verbatim: pageMessage.text).font(.callout)
                }
                if let detail = pageMessage.detail { FailureDetailsView(detail: detail) }
            }
            Text("Changes go live when you publish the site.").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func addPage(for form: SiteForm) {
        isAddingPage = true
        Task {
            // The page shows the form from the file.
            await model.flush()
            let result = await onAddPage(form)
            isAddingPage = false
            switch result {
            case .created(_, let route):
                pageMessage = PageMessage(text: String(localized: "The page \(route) is in your site now."))
            case .siteNotFound:
                pageMessage = PageMessage(text: String(localized: "This site is no longer available."), isFailure: true)
            case .failed(let reason, let kind):
                let failure = ContentActionFailure.failure(.createPage, reason: reason, kind: kind)
                pageMessage = PageMessage(text: failure.summary, detail: failure.detail, isFailure: true)
            }
        }
    }

    // MARK: - One field

    private var fieldInspector: some View {
        Form {
            if let field = model.selectedField {
                if field.asksForPrivateDetails {
                    Label(
                        "Don't ask for this here. A form isn't made for passwords, card or ID numbers, or health details.",
                        systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.status(.warning))
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TextField("Question", text: fieldText(\.label), axis: .vertical)
                Picker("Kind", selection: Binding(get: { field.type }, set: { type in model.editField { $0.change(to: type) } })) {
                    ForEach(SiteForm.FieldType.allCases) { Text(verbatim: $0.title).tag($0) }
                }
                if field.type.hasOptions {
                    Section {
                        TextEditor(text: Binding(
                            get: { field.options.joined(separator: "\n") },
                            set: { text in model.editField { $0.options = text.components(separatedBy: "\n") } }))
                            .frame(minHeight: 90)
                            .accessibilityLabel(Text("Choices, one on each line"))
                    } header: {
                        Text("Choices, one on each line")
                    }
                }
                TextField("Hint", text: fieldText(\.hint), prompt: Text("Shown under the question"), axis: .vertical)
                Toggle("Required", isOn: Binding(
                    get: { field.required }, set: { isOn in model.editField { $0.required = isOn } }))
            } else {
                Text("Select a field to change it.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        // A new view for each field, so that a text field doesn't keep the text of the one before.
        .id(model.selectedFieldID)
    }

    private func text(_ path: WritableKeyPath<SiteForm, String> & Sendable) -> Binding<String> {
        Binding(
            get: { model.selectedForm?[keyPath: path] ?? "" },
            set: { value in model.editForm { $0[keyPath: path] = value } })
    }

    private func fieldText(_ path: WritableKeyPath<SiteForm.Field, String> & Sendable) -> Binding<String> {
        Binding(
            get: { model.selectedField?[keyPath: path] ?? "" },
            set: { value in model.editField { $0[keyPath: path] = value } })
    }
}

private extension SiteForm.Field {
    /// Changes the kind. A field with choices starts with two.
    mutating func change(to type: SiteForm.FieldType) {
        self.type = type
        if type.hasOptions, options.isEmpty { options = SiteForm.FieldType.firstOptions }
    }
}

private extension SiteForm.FieldType {
    var title: String {
        switch self {
        case .text: String(localized: "Short text")
        case .longText: String(localized: "Long text")
        case .email: String(localized: "Email")
        case .choice: String(localized: "One choice")
        case .choices: String(localized: "More than one choice")
        case .checkbox: String(localized: "Check box")
        }
    }

    var symbolName: String {
        switch self {
        case .text: "character.cursor.ibeam"
        case .longText: "text.alignleft"
        case .email: "envelope"
        case .choice: "circle.inset.filled"
        case .choices: "checklist"
        case .checkbox: "checkmark.square"
        }
    }

    static var firstOptions: [String] { [String(localized: "First choice"), String(localized: "Second choice")] }

    /// A new field of this kind.
    var newField: SiteForm.Field {
        let label = switch self {
        case .email: String(localized: "Your email")
        case .checkbox: String(localized: "I agree.")
        case .text, .longText, .choice, .choices: String(localized: "New question")
        }
        return SiteForm.Field(type: self, label: label, options: hasOptions ? Self.firstOptions : [])
    }
}
