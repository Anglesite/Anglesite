import SwiftUI
import AnglesiteCore

/// Progress + result for "Publish to GitHub" and "Keep a Copy on Cloudflare" (#1266). The auth
/// sub-flow is a separate sheet (`GitHubTokenPromptView`) presented by `SiteWindow` when the model enters `.needsAuth`.
struct PublishSheet: View {
    @Bindable var model: PublishModel
    let siteName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch model.destination {
            case .github: Text("Publish \u{201C}\(siteName)\u{201D} to GitHub").font(.headline)
            case .cloudflareArtifacts: Text("Keep a copy of \u{201C}\(siteName)\u{201D} on Cloudflare").font(.headline)
            }
            content
            Divider()
            HStack {
                Spacer()
                Button("Done") { model.dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isRunning)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle, .needsAuth:
            ProgressView().controlSize(.small)
        case .running(let milestone):
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(milestone).foregroundStyle(.secondary) }
        case .published(let repo) where repo.host == .cloudflareArtifacts:
            VStack(alignment: .leading, spacing: 8) {
                Label("Your Cloudflare account has a private copy of this site", systemImage: "checkmark.circle.fill")
                    .labelStyle(.status(.success))
                Text("In Cloudflare, look in Storage & databases, then Artifacts.").font(.callout).foregroundStyle(.secondary)
                Link("View on Cloudflare", destination: repo.url)
            }
        case .published(let repo):
            VStack(alignment: .leading, spacing: 8) {
                Label("Published to GitHub", systemImage: "checkmark.circle.fill").labelStyle(.status(.success))
                Link(repo.url.absoluteString, destination: repo.url)
            }
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    model.destination == .github ? "Couldn't publish" : "Couldn't keep a copy",
                    systemImage: "exclamationmark.triangle.fill"
                ).labelStyle(.status(.warning))
                Text(failure.summary).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = failure.detail { FailureDetailsView(detail: detail) }
            }
        case .blocked:
            // Normally never on screen — `PublishModel` swaps this sheet for the blocked sheet
            // the moment the gate refuses (#1959); kept exhaustive for a re-presentation.
            Label("Anglesite's safety check stopped this publish", systemImage: "shield.lefthalf.filled")
                .labelStyle(.status(.warning))
        }
    }
}
