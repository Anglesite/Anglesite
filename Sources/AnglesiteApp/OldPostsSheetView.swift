import SwiftUI
import UniformTypeIdentifiers
import AnglesiteCore

/// Website ▸ Keep Old Mastodon Posts… (#2693). The owner chooses the archive of an old account, sees
/// what is in it, and adds the public posts to the site as an archive of their own.
struct OldPostsSheetView: View {
    let model: OldPostsModel
    @State private var isChoosing = false
    /// The account that the owner is asked about before its posts go.
    @State private var removing: OldPostsRecord?

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: String(localized: "Keep Old Mastodon Posts"),
                subtitle: String(localized: "Put the posts of an old account on your site")
            ) {
                Image(systemName: "archivebox")
                    .foregroundStyle(.blue)
                    .font(.title2)
            }
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                content
                if let failure = model.failure {
                    FailureNote(failure: OldPostsFailure.copy(for: failure), font: .callout)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            footer
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        // Safari unpacks a ZIP file that it downloads, so the owner can have a folder.
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.zip, .folder]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                model.choose(url) { if scoped { url.stopAccessingSecurityScopedResource() } }
            case .failure(let error):
                model.couldNotOpen(detail: OwnerPhrasing.technicalDetail(for: error))
            }
        }
        .confirmationDialog(
            "Remove the old posts of \(removing?.name ?? "")?", isPresented: isAskingToRemove, presenting: removing
        ) { account in
            Button("Remove", role: .destructive) { model.remove(account) }
        } message: { _ in
            Text("Their pages go offline when you publish your site. You can add them again from the archive.")
        }
    }

    private var isAskingToRemove: Binding<Bool> {
        Binding { removing != nil } set: { if !$0 { removing = nil } }
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .start: start
        case .reading: progress("Reading your archive…")
        case .review(let summary): review(summary)
        case .adding: progress("Adding your old posts to your site…")
        case .removing: progress("Removing the old posts from your site…")
        case .added(let account): added(account)
        }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mastodon can't move posts. Anglesite can make pages for them on your site, from the archive of your old account.")
            VStack(alignment: .leading, spacing: 6) {
                Text("1. On your old server, go to Preferences ▸ Import and export ▸ Data export, and request your archive.")
                Text("2. When Mastodon sends you an email, download the archive.")
                Text("3. Choose the ZIP file here, or the folder it unpacks to.")
            }
            Text("Only posts that everyone could see are added. Anglesite leaves out your followers-only and direct posts, your boosts, and your bookmarks.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !model.accounts.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Already on your site").font(.headline)
                    ForEach(model.accounts) { account in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(account.name) on \(account.host): ^[\(account.posts) post](inflect: true)")
                                address(of: account)
                            }
                            Spacer()
                            Button("Remove…") { removing = account }
                                .accessibilityIdentifier(AXID.oldPostsRemove)
                        }
                    }
                }
            }
        }
    }

    private func review(_ summary: OldPostsModel.Summary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Anglesite can add ^[\(summary.posts) public post](inflect: true) of **\(summary.name)** on \(summary.host).")
            VStack(alignment: .leading, spacing: 4) {
                if summary.media > 0 {
                    Text("^[\(summary.media) media file](inflect: true) (\(Int64(summary.mediaBytes), format: .byteCount(style: .file))) will be added too.")
                }
                if summary.privatePosts > 0 {
                    Text("^[\(summary.privatePosts) post](inflect: true) that not everyone could see will be left out.")
                }
                if summary.stoppedPosts > 0 {
                    Text("^[\(summary.stoppedPosts) public post](inflect: true) will be left out. Something in it looks like a phone number, an ID number, or a password, and that stops you from publishing.")
                }
                if summary.missingMedia > 0 {
                    Text("^[\(summary.missingMedia) file](inflect: true) can't be added. It's missing from the archive, larger than 25 MB, or of a kind that browsers don't show.")
                }
                if summary.unreadablePosts > 0 {
                    Text("^[\(summary.unreadablePosts) post](inflect: true) can't be read and will be left out.")
                }
            }
            Text("The posts get pages of their own. They don't go in your feeds, and your followers don't get them again.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func added(_ account: OldPostsRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Your old posts are on your site.", systemImage: "checkmark.circle.fill")
                .labelStyle(.status(.success))
            if model.address(of: account) == nil {
                Text("Publish your site to put them online.")
            } else {
                Text("Publish your site to put them online at this address:")
                address(of: account)
            }
            Text("No page of your site links to them yet. You can add a link where you want one.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func address(of account: OldPostsRecord) -> some View {
        if let address = model.address(of: account) {
            Text(verbatim: address.absoluteString)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private func progress(_ title: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(title)
        }
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack {
            Button("Close") { model.isPresented = false }
                .keyboardShortcut(.cancelAction)
            Spacer()
            switch model.step {
            case .start:
                Button("Choose Archive…") { isChoosing = true }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier(AXID.oldPostsChoose)
            case .review(let summary):
                Button("Choose Another…") { isChoosing = true }
                Button("Add to My Site") { model.add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(summary.posts == 0)
                    .accessibilityIdentifier(AXID.oldPostsAdd)
            case .reading, .adding, .removing, .added:
                EmptyView()
            }
        }
        .padding(16)
    }
}

/// Owner-facing words for what can go wrong with an archive of old posts (#2693).
enum OldPostsFailure {
    static func copy(for failure: OldPostsModel.Failure) -> OwnerFacingCopy.Failure {
        let unchanged = String(localized: "Your site is unchanged.")
        return switch failure {
        case .notAnArchive:
            words(
                String(localized: "This isn't a Mastodon archive."),
                next: String(localized: "Choose the ZIP file that Mastodon made, or the folder that it unpacks to."))
        case .unreadable:
            words(
                String(localized: "Anglesite couldn't read this archive."),
                next: String(localized: "Download it again. If that doesn't help, double-click the ZIP file and choose the folder."))
        case .tooLarge:
            words(
                String(localized: "This archive is too large to open as a ZIP file."),
                next: String(localized: "Double-click it in the Finder, then choose the folder that it unpacks to."))
        case .noPublicPosts:
            words(
                String(localized: "This archive has no posts that everyone could see."),
                next: String(localized: "Anglesite adds only public posts."))
        case .anotherAccount(let name):
            words(
                String(localized: "Your site already has the posts of \(name), from the same server."), safe: unchanged,
                next: String(localized: "Anglesite can keep the posts of one account for each server. To keep this one, remove the other one first."))
        case .tooManyPosts:
            words(
                String(localized: "This archive has more posts and pictures than your site can publish."), safe: unchanged,
                next: String(localized: "Cloudflare publishes 20,000 files for each site."))
        case .notAdded(let detail):
            words(
                String(localized: "Anglesite couldn't add your old posts."),
                next: String(localized: "Try again."), detail: detail)
        case .notRemoved(let detail):
            words(
                String(localized: "Anglesite couldn't remove the old posts."), safe: String(localized: "They are still on your site."),
                next: String(localized: "Try again."), detail: detail)
        }
    }

    private static func words(
        _ happened: String, safe: String? = nil, next: String, detail: String? = nil
    ) -> OwnerFacingCopy.Failure {
        .init(summary: OwnerFacingCopy.failure(happened, safe: safe, next: next).summary, detail: detail)
    }
}
