import AnglesiteCore
import SwiftUI
import Translation

/// The drafts of a page in the inspector's Translations section, and the button that makes one (#2947).
struct TranslationDraftRows: View {
    let model: TranslationDraftModel
    let page: TranslationDraftModel.Page?

    var body: some View {
        ForEach(model.waiting) { draft in
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(PageTranslationsEditor.languageName(draft.language, among: model.waiting.map(\.language)))
                    StatusLabel("A draft to check. Visitors don't see it.", tone: .info).font(.caption)
                }
                .accessibilityElement(children: .combine)
                Spacer()
                Button("Check…") {
                    guard let page else { return }
                    Task { await model.open(page, draft: draft) }
                }
            }
        }
        Button("Draft a Translation…") {
            guard let page else { return }
            Task { await model.open(page) }
        }
        .disabled(page.map { !PageText.canRead(file: $0.file) } ?? true)
    }
}

/// Page ▸ Draft a Translation…: the Mac translates a page, and the owner checks each text beside the
/// original before the new page is in the site (#2947).
struct TranslationDraftSheet: View {
    @Bindable var model: TranslationDraftModel
    let subject: TranslationDraftModel.Subject
    /// The languages that this Mac can translate to. `nil` while it's being asked.
    @State private var supported: [String]?
    /// Changes to start a translation. The system then gives `translationTask` a session.
    @State private var configuration: TranslationSession.Configuration?
    @State private var isConfirmingDiscard = false

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: String(localized: "Draft a Translation"),
                subtitle: subject.title
            ) {
                Image(systemName: "translate").font(.title3)
            }
            Divider()
            switch model.step {
            case .setup, .translating: setup
            case .checking, .adding: texts
            }
            Divider()
            footer
        }
        .frame(minWidth: 680, idealWidth: 820, minHeight: 440, idealHeight: 640)
        .task {
            supported = await Self.supportedLanguages()
        }
        .translationTask(configuration) { session in
            // The session belongs to this view, and this is its only use.
            nonisolated(unsafe) let session = session
            await model.translate { try await Self.translations(of: $0, with: session) }
        }
        .onChange(of: model.rows) { model.textDidChange() }
        .confirmationDialog("Discard this draft?", isPresented: $isConfirmingDiscard) {
            Button("Discard Draft", role: .destructive) { Task { await model.discard() } }
        } message: {
            Text("The translation and your corrections go away. Your site doesn't change.")
        }
    }

    /// The tags of the languages that this Mac can translate. `LanguageAvailability` isn't sendable, so it
    /// is made and asked away from the main actor.
    @concurrent private nonisolated static func supportedLanguages() async -> [String] {
        await LanguageAvailability(preferredStrategy: .highFidelity).supportedLanguages.map(\.minimalIdentifier)
    }

    /// The translations of `texts`. The requests and answers of the system aren't sendable, so both are
    /// made and read here, away from the main actor.
    @concurrent private nonisolated static func translations(
        of texts: [AttributedString], with session: TranslationSession
    ) async throws -> [AttributedString] {
        let requests = texts.map { TranslationSession.Request(sourceText: withKeptWords($0)) }
        return try await session.translations(from: requests).map {
            $0.attributedTargetText ?? AttributedString($0.targetText)
        }
    }

    /// `text` with the words that stay as they are, such as code, marked for the translator.
    private nonisolated static func withKeptWords(_ text: AttributedString) -> AttributedString {
        var text = text
        for (link, range) in text.runs[\.link] where link?.scheme == PageTranslator.keptScheme {
            text[range].skipsTranslation = true
        }
        return text
    }

    // MARK: Choosing the language

    private var setup: some View {
        Form {
            Section {
                Picker("Translate to", selection: $model.language) {
                    Text("Choose a Language").tag("")
                    ForEach(model.languages(from: supported ?? []), id: \.tag) { language in
                        Text(language.name).tag(language.tag)
                    }
                }
                .disabled(supported == nil || model.step == .translating)
                if model.canChangePath, !model.language.isEmpty { address }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your Mac translates the page. The text isn't sent to a service, and it's free.")
                    Text("The draft isn't part of your site. You check it first, and then you add it.")
                    if model.isUpdate {
                        StatusLabel("The page changed after this draft was made. Only the new text is translated. Your corrections stay.", tone: .info)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.step == .translating {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Translating…")
                }
            }
            if let failure = model.failure { failureView(failure) }
        }
        .formStyle(.grouped)
        .frame(maxHeight: .infinity)
    }

    private var address: some View {
        TextField("Address", text: $model.path)
            .disabled(model.step != .setup && model.step != .checking)
            .help("The address of the new page on your site")
    }

    // MARK: Checking the texts

    private var texts: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text("Compare each text with the original, and correct it where it's wrong. A translation by a computer can have mistakes, also in names, prices and hours.")
                    .fixedSize(horizontal: false, vertical: true)
                if model.rows.contains(where: { $0.passage.text.contains("⟦") }) {
                    Text("Marks such as ⟦1 words⟧ hold a link, a style or code. Keep each mark, around the words that it belongs to.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.leavesTextInCode {
                    StatusLabel("Some of this page's text is in its code, so it isn't here and stays as it is. Look for it in the preview after you add the page.", tone: .warning)
                }
                if !model.untranslatedDetails.isEmpty {
                    let details = model.untranslatedDetails.formatted(.list(type: .and))
                    StatusLabel("These details of the page aren't here and stay as they are: \(details). You can change them after you add the translation.", tone: .info)
                }
                ForEach($model.rows) { $row in
                    TranslationDraftRow(row: $row, language: model.language)
                    Divider()
                }
            }
            .font(.callout)
            .padding(16)
        }
        .disabled(model.step == .adding)
    }

    // MARK: The end of the sheet

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.step == .checking || model.step == .adding {
                if let failure = model.failure { failureView(failure) }
                if model.canChangePath { address.textFieldStyle(.roundedBorder) }
                Toggle("I read the whole translation and checked it", isOn: $model.isChecked)
                Text(model.startsAsDraft
                    ? "It becomes a draft post. Visitors see it after you publish that post."
                    : "It becomes a page of your site. Visitors see it after the next publish.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                if model.step == .checking {
                    Button("Discard Draft…", role: .destructive) { isConfirmingDiscard = true }
                }
                Spacer()
                if model.step == .checking {
                    Button("Check Later") { Task { await model.close() } }
                        .keyboardShortcut(.cancelAction)
                    Button(model.startsAsDraft ? "Add Draft Post" : "Add Page") { Task { await model.add() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canAdd)
                } else {
                    Button("Cancel", role: .cancel) { Task { await model.close() } }
                        .keyboardShortcut(.cancelAction)
                        .disabled(model.step == .adding)
                    Button("Make Draft", action: translate)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canTranslate)
                }
            }
        }
        .padding(16)
    }

    private func translate() {
        let source = Locale.Language(identifier: subject.language), target = Locale.Language(identifier: model.language)
        if let configuration, configuration.source == source, configuration.target == target {
            // The same languages again, after a failure, would start nothing.
            self.configuration?.invalidate()
        } else {
            configuration = .init(source: source, target: target, preferredStrategy: .highFidelity)
        }
    }

    @ViewBuilder private func failureView(_ failure: OwnerFacingCopy.Failure) -> some View {
        StatusLabel(failure.summary, tone: .warning).font(.callout)
        if let detail = failure.detail { FailureDetailsView(detail: detail) }
    }
}

/// One text with its original.
private struct TranslationDraftRow: View {
    @Binding var row: TranslationDraftModel.Row
    let language: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Text(verbatim: row.passage.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                TextField("Translation", text: $row.translation, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .accessibilityLabel("Translation of “\(row.passage.text)”")
                    .environment(\.locale, Locale(identifier: language))
                    .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)
                if let note { StatusLabel(note, tone: row.note == .inParts ? .info : .warning).font(.caption) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var isRightToLeft: Bool { Locale.Language(identifier: language).characterDirection == .rightToLeft }

    private var note: LocalizedStringKey? {
        switch row.note {
        case .incomplete: "This text is empty, or a mark is missing. Each mark of the original must be here one time."
        case .untranslated: "Your Mac couldn't translate this text. Write the translation, or keep the original words."
        case .otherNumbers: "The numbers aren't the same as in the original."
        case .inParts: "The words around the marks were translated one by one. Look at their order."
        case nil: nil
        }
    }
}
