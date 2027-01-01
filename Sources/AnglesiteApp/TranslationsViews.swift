import AnglesiteCore
import SwiftUI

/// The inspector's list of a page's other languages (#2947), shared by its three forms.
struct TranslationsSection: View {
    let model: TranslationsModel
    /// The page's file and address, from the form's own model.
    let file: URL
    let route: String

    private var page: TranslationsModel.Page? { model.page(file: file, route: route) }

    /// What the rows were read from; a change of either one reads them again.
    private struct Source: Hashable {
        let page: TranslationsModel.Page?
        let revision: Int
    }

    var body: some View {
        Section("Translations") {
            // The rows of the page before this one stay out while this one's are read.
            if model.page == page {
                ForEach(model.rows) { row in TranslationRow(row: row) { await model.disconnect(row) } }
                if let failure = model.failure {
                    StatusLabel(failure.summary, tone: .warning).font(.callout)
                    if let detail = failure.detail { FailureDetailsView(detail: detail) }
                }
            }
            Button("Add Translation…") {
                guard let page else { return }
                Task { await model.openSheet(for: page) }
            }
            .disabled(page == nil)
            TranslationDraftRows(model: model.drafts, page: page)
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task(id: Source(page: page, revision: model.revision)) { await model.load(page) }
    }

    private var caption: LocalizedStringKey {
        if model.layoutShowsNoLinks, model.page == page, !model.rows.isEmpty {
            "Your site has a layout of its own, so its pages don't show links to other languages. Search engines still find them in the site map."
        } else {
            "Visitors see a link to each language at the top of the page, and search engines show each person the page in their language."
        }
    }
}

/// One other language of the page.
private struct TranslationRow: View {
    let row: TranslationsModel.Row
    let onDisconnect: () async -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                if let title = row.title {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let note {
                    StatusLabel(note, tone: .warning).font(.caption)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Button { Task { await onDisconnect() } } label: {
                Label("Disconnect \(row.name)", systemImage: "xmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Disconnect this translation. The page itself stays in your site.")
        }
    }

    private var note: LocalizedStringKey? {
        switch row.obstacle {
        case .draft: "A draft. Visitors see the link after you publish it."
        case .missing: "This page is no longer in your site."
        case .sameLanguage: "Another page has this language, so visitors don't see this one."
        case nil: nil
        }
    }
}

/// Page ▸ Add Translation…: chooses the page that is `page` in another language, and says which
/// language each one is in.
struct AddTranslationSheet: View {
    @Bindable var model: TranslationsModel
    let page: TranslationsModel.Candidate

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a Translation of “\(page.title)”").font(.headline)
            Text("Choose the page in your site that says the same in another language.")
                .foregroundStyle(.secondary)
            TextField("Search pages", text: $model.searchText)
                .textFieldStyle(.roundedBorder)
            pages
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                language(of: page, tag: $model.pageLanguage, isFixed: model.isPageLanguageFixed)
                if let selected = model.selected {
                    language(
                        of: selected, tag: $model.translationLanguage, isFixed: model.isTranslationLanguageFixed)
                }
            }
            messages
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.adding = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Connect") { Task { await model.connect() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canConnect)
            }
        }
        .padding()
        .frame(width: 460)
    }

    private var pages: some View {
        List(model.foundCandidates, selection: $model.selection) { candidate in
            HStack(alignment: .firstTextBaseline) {
                Text(candidate.title).lineLimit(1)
                if candidate.isDraft {
                    Text("Draft").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(candidate.page.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .accessibilityLabel("Pages")
        .frame(height: 200)
        .overlay {
            if model.candidates.isEmpty {
                ContentUnavailableView(
                    "No Other Pages", systemImage: "doc.on.doc",
                    description: Text("Make the page in the other language first, with Page ▸ New Page or Page ▸ Draft a Translation."))
            } else if model.foundCandidates.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            }
        }
    }

    private func language(
        of candidate: TranslationsModel.Candidate, tag: Binding<String>, isFixed: Bool
    ) -> some View {
        GridRow {
            Text("Language of “\(candidate.title)”")
                .lineLimit(2)
            VStack(alignment: .leading, spacing: 4) {
                LanguagePicker(tag: tag, siteDefaultTag: model.siteLanguage)
                    // The picker keeps its own state for a language that isn't in its list.
                    .id(candidate.id)
                    .disabled(isFixed)
                    .accessibilityLabel("Language of “\(candidate.title)”")
                if isFixed {
                    Text("This page sets its own language.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var messages: some View {
        if let problem = model.problem {
            StatusLabel(problem, tone: .warning).font(.callout)
        } else if let failure = model.sheetFailure {
            StatusLabel(failure.summary, tone: .warning).font(.callout)
            if let detail = failure.detail { FailureDetailsView(detail: detail) }
        }
    }
}
