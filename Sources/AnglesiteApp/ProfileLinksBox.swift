import AnglesiteCore
import AppKit
import SwiftUI

/// The links box in Site Settings ▸ Social: the owner's profiles on other services, and what a
/// service still needs before Mastodon can mark its link as verified (#2695).
///
/// Whether the mark shows is for Mastodon to decide, so no text here promises it.
struct ProfileLinksBox: View {
    let rows: [ProfileLinkCheck.Row]
    let layout: ProfileLinksLayoutMigration.Layout

    var body: some View {
        SettingsBox(title: "Profile Links") {
            VStack(alignment: .leading, spacing: 10) {
                note(layoutNote)
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: row.name)
                                .frame(minWidth: 120, alignment: .leading)
                            Text(verbatim: row.value)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        .accessibilityElement(children: .combine)
                        advice(row.advice)
                    }
                }
            }
        }
    }

    private var layoutNote: LocalizedStringKey {
        switch layout {
        case .linksProfiles:
            "Your home page links to these profiles, which shows other services that they are yours. Publish your site to bring a change online."
        case .older:
            "Your home page doesn't link to these profiles yet. Close this site and open it again, then publish it."
        case .ownersOwn:
            "Anglesite doesn't add these profiles to your home page, because its layout is your own. For each one, add a link with rel=\"me\" there."
        }
    }

    @ViewBuilder
    private func advice(_ advice: ProfileLinkCheck.Advice) -> some View {
        switch advice {
        case .nothing:
            EmptyView()
        case .gravatarChecking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                note("Checking how Mastodon can match this link…")
            }
        case .gravatarSteps(let address, let homePage):
            VStack(alignment: .leading, spacing: 6) {
                note("Gravatar removes the slash at the end of your site's address, so Mastodon doesn't find your site there. Your site's other address can solve this:")
                note("1. \(address) leads to \(homePage). Anglesite checked this just now.")
                HStack(alignment: .firstTextBaseline) {
                    note("2. In Gravatar, open Verified accounts, then Fediverse, and enter \(address)")
                    Button("Copy Address") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(address, forType: .string)
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier(AXID.settingsCopyGravatarAddress)
                }
                note("3. Move Fediverse to the first place in that list.")
                note("Mastodon decides when it looks again and whether it shows the green mark.")
            }
        case .gravatarNeedsRedirect(let host, let homePage):
            note("Gravatar removes the slash at the end of your site's address, so Mastodon can't match this link yet. Where you manage your domain, set \(host) to redirect to \(homePage). The next steps then show here.")
        case .gravatarUnknown(let host):
            note("Gravatar removes the slash at the end of your site's address, so Mastodon can't match this link by itself. Anglesite couldn't check whether \(host) can solve this. Check your internet connection, then open this tab again.")
        case .gravatarCannotMatch:
            note("This link works, but it can't get Mastodon's green mark: Gravatar removes the slash at the end of your site's address.")
        case .keybaseCannotMatch:
            note("This link works, but it can't get Mastodon's green mark: Keybase shows your domain, and not a link that Mastodon accepts.")
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

#Preview {
    ProfileLinksBox(
        rows: ProfileLinkCheck.rows(
            links: [
                .init(name: "Gravatar", value: "https://gravatar.com/someone"),
                .init(name: "Keybase", value: "https://keybase.io/someone"),
            ],
            homePage: "https://example.com/", answer: .leads(to: "https://example.com/")),
        layout: .linksProfiles)
        .padding()
}
