import AnglesiteCore
import AppKit
import SwiftUI

/// File ▸ Join a Site…: a person chooses a site that their team edits, and gets a full copy on this Mac.
struct JoinSiteView: View {
    static let windowID = "join-site"

    /// Opens the site.
    let onJoined: (SiteStore.Site) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var model = JoinSiteModel.forWindow()
    /// `nil` until the app is registered with GitHub. The person pastes a token then.
    @State private var gitHubSignIn = GitHubAppRegistration.anglesite.map { registration in
        GitHubSignInModel(
            registration: registration, needsOwnRepositories: false,
            copyToClipboard: { text in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            },
            openURL: { NSWorkspace.shared.open($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Join a Site").font(.title2.bold())
            switch model.step {
            case .signIn: signIn
            case .loading:
                progress("Getting your sites from GitHub…")
                Spacer()
                buttons { EmptyView() }
            case .sites: sites
            case .joining(let site): joining(site)
            }
        }
        .padding(24)
        .frame(width: 520)
        .frame(minHeight: 360, alignment: .topLeading)
        .windowDismissBehavior(model.isJoining ? .disabled : .automatic)
        .task {
            gitHubSignIn?.onConnected = { [model] account in
                AppSettings.shared.gitHubAccount = account
                model.start()
            }
            model.start()
        }
        .onDisappear {
            model.close()
            gitHubSignIn?.cancel()
        }
    }

    // MARK: The sign-in

    @ViewBuilder private var signIn: some View {
        explanation("Your team keeps the site on GitHub. Sign in with the GitHub account that your team added to the site.")
        failure
        if let gitHub = gitHubSignIn {
            GitHubSignInView(model: gitHub, explanation: Self.accessExplanation, onCancel: { dismiss() })
                .padding(-20)
        } else {
            explanation("Create a token on GitHub, then paste it here. It is a long password that only Anglesite uses. Anglesite keeps it on this Mac.")
            Link("Create a Token on GitHub", destination: URL(string: "https://github.com/settings/tokens/new?scopes=repo&description=Anglesite")!)
            SecureField("GitHub token", text: $model.token, prompt: Text("Required"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await model.submitToken() } }
                .disabled(model.isCheckingToken)
            Spacer()
            buttons {
                Button("Sign In") { Task { await model.submitToken() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isCheckingToken || model.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private static let accessExplanation = String(localized: """
        Anglesite uses this access to get your team's site, and to publish your changes with your name. \
        The sign-in stays on this Mac. To remove it, use Sign Out in Settings ▸ Hosting.
        """)

    // MARK: The list

    @ViewBuilder private var sites: some View {
        if let answer = model.answer {
            HStack(alignment: .firstTextBaseline) {
                Text("Signed in to GitHub as \(answer.person.login)").foregroundStyle(.secondary)
                Spacer()
                Button("Use Another Account…") {
                    gitHubSignIn?.cancel()
                    model.signInAgain()
                }
                .buttonStyle(.link)
            }
            .font(.callout)
            if answer.sites.isEmpty {
                explanation("This account has no site that it can edit. Ask the person who made the site to add \(answer.person.login) to it on GitHub, then try again.")
            } else {
                List(answer.sites, selection: $model.selection) { site in row(site) }
                    .listStyle(.bordered)
                    .frame(minHeight: 120)
                explanation("You get a full copy on this computer. The first download can take some minutes. After that, only changes download.")
                folder
            }
        }
        failure
        Spacer(minLength: 0)
        buttons {
            if model.answer?.sites.isEmpty == true || (model.failure != nil && model.selected == nil) {
                Button("Try Again") { model.start() }
            }
            let isHere = model.selected.flatMap { model.siteHere($0) } != nil
            Button(isHere ? "Open" : "Join") {
                model.joinOrOpenSelected { site in
                    onJoined(site)
                    dismiss()
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(model.selected == nil)
        }
    }

    private func row(_ site: GitHubSharedSites.Site) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(site.name)
                Text(verbatim: site.id).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.siteHere(site) != nil {
                Text("On this Mac").foregroundStyle(.secondary)
            } else if let size = site.size {
                Text(size, format: .byteCount(style: .file)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var folder: some View {
        #if !ANGLESITE_MAS
        HStack(alignment: .firstTextBaseline) {
            Text("The site goes in the folder \((model.folder.path as NSString).abbreviatingWithTildeInPath)")
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Change…") { model.chooseFolder() }.buttonStyle(.link)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        #endif
    }

    // MARK: The download

    @ViewBuilder private func joining(_ site: GitHubSharedSites.Site) -> some View {
        if let received = model.received {
            Text("Downloading “\(site.name)”…")
            let text = received.formatted(.byteCount(style: .file))
            if let size = site.size, size > 0 {
                // GitHub gives the size only approximately, so the bar waits near its end.
                ProgressView(value: min(Double(received) / Double(size), 0.98))
                Text("\(text) of about \(size.formatted(.byteCount(style: .file)))").monospacedDigit().foregroundStyle(.secondary)
            } else {
                ProgressView().progressViewStyle(.linear)
                Text(verbatim: text).monospacedDigit().foregroundStyle(.secondary)
            }
        } else {
            progress("Checking the files…")
        }
        Spacer()
        HStack {
            Spacer()
            Button("Cancel") { model.cancelJoin() }.keyboardShortcut(.cancelAction)
        }
    }

    // MARK: Parts

    @ViewBuilder private var failure: some View {
        if let failure = model.failure?.ownerFacing {
            StatusLabel(failure.summary, tone: .danger).fixedSize(horizontal: false, vertical: true)
            if let detail = failure.detail { FailureDetailsView(detail: detail) }
        }
    }

    private func explanation(_ text: LocalizedStringKey) -> some View {
        Text(text).fixedSize(horizontal: false, vertical: true)
    }

    private func progress(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
        }
    }

    private func buttons(@ViewBuilder _ others: () -> some View) -> some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            others()
        }
    }
}
