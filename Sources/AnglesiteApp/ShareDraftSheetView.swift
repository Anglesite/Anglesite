import SwiftUI
import AnglesiteCore

/// Website ▸ Share a Draft… (#2781): makes a copy of the site that people with its link can open,
/// and lists the copies that exist, to copy a link again or delete one.
struct ShareDraftSheetView: View {
    @Bindable var model: ShareDraftModel
    /// Whether the site's changes go live by themselves, which a draft doesn't stop.
    let isPublishingAutomatically: Bool
    let onPausePublishing: () -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    /// The draft whose delete the owner hasn't confirmed yet: its link stops working for everyone.
    @State private var pendingDelete: SharedDraft?

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: String(localized: "Share a Draft"),
                subtitle: String(localized: "Send people a link to a copy of your site.")
            ) {
                Image(systemName: "eyes").font(.title3)
            }
            Divider()
            if let unavailable = model.unavailable {
                ContentUnavailableView(
                    String(localized: "No drafts for this site"),
                    systemImage: "eyes",
                    description: Text(verbatim: unavailable.ownerFacing.summary))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let refusal = model.newDraftRefusal {
                            Text(verbatim: refusal.ownerFacing.summary)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            about
                            if isPublishingAutomatically { automaticPublishing }
                        }
                        if let failure = model.failure { failureView(failure) }
                        drafts
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 440, idealHeight: 540)
        .confirmationDialog("Delete this draft?", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }), presenting: pendingDelete) { draft in
            Button("Delete Draft", role: .destructive) { delete(draft) }
        } message: { _ in
            Text("Its link stops working for everyone. Your live site doesn't change.")
        }
    }

    // MARK: About drafts

    private var about: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Anyone who has the link can open the draft. Your live site doesn't change.")
                .font(.body.weight(.semibold))
            Text("A draft shows your pages as they are now. Later changes aren't in it, and posts that you marked as drafts aren't in it either.")
            Text("Contact forms, comments and sign-in from Anglesite don't work in a draft. A form from another service still sends what people type.")
            Text("Search engines are told to leave drafts out.")
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var automaticPublishing: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Your changes also go live by themselves. To show them only in a draft, pause automatic publishing first.",
                  systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.status(.warning))
                .fixedSize(horizontal: false, vertical: true)
            Button("Pause Automatic Publishing", action: onPausePublishing)
        }
        .font(.callout)
    }

    // MARK: Failures

    @ViewBuilder
    private func failureView(_ failure: DraftSharing.Failure) -> some View {
        let copy = failure.ownerFacing
        VStack(alignment: .leading, spacing: 8) {
            Label(copy.summary, systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.status(.warning))
                .fixedSize(horizontal: false, vertical: true)
            if case .blocked(let findings) = failure {
                ForEach(Array(findings.enumerated()), id: \.offset) { _, finding in
                    findingView(OwnerFacingCopy.gate(finding))
                }
            }
            if let detail = copy.detail { FailureDetailsView(detail: detail) }
            if failure == .signInNeeded {
                CloudflareSignInPrompt(message: CloudflareTokenMessage.notFound) { Task { await model.reload() } }
            }
        }
        .font(.callout)
    }

    private func findingView(_ finding: OwnerFacingCopy.GateFinding) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: finding.title).fontWeight(.semibold)
            if let page = finding.page {
                Text("On \(page)").font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: finding.consequence).fixedSize(horizontal: false, vertical: true)
            if let detail = finding.detail { FailureDetailsView(detail: detail) }
        }
        .padding(.leading, 24)
    }

    // MARK: Drafts

    @ViewBuilder
    private var drafts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Drafts")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if model.isLoading {
                ProgressView("Looking for your drafts…").controlSize(.small)
            } else if let drafts = model.drafts {
                if drafts.isEmpty {
                    Text("You haven't shared any drafts.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(drafts) { row($0) }
            } else {
                if let draft = model.newDraft {
                    row(draft)
                    Text("Anglesite couldn't read your other drafts.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button("Look Again") { Task { await model.reload() } }
            }
        }
    }

    private func row(_ draft: SharedDraft) -> some View {
        let date = draft.sharedAt.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute())
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Shared \(date)").fontWeight(.medium)
                if draft.id == model.newDraft?.id {
                    Text("New")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                }
                Spacer()
                if model.deletingID == draft.id {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(Text("Deleting"))
                }
            }
            if let url = draft.url {
                Text(verbatim: url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
            } else {
                Text("Nobody can open this draft, because it has no link.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                if let url = draft.url {
                    Button("Copy Link") { copy(url) }
                    ShareLink(item: url)
                    Button("Open") { openURL(url) }
                }
                Button("Delete…", role: .destructive) { pendingDelete = draft }
                    .disabled(model.isSharing || model.deletingID != nil)
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        // The buttons say the same words in every row.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Draft shared \(date)"))
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if model.isSharing {
                ProgressView().controlSize(.small)
                Text(model.canStop
                     ? String(localized: "Building and checking your draft. This can take a few minutes.")
                     : String(localized: "Uploading your draft."))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.unavailable == nil {
                Text("Cloudflare keeps 100 drafts on its free plan, then deletes the oldest.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if model.isSharing, model.canStop {
                Button("Stop") { model.stop() }
                    .keyboardShortcut(".", modifiers: .command)
            }
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Share a Draft", action: share)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canShare)
        }
        .padding(12)
    }

    // MARK: Actions

    private func share() {
        Task {
            await model.share()
            if model.newDraft != nil {
                AccessibilityNotification.Announcement(String(localized: "Your draft is ready.")).post()
            } else if let failure = model.failure {
                AccessibilityNotification.Announcement(failure.ownerFacing.summary).post()
            }
        }
    }

    private func delete(_ draft: SharedDraft) {
        Task {
            await model.delete(draft)
            AccessibilityNotification.Announcement(
                model.failure?.ownerFacing.summary ?? String(localized: "Draft deleted")).post()
        }
    }

    private func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        AccessibilityNotification.Announcement(String(localized: "Link copied")).post()
    }
}
