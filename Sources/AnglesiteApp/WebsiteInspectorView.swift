import SwiftUI
import AnglesiteCore

/// The Website inspector panel (#714 v2 slice 1): title, language, domain, and stylesheets
/// for the current site. Mirrored at the top of the window alongside the main editor (#1056).
struct WebsiteInspectorView: View {
    @Bindable var model: WebsiteInspectorModel
    let openStylesheet: (FileRef) -> Void
    let openMoreSettings: () -> Void

    /// Hoisted to `SiteWindow` (#1699 slice 1) — same `NSHostingController`/scene-storage
    /// constraint as `SiteInspectorView.tab`.
    @Binding var tab: SiteInspectorTab
    @FocusState private var titleFocused: Bool
    @FocusState private var languageFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector Tab", selection: $tab) {
                Text("Metadata").tag(SiteInspectorTab.metadata)
                Text("Style").tag(SiteInspectorTab.style)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            Divider()
            content
        }
        .onChange(of: titleFocused) { wasFocused, isFocused in
            if wasFocused && !isFocused {
                Task { await model.saveTitle() }
            }
        }
        .onChange(of: languageFocused) { wasFocused, isFocused in
            if wasFocused && !isFocused {
                Task { await model.saveLang() }
            }
        }
    }

    /// The owner sentence with a warning icon, then the raw reason under Show Details (#2292).
    @ViewBuilder
    private func failureNote(_ failure: OwnerFacingCopy.Failure) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label {
                Text(failure.summary)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            }
            .font(.callout)
            if let detail = failure.detail {
                FailureDetailsView(detail: detail)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .metadata:
            Form {
                // A failed load leaves the fields empty; say so, with a way to load again (#2292).
                if let failure = model.loadFailure {
                    VStack(alignment: .leading, spacing: 4) {
                        failureNote(failure)
                        Button("Try Again") { Task { await model.load() } }
                            .disabled(model.isLoading)
                    }
                }
                // Disabled until a load works: an edit typed into the empty fields after a failed
                // load would be replaced by Try Again's successful load (#2391 review).
                TextField("Title", text: $model.title)
                    .focused($titleFocused)
                    .onSubmit { Task { await model.saveTitle() } }
                    .disabled(model.loadFailure != nil)
                VStack(alignment: .leading, spacing: 2) {
                    TextField("Language", text: $model.lang)
                        .focused($languageFocused)
                        .onSubmit { Task { await model.saveLang() } }
                        .disabled(model.loadFailure != nil)
                    Text("A BCP 47 language tag, e.g. \"en\", \"fr-CA\", \"es\". Screen readers and search engines use this to pronounce and index your content correctly.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Domain", value: model.domain ?? "Not configured")
                if let paid = model.workersPaidPlan {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Workers Paid plan", isOn: Binding(
                            get: { paid },
                            set: { newValue in Task { await model.saveWorkersPaidPlan(newValue) } }
                        ))
                        .accessibilityIdentifier(AXID.websiteInspectorWorkersPaidPlan)
                        Text("Turn on if your Cloudflare account is on the Workers Paid plan. Anglesite then keeps a ready copy of each article, so pages load faster. Takes effect the next time you publish.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(Array(model.saveFailures.enumerated()), id: \.offset) { _, failure in
                    failureNote(failure)
                }
                Section {
                    Button("More Settings…") { openMoreSettings() }
                }
            }
            .formStyle(.grouped)
        case .style:
            List(model.stylesheets) { sheet in
                Button { openStylesheet(sheet) } label: {
                    Label(sheet.name, systemImage: "doc.text")
                }
                .buttonStyle(.plain)
            }
            .overlay {
                if model.stylesheets.isEmpty {
                    ContentUnavailableView("No stylesheets", systemImage: "paintbrush")
                }
            }
        }
    }
}
