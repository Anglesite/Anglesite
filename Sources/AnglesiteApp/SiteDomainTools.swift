import Foundation
import Observation
import AnglesiteCore

/// The commands that set up a site's address and email, and the Cloudflare services that work on
/// that address: protection, AI search, agent readiness and Tor access.
///
/// `SiteWindowModel` owns one for as long as its window is open. Each command keeps its own model,
/// which runs the work and drives the command's sheet; this type decides when a command may start,
/// and which sheet follows another.
@MainActor
@Observable
final class SiteDomainTools {
    /// The site the window shows now. Set by the window as soon as both exist.
    @ObservationIgnored var openSite: () -> SiteStore.Site? = { nil }

    /// Website ▸ Domain….
    var domain = DomainModel()
    /// Website ▸ Connect a Domain….
    var connectDomain = ConnectDomainModel()
    var buyDomain = BuyDomainModel()
    /// Non-nil ⟺ the Email Setup wizard is presented (`.sheet(item:)`), same fresh-construction-
    /// from-the-site pattern as `SiteAssistants.copyEditModel` (#769). Reachable both from
    /// Website ▸ Email Setup… (grouped with Domain/Connect a Domain — it writes DNS records,
    /// same as those two, not a content-assistant tool) and from the "Set up email" button in
    /// the Domain sheet.
    var emailSetupModel: EmailSetupModel?
    /// Website ▸ Harden….
    var harden = HardenModel()
    /// Website ▸ AI Search….
    var aiSearch = AISearchModel()
    var domainConfigAudit = DomainConfigAuditModel()
    /// Cloudflare Agent Readiness score for the deployed site (#1248).
    var agentReadiness = AgentReadinessModel()
    /// Website ▸ Onion Routing….
    var onionRouting = OnionRoutingModel()

    /// Points the models that read or change the site's files at `site`.
    func configure(site: CurrentSite) {
        domain.configure(site: site)
        connectDomain.configure(site: site)
        buyDomain.configure(site: site)
        harden.configure(site: site)
        domainConfigAudit.configure(site: site)
        agentReadiness.configure(site: site)
    }

    // MARK: - What can start now

    private var hasValidSite: Bool { openSite()?.isValid == true }

    var canOpenDomain: Bool { openSite() != nil && !domain.isRunning }
    var canOpenEmailSetup: Bool { openSite() != nil }
    var canRunHarden: Bool { hasValidSite && !harden.isRunning }
    var canRunAISearch: Bool { hasValidSite && !aiSearch.isRunning }
    var canRunDomainConfigAudit: Bool { hasValidSite && !domainConfigAudit.isRunning }
    var canRunAgentReadiness: Bool { hasValidSite && !agentReadiness.isRunning }
    var canRunOnionRouting: Bool { hasValidSite && !onionRouting.isRunning }

    // MARK: - Email Setup

    /// Presents the Email Setup wizard (#769), same fresh-construction pattern as
    /// `SiteAssistants.presentCopyEdit()`. Prefills the domain field from `anglesite.json`'s
    /// declared hostname when the owner has already gone through Domain/Connect a Domain; leaves
    /// it blank otherwise (the wizard itself doesn't require the site to be attached to a domain
    /// yet).
    func presentEmailSetup() {
        guard emailSetupModel == nil, let site = openSite() else { return }
        let config = try? DomainConfigStore(sourceDirectory: site.sourceDirectory).load()
        emailSetupModel = EmailSetupModel(
            siteID: site.id, sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
            domain: config?.domain?.hostname ?? "", currentProvider: config?.email?.provider)
    }

    // MARK: - One sheet after another

    /// Sequences the "Set up email" handoff to `EmailSetupSheetView` after the Domain sheet's own
    /// dismissal transaction finishes, as ``connectDomainSheetDidClose()`` does for Buy Domain.
    func domainSheetDidClose() {
        guard domain.pendingEmailSetup else { return }
        domain.pendingEmailSetup = false
        presentEmailSetup()
    }

    /// Sequences the "Buy a Domain" handoff to `BuyDomainSheetView` after the Connect a Domain
    /// sheet's own dismissal transaction finishes, rather than flipping both sheets'
    /// `sheetPresented` bindings synchronously from one button action — see
    /// `ConnectDomainModel.pendingBuyDomain`'s doc comment.
    ///
    /// - Returns: Whether Buy a Domain follows.
    @discardableResult
    func connectDomainSheetDidClose() -> Bool {
        guard connectDomain.pendingBuyDomain else { return false }
        connectDomain.pendingBuyDomain = false
        buyDomain.openSheet()
        return true
    }
}
