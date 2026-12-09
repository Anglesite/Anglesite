import SwiftUI
import AnglesiteCore

/// The New Site chooser's EmDash setup choice (#2106): set up a new EmDash, or connect one the
/// owner already has. Connecting finds the EmDash sites in the owner's Cloudflare account
/// (signing in first if needed) and lets them pick one. Owner terms throughout (decision D1):
/// sites, images and plugins, never Workers or databases.
struct EmDashSetupRow: View {
    @Bindable var model: NewSiteWizardModel
    /// The sign-in, with the same timeout and stall hint as Publish Site and Buy a Domain (#2308).
    let signIn: EmDashSignInModel

    var body: some View {
        @Bindable var search = model.emdashSearch
        VStack(alignment: .leading, spacing: 8) {
            Picker("EmDash:", selection: $model.connectsExistingEmDash) {
                Text("Set Up a New One").tag(false)
                Text("Connect One I Already Have").tag(true)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .accessibilityIdentifier(AXID.newSiteEmDashSetup)
            if model.connectsExistingEmDash {
                chooser(search: $search.selectedWorkerName)
            }
        }
        // Leaving the chooser must not leave a sign-in window waiting behind it.
        .onDisappear { signIn.cancel() }
        // Look as soon as the owner picks "connect", without a second click.
        .task(id: model.connectsExistingEmDash) {
            if model.connectsExistingEmDash, model.emdashSearch.state == .idle {
                await model.emdashSearch.search()
            }
        }
    }

    @ViewBuilder private func chooser(search selection: Binding<String?>) -> some View {
        switch model.emdashSearch.state {
        case .idle, .searching:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Looking for your EmDash sites…").font(.callout).foregroundStyle(.secondary)
            }
        case .needsSignIn where signIn.isSigningIn:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Signing in…").font(.callout).foregroundStyle(.secondary)
                    Button("Cancel") { signIn.cancel() }
                }
                if let hint = signIn.hint {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .needsSignIn:
            HStack {
                Text("Sign in to Cloudflare so Anglesite can find your EmDash sites.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Sign In to Cloudflare…") { signIn.begin() }
            }
        case .found(let installs) where installs.isEmpty:
            HStack {
                Text("No EmDash sites were found in your Cloudflare account.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Search Again") { search() }
            }
        case .found(let installs):
            VStack(alignment: .leading, spacing: 4) {
                Picker("Site:", selection: selection) {
                    Text("Choose…").tag(String?.none)
                    ForEach(installs) { install in
                        Text(install.workerName).tag(Optional(install.workerName))
                    }
                }
                .fixedSize()
                .accessibilityIdentifier(AXID.newSiteEmDashSite)
                if model.emdashSearch.selectedInstall?.problem == .mediaBucketUnclear {
                    Text("Anglesite can't tell where this EmDash site keeps its images, so it can't connect it.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(signIn.message(for: failure))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Try Again") { search() }
                }
                if let detail = model.emdashSearch.failureDetail, !detail.isEmpty {
                    FailureDetailsView(detail: detail)
                }
            }
        }
    }

    private func search() {
        Task { await model.emdashSearch.search() }
    }

    /// Three-part copy (#2292): what happened, what is safe, the next step. Looking for EmDash
    /// sites only reads the owner's Cloudflare account, so their EmDash sites are unchanged in
    /// every case. The technical text is ``EmDashInstallSearch/failureDetail``, under Show Details.
    static func message(for failure: EmDashInstallSearch.Failure) -> String {
        switch failure {
        case .cannotReadDatabases:
            return String(localized: "Anglesite couldn't read your EmDash sites with this Cloudflare sign-in. Your EmDash sites are unchanged. Sign out in Settings ▸ Advanced ▸ Credentials, then sign in again here.")
        case .signInRefused:
            return String(localized: "Cloudflare didn't accept the saved sign-in. Your EmDash sites are unchanged. Sign out in Settings ▸ Advanced ▸ Credentials, then sign in again here.")
        // Only when the token really sees no account: a failed lookup is `.unavailable` or
        // `.signInRefused` (#2481 review).
        case .noAccount:
            return String(localized: "Anglesite couldn't find a Cloudflare account for this sign-in. Your EmDash sites are unchanged. Sign out in Settings ▸ Advanced ▸ Credentials, then sign in again with the account that has your EmDash site.")
        case .signInFailed:
            return String(localized: "Anglesite couldn't finish signing in to Cloudflare. Your EmDash sites are unchanged. Try again in a moment.")
        case .unavailable:
            return String(localized: "Anglesite couldn't reach Cloudflare to look for your EmDash sites. Your EmDash sites are unchanged. Try again in a moment.")
        }
    }

    /// What connecting does to the owner's site, for the confirmation before the site is created.
    static func connectMessage(for install: EmDashInstall) -> String {
        var message = String(localized: "The website will switch to the design you chose here. Its articles, writers and settings stay in EmDash.")
        let stopping = install.pluginsThatStop
        if stopping.count == 1, let plugin = stopping.first {
            message += "\n\n" + String(localized: "This plugin will stop working: \(plugin).")
        } else if !stopping.isEmpty {
            let list = stopping.formatted(.list(type: .and))
            message += "\n\n" + String(localized: "These plugins will stop working: \(list).")
        }
        return message
    }
}
