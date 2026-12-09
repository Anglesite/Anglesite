// Sources/AnglesiteMobile/PostListScreen.swift
import SwiftUI
import AnglesiteIOS
import AnglesiteCore
import AnglesiteMobileCore

/// The middle column (#869): a site's posts — drafts included — from the Micropub `q=source`
/// list, optionally filtered to one content type. Selection drives the composer column
/// (`PostListItemSelection`, in `AnglesiteMobileCore`).
struct PostListScreen: View {
    let model: PostListModel
    /// The collection to filter by (`nil` = every post).
    let collection: String?
    @Binding var selection: PostListItemSelection?

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                ProgressView("Loading posts…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .authRequired:
                ContentUnavailableView {
                    Label("Sign In Needed", systemImage: "person.badge.key")
                } description: {
                    Text("Your site needs you to sign in again before your posts can be shown.")
                }
            case .failed(let failure, previous: let previous) where previous.isEmpty:
                ContentUnavailableView {
                    Label("Couldn't Load Posts", systemImage: "wifi.slash")
                } description: {
                    Text(verbatim: Self.summary(for: failure.kind))
                    // The HTTP status and the site's answer stay behind Show Details (#2292).
                    if let detail = failure.detail {
                        DisclosureGroup("Show Details") {
                            Text(verbatim: detail)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.caption)
                    }
                } actions: {
                    Button("Try Again") { Task { await model.refresh() } }
                        .buttonStyle(.borderedProminent)
                }
            case .posts, .failed:
                list
            }
        }
        .task { await model.refresh() }
        .refreshable { await model.refresh() }
    }

    /// The owner sentence for a failed fetch: what happened and the next step (#2292). Loading
    /// the list changes nothing on the site, so there is nothing to call safe. The literals stay
    /// in this target for String Catalog extraction; the kind comes from
    /// `MicropubError.failureKind` (AnglesiteCore).
    private static func summary(for kind: MicropubFailureKind?) -> String {
        switch kind {
        case .unreachable:
            return String(localized: "Anglesite couldn't reach your site. Check your connection, then try again.")
        case .serverTrouble:
            return String(localized: "Your site's server had a problem. Try again in a few minutes.")
        case .declined, .unconfirmed:
            return String(localized: "Anglesite couldn't read your site's list of posts. Update and redeploy your site from Anglesite on your Mac.")
        case .signInRequired:
            return String(localized: "Your site needs you to sign in again.")
        case .noMediaEndpoint, .signingUnavailable, nil:
            return String(localized: "Anglesite couldn't load your posts. Try again.")
        }
    }

    private var rows: [PostListModel.Item] { model.items(inCollection: collection) }

    private var list: some View {
        List(selection: $selection) {
            if case .failed(let failure, _) = model.state {
                Label {
                    Text(verbatim: Self.summary(for: failure.kind))
                } icon: {
                    Image(systemName: "wifi.slash")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            ForEach(rows) { item in
                NavigationLink(value: PostListItemSelection.existing(item)) {
                    HStack {
                        Text(verbatim: item.title)
                            .lineLimit(2)
                        Spacer()
                        if item.isDraft {
                            Text("Draft")
                                .font(.caption)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(.quaternary))
                        }
                    }
                }
            }
        }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView {
                    Label("No Posts Yet", systemImage: "square.and.pencil")
                } description: {
                    Text("Posts you create appear here, drafts included.")
                }
            }
        }
    }
}
