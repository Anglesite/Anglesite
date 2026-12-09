import SwiftUI
import AnglesiteCore
import AnglesiteShareExtensionCore

struct ShareComposeView: View {
    @Bindable var model: ShareComposeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.urlString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)

            HStack {
                TextField("Title", text: $model.title)
                if model.isFetchingMetadata {
                    ProgressView().controlSize(.small)
                }
            }

            TextEditor(text: $model.commentary)
                .frame(minHeight: 80)
                .overlay(alignment: .topLeading) {
                    if model.commentary.isEmpty {
                        Text("Add a comment…")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }

            if model.sites.isEmpty {
                Text("Open a site in Anglesite at least once to post here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Picker("Site", selection: $model.selectedSiteID) {
                    ForEach(model.sites) { site in
                        Text(site.name).tag(Optional(site.id))
                    }
                }
            }

            if let errorMessage = model.errorMessage {
                // Only the symbol is red; the words stay `.primary` (#2294).
                Label {
                    Text(errorMessage)
                } icon: {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                }
                .font(.callout)
                if let errorDetail = model.errorDetail {
                    DisclosureGroup("Show Details") {
                        Text(errorDetail)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                }
            }

            Spacer()

            HStack {
                Button("Cancel") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save Draft") { Task { await model.save(draft: true) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isBusy || model.sites.isEmpty)
                Button("Publish") { Task { await model.save(draft: false) } }
                    .disabled(model.isBusy || model.sites.isEmpty)
            }
        }
        .padding()
        .frame(width: 420, height: 480)
        .task { await model.onAppear() }
    }
}
