import SwiftUI
import AnglesiteCore

/// Asks what a website is for, so that the help has examples that fit it.
struct SiteKindSheetView: View {
    @Bindable var model: SiteKindPickerModel

    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: String(localized: "What is your website for?"),
                subtitle: String(localized: "The help then has examples for your kind of website. Your pages don't change.")
            ) {
                Image(systemName: "questionmark.circle").font(.title3)
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                TextField("Search kinds of websites", text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    .focused($isSearchFocused)
                kinds
                if let failure { failureNote(failure) }
            }
            .padding(16)
            Divider()
            buttons.padding(16)
        }
        .frame(width: 460, height: 520)
        .onAppear { isSearchFocused = true }
    }

    @ViewBuilder private var kinds: some View {
        if model.groups.isEmpty {
            Text("No kind of website matches your search. Try another word.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                List(selection: $model.selection) {
                    ForEach(model.groups) { group in
                        Section {
                            ForEach(group.kinds) { kind in Text(verbatim: kind.name).tag(kind.id) }
                        } header: {
                            if let name = group.name { Text(verbatim: name) }
                        }
                    }
                }
                .onAppear { if let kind = model.selection { proxy.scrollTo(kind, anchor: .center) } }
            }
        }
    }

    private var failure: OwnerFacingCopy.Failure? {
        model.failure.map {
            OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save the kind of website."),
                next: String(localized: "Try again."), error: $0)
        }
    }

    private func failureNote(_ failure: OwnerFacingCopy.Failure) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(failure.summary, systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.status(.warning))
                .font(.callout)
            if let detail = failure.detail { FailureDetailsView(detail: detail) }
        }
    }

    private var buttons: some View {
        HStack {
            if model.purpose == .help {
                Button("Show General Help") { model.showGeneralHelp() }
            }
            Spacer()
            Button("Cancel", role: .cancel) { model.isPresented = false }
                .keyboardShortcut(.cancelAction)
            Button(model.purpose == .help ? "Show Help" : "Save") { Task { await model.save() } }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSave)
        }
    }
}
