import SwiftUI
import AppKit
import AnglesiteCore

/// The Website menu (menu-bar spec §2.9): the single home for "operate the site". Absorbs the
/// former Site menu (#511) and regroups it Configure → Preview → Publish → Quality → Grow →
/// Source → Run → Provider. Reads the `\.siteWindowModel` focused scene value; every live item
/// disables when no site window is focused, mirroring the toolbar via the shared `canRun…`
/// properties on `SiteWindowModel`.
struct WebsiteCommands: Commands {
    @FocusedValue(\.siteWindowModel) private var model

    /// Where a site without a copy yet would keep one (Settings ▸ Hosting, #1266).
    @AppStorage(AppSettings.Key.siteCopyHost) private var siteCopyHost: RepoHost = .cloudflareArtifacts

    /// Keep a copy on Cloudflare, or publish to GitHub (#1266).
    private func keepCopy() {
        guard let model, let site = model.site else { return }
        model.publish.publish(siteID: site.id, source: site.sourceDirectory, repoName: site.name, to: siteCopyHost)
    }

    var body: some Commands {
        CommandMenu("Website") {
            // Configure — in-app provider-backed views (spec §2.9). Website Settings opens
            // the same package Info.plist editor (PlistEditorView, #242) as the navigator's
            // Website row (#959); Analytics and Logs are separately tracked by #699 and still
            // planned.
            Button("Website Settings…") { model?.openWebsiteSettings() }
                .keyboardShortcut(",", modifiers: [.command, .shift])
                .disabled(model?.canOpenWebsiteSettings != true)
            Button("Navigation Menu…") { model?.openWebsiteSettings(landOn: .menu) }
                .disabled(model?.canOpenWebsiteSettings != true)
            PlannedItem("Analytics…")
            PlannedItem("Logs…")
            // An EmDash site's posts are written in EmDash's admin (#2050), which replaces the
            // in-app post editors on that site kind. Shown only there; disabled until
            // provisioning or connecting EmDash records the admin's address.
            if model?.showsOpenEmDash == true {
                Button("Open EmDash") { model?.openEmDash() }
                    .disabled(model?.canOpenEmDash != true)
                    .help(model?.canOpenEmDash == true
                        ? String(localized: "Write, edit and publish this site's posts in EmDash.")
                        : String(localized: "EmDash isn't set up for this site yet."))
            }

            Divider()

            Menu("Preview in") {
                Button("Default Browser") { model?.openPreviewInBrowser() }
                    .disabled(model?.canOpenPreviewInBrowser != true)

                Divider()

                PlannedItem("Safari")
                PlannedItem("Chrome")
                PlannedItem("Firefox")
            }

            Divider()

            // "Publish" is the user-facing verb (Personal Publishing OS, #334); the
            // pre-deploy check still gates it, no override (spec §2.9).
            Button("Publish Site…") { model?.publishing.deploySite() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(model?.canRunDeploy != true)

            // #2781: enabled for every site. The sheet says why when a site can't have drafts.
            Button("Share a Draft…") { model?.publishing.showShareDraft() }
                .disabled(model?.publishing.canShareDraft != true)

            // #2213: hold background publishing, per site, across relaunches. One item that
            // names what it will do, the way Mac menus toggle a state.
            if model?.publishing.isPublishingPaused == true {
                Button("Resume Publishing") { model?.publishing.resumePublishing() }
                    .disabled(model?.publishing.canResumePublishing != true)
            } else {
                Button("Pause Automatic Publishing") { model?.publishing.pauseAutomaticPublishing() }
                    .disabled(model?.publishing.canPauseAutomaticPublishing != true)
            }
            Button("Earlier Versions…") { model?.publishing.showEarlierVersions() }
                .disabled(model?.publishing.canShowEarlierVersions != true)

            Button("Recheck Readiness") { model?.recheckHealth() }
                .disabled(model?.canRecheckHealth != true)

            Button("Backup") { model?.backupSite() }
                .disabled(model?.canRunBackup != true)

            Divider()

            Button("Audit") { model?.auditSite() }
                .disabled(model?.canRunAudit != true)
            Button("Show Audit Results") { model?.audit.sheetPresented = true }
                .disabled(model?.audit.canShowResults != true)

            Button("Cleanup…") { model?.presentCleanup() }
                .disabled(model == nil)

            Button("Graph…") { Task { await model?.showGraph() } }
                .disabled(model?.canShowGraph != true)

            Button("Reader…") { model?.presentReader() }
                .disabled(model == nil)

            Button("Followers…") { model?.presentFollowers() }
                .disabled(model == nil)

            // #2946: only the site's own Worker takes what visitors send.
            Button("Forms…") { model?.presentForms() }
                .disabled(model?.social.forms.isAvailable != true)

            Button("Form Messages…") { model?.presentFormMessages() }
                .disabled(model?.social.formMessages.isAvailable != true)

            Button("Contacts…") { model?.presentContacts() }
                .disabled(model == nil)

            Button("Communities…") { model?.presentCommunities() }
                .disabled(model == nil)

            Button("Moderation…") { model?.presentModeration() }
                .disabled(model?.social.canOpenModeration != true)

            // #2671: moves the owner's followers from an old Mastodon account to this site.
            Button("Move from Mastodon…") { model?.social.mastodonMove.open() }
                .disabled(model?.social.canMoveFromMastodon != true)

            // #2693: makes pages for the public posts of an old account, from its archive.
            Button("Keep Old Mastodon Posts…") { model?.social.oldPosts.open() }
                .disabled(model?.social.canKeepOldPosts != true)

            // #2556: branded QR codes that open the site's public pages.
            Button("QR Codes…") { model?.openQRCodes() }
                .disabled(model?.canMakeQRCode != true)

            // Ellipsis items open a sheet for further input, per the HIG.
            Button("Harden…") { model?.domainTools.harden.openSheet() }
                .disabled(model?.domainTools.canRunHarden != true)

            Button("AI Search…") { model?.domainTools.aiSearch.openSheet() }
                .disabled(model?.domainTools.canRunAISearch != true)

            Button("Agent Readiness…") { model?.domainTools.agentReadiness.openSheet() }
                .disabled(model?.domainTools.canRunAgentReadiness != true)

            Button("Onion Routing…") { model?.domainTools.onionRouting.openSheet() }
                .disabled(model?.domainTools.canRunOnionRouting != true)

            Button("Safari Verification…") { model?.safariVerification.openSheet() }
                .disabled(model?.canRunSafariVerification != true)

            Button("Siri AI Readiness…") { model?.assistants.openSiriReadiness() }
                .disabled(model?.assistants.canOpenSiriReadiness != true)

            Divider()

            Button("Domain…") { model?.domainTools.domain.openSheet() }
                .disabled(model?.domainTools.canOpenDomain != true)

            Button("Connect a Domain…") { model?.domainTools.connectDomain.openSheet() }
                .disabled(model?.site == nil)

            Button("Email Setup…") { model?.domainTools.presentEmailSetup() }
                .disabled(model?.domainTools.canOpenEmailSetup != true)

            Button("Add Integration…") { model?.assistants.openIntegrationWizard() }
                .disabled(model?.assistants.hasSite != true)

            Button("Connect for CMS Mode…") { model?.presentMicropubConnect() }
                .disabled(model?.canOpenMicropubConnect != true)

            Button("Effects…") { model?.presentEffects() }
                .disabled(model?.canOpenEffects != true)

            Button("Apply a Theme…") { model?.assistants.openThemeApplyWizard() }
                .disabled(model?.assistants.canOpenThemeApplyWizard != true)

            Button("Design Settings…") { model?.assistants.presentDesignSettings() }
                .disabled(model?.assistants.hasSite != true)

            Menu("Assistant") {
                Button("Review Copy…") { model?.assistants.presentCopyEdit() }
                    .disabled(model?.assistants.hasSite != true)

                Button("Social Media Plan…") { model?.assistants.presentSocialPlan() }
                    .disabled(model?.assistants.hasSite != true)

                Button("Design Interview…") { model?.assistants.presentDesignInterview() }
                    .disabled(model?.assistants.hasSite != true)

                Button("Experiment Results…") { model?.assistants.presentExperimentStats() }
                    .disabled(model?.assistants.hasSite != true)
            }

            // The site's private copy (#1266). `origin` decides for a site that has one, so a site on
            // GitHub stays there; Settings ▸ Hosting decides for the rest, and says Cloudflare
            // unless the owner chose GitHub. Menus rebuild on every open, so a state-dependent item
            // is fine here (unlike the customizable toolbar, #519).
            if let remote = model?.publish.existingRemote {
                Button(remote.host == .github ? "View on GitHub" : "View on Cloudflare") {
                    NSWorkspace.shared.open(remote.url)
                }
            } else {
                Button(siteCopyHost == .github ? "Publish to GitHub…" : "Keep a Copy on Cloudflare…") { keepCopy() }
                    .disabled(model?.canKeepCopy != true)
            }

            Divider()

            Menu("Live Preview") {
                // Dev-server lifecycle (#515). Start covers the stopped and failed states;
                // Restart is for a wedged Astro process. Enablement rules are
                // `DevServerControls` in AnglesiteCore.
                Button("Start") { model?.startDevServer() }
                    .disabled(model?.canStartDevServer != true)

                Button("Stop") { model?.stopDevServer() }
                    .disabled(model?.canStopDevServer != true)

                // ⌥⌘R: plain ⌘R stays reserved for preview reload (#514).
                Button("Restart") { model?.restartDevServer() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(model?.canRestartDevServer != true)
            }

            Divider()

            Menu("Cloudflare") {
                PlannedItem("Dashboard")
                PlannedItem("Config…")
            }
        }
    }
}
