import SwiftUI
import AnglesiteCore

/// The New Community wizard (V-5.1b, #907, design doc §3) — one question (the community's
/// name), then it scaffolds into the default location and opens in the preview. A distinct
/// flow from ``NewSiteWizard``: a hosted community is a different site kind, not a theme
/// pick, so there is no template grid here.
struct NewCommunityWizard: View {
    @Bindable var model: NewCommunityWizardModel
    let scaffolder: SiteScaffolder
    let onComplete: (String) -> Void
    let onCancel: () -> Void

    @FocusState private var nameFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            content
            Divider()
            footer
        }
        .frame(width: 420, height: 220)
        .interactiveDismissDisabled(model.step == .building)
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .chooser:  chooserStep
        case .building: buildingStep
        }
    }

    private var chooserStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Name Your Community").font(.title2.bold())
            Text("Others will be able to join and post to it from any fediverse account.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Community Name", text: $model.communityName)
                .textFieldStyle(.roundedBorder)
                .focused($nameFieldFocused)
                .onSubmit(create)
                .task { nameFieldFocused = true }
        }.padding(24)
    }

    private var buildingStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Building your community\u{2026}").font(.title2.bold())
            // One row per problem: a repeated warning adds only to Show Details (#2463 review).
            let rows = ScaffoldProblemCopy.visibleRows(model.progress)
            ForEach(Array(rows.enumerated()), id: \.offset) { index, s in
                ScaffoldStepRow(step: s, text: label(for: s, isLatest: index == rows.count - 1),
                                isLatest: index == rows.count - 1)
            }
            if case .failed(_, let problem, _) = model.fatal {
                let msg = ScaffoldProblemCopy.text(for: problem)
                Text(msg).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    .accessibilityLabel("Build failed")
                    .accessibilityValue(msg)
            }
            if model.completedSiteID != nil && model.hasWarnings {
                Text("Your community was created, but something above needs attention before it can preview. You can open it anyway and fix it from the community window.")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .accessibilityLabel("Your community was created with warnings. You can open it anyway and fix it from the community window.")
            }
            // The raw text behind each warning or failure row (#2292).
            if let detail = ScaffoldProblemCopy.details(of: model.progress) {
                FailureDetailsView(detail: detail)
            }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The text of one progress row (#2296): past tense for finished steps, present participle
    /// with an ellipsis for a step still going on. The row's symbol, not this text, says whether
    /// the step warned or failed.
    private func label(for step: SiteScaffolder.ScaffoldStep, isLatest: Bool) -> String {
        switch step {
        case .creatingFolder:    return String(localized: "Created the community file")
        case .copyingTemplate:   return String(localized: "Copied the template")
        case .applyingTheme:     return String(localized: "Applied the community theme")
        case .writingContent:    return String(localized: "Prepared the starter content")
        case .installing:        return isLatest ? String(localized: "Installing…") : String(localized: "Started installing")
        case .registering:       return isLatest
            ? String(localized: "Adding the community to your list…")
            : String(localized: "Added the community to your list")
        case .warning(_, let problem, _): return ScaffoldProblemCopy.text(for: problem)
        case .failed(_, let problem, _):  return ScaffoldProblemCopy.text(for: problem)
        case .done:              return String(localized: "Done")
        }
    }

    @ViewBuilder private var footer: some View {
        HStack {
            Spacer()
            if model.step == .chooser {
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") { create() }
                    .keyboardShortcut(.defaultAction).disabled(!model.canCreate)
            } else if let id = model.completedSiteID, model.hasWarnings {
                Button("Open Community Anyway") { onComplete(id) }.keyboardShortcut(.defaultAction)
            } else if model.completedSiteID == nil && model.fatal != nil {
                Button("Close") { onCancel() }
            }
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func create() {
        guard model.canCreate else { return }
        Task {
            _ = await model.build(using: scaffolder)
            if model.didCompleteCleanly, let id = model.completedSiteID { onComplete(id) }
        }
    }
}
