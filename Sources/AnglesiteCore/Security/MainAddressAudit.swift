import Foundation

/// Checks that every way to type a site's address leads to its main one (#1994). Companion to
/// ``DomainResolutionAudit`` and ``TLSCertificateAudit``.
///
/// The main address is the domain the owner declared in `anglesite.json`, or its `www.` form when
/// that is the address the site's own links use (`mainAddress(domain:config:)`).
///
/// Every finding is `.informational`: Anglesite sets up no redirects between addresses, and the
/// switch to `https` has its own command.
public enum MainAddressAudit {
    /// Asks the live site and grades the answers.
    ///
    /// Returns nothing for a site on Cloudflare whose domain isn't attached to it yet, because
    /// that address can still be another website.
    ///
    /// - Parameters:
    ///   - declared: The site's `anglesite.json`.
    ///   - live: The zone's settings, as Cloudflare gave them.
    ///   - domain: The declared domain, which is also its Cloudflare zone's name.
    ///   - www: Whether `www.<domain>` resolves. When it doesn't there is no second address to
    ///     check, and ``DomainResolutionAudit`` reports it.
    ///   - sourceDirectory: The site's `Source/` directory, for its published address.
    ///   - landingProbe: Follows an address to the one it ends on.
    ///   - certificateProbe: Reads the certificate of the `www.` address.
    public static func findings(
        declared: DomainConfig, live: CloudflareZoneState, domain: String, www: DomainResolutionResult,
        sourceDirectory: URL, landingProbe: any LandingAddressProbing, certificateProbe: any TLSCertificateProbing
    ) async -> [DomainConfigAudit.Finding] {
        let onCloudflare = DeployTargetKind(identifier: declared.deployTarget) != .githubPages
        let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory)) ?? ""
        if onCloudflare {
            guard SiteAddress.confirmedDomain(in: config)?.lowercased() == domain.lowercased() else { return [] }
        }
        async let landing = landingProbe.landingHost(from: domain)
        var wwwLanding: String?
        var wwwCertificate: [DomainConfigAudit.Finding] = []
        if www == .resolved {
            let host = "www.\(domain)"
            async let landed = landingProbe.landingHost(from: host)
            // Without a certificate for it, `www` can't send a visitor anywhere.
            wwwCertificate = TLSCertificateAudit.evaluate(domain: host, result: await certificateProbe.probe(host: host))
            wwwLanding = await landed
        }
        let addresses = www == .resolved
            ? evaluate(
                domain: domain, main: mainAddress(domain: domain, config: config),
                landing: await landing, wwwLanding: wwwLanding)
            : evaluate(domain: domain, main: domain, landing: await landing, wwwLanding: nil)
        return addresses + wwwCertificate
            + (onCloudflare ? evaluateSecureRedirect(domain: domain, declared: declared, live: live) : [])
    }

    /// The address the site's links use: `www.<domain>` when the owner wrote that in `SITE_URL`,
    /// which ``SiteAddress/published(in:)`` keeps, else the declared domain itself.
    static func mainAddress(domain: String, config: String) -> String {
        let domain = domain.lowercased(), www = "www.\(domain)"
        let published = SiteAddress.published(in: config).flatMap { WebAddress($0)?.host }
        return published == WebAddress.asciiHost(www) ? www : domain
    }

    /// Grades where the two addresses lead.
    ///
    /// - Parameters:
    ///   - domain: The declared domain.
    ///   - main: Which of `domain` and `www.<domain>` is the site's main address.
    ///   - landing: The host a visitor to `domain` ends up at; `nil` for "don't know".
    ///   - wwwLanding: The same for `www.<domain>`.
    /// - Returns: Zero or one finding. A main address that leads elsewhere comes first, because
    ///   the other address is usually where it leads.
    static func evaluate(
        domain: String, main: String, landing: String?, wwwLanding: String?
    ) -> [DomainConfigAudit.Finding] {
        let domain = domain.lowercased(), main = main.lowercased()
        let mainIsWWW = main != domain
        let other = mainIsWWW ? domain : "www.\(domain)"
        let mainLanding = (mainIsWWW ? wwwLanding : landing)?.lowercased()
        let otherLanding = (mainIsWWW ? landing : wwwLanding)?.lowercased()

        if let mainLanding, mainLanding != WebAddress.asciiHost(main) {
            // The site's Worker sends a page request on its other address to the main one (#2688), so
            // a main address that leads back there makes a loop.
            let loop = mainLanding == WebAddress.asciiHost(other)
                ? " Until then, signing in with your site's address can fail, because each address sends the browser to the other." : ""
            return [finding(
                title: "Main address leads somewhere else",
                detail: "Your site's main address is \(main), and its links use it, but \(main) sends visitors to \(mainLanding). Remove that redirect where you manage the domain.\(loop)")]
        }
        guard let otherLanding, otherLanding != WebAddress.asciiHost(main) else { return [] }
        if otherLanding == WebAddress.asciiHost(other) {
            return [finding(
                title: "\(other) doesn't lead to your main address",
                detail: "Your site's main address is \(main), but \(other) shows a page without sending visitors there. Search engines can treat the two as different sites. Where you manage the domain, set \(other) to redirect to \(main).")]
        }
        return [finding(
            title: "\(other) leads somewhere else",
            detail: "\(other) sends visitors to \(otherLanding) and not to your site's main address, \(main). It may still be set up for an earlier site. Where you manage the domain, set \(other) to redirect to \(main).")]
    }

    /// Whether visitors who type the address without `https` get the secure site: Cloudflare's
    /// Always Use HTTPS setting. Read from the zone and not probed, because App Transport Security
    /// blocks the `http` request a probe would need.
    ///
    /// Reports nothing when `anglesite.json` declares the setting either way:
    /// ``DomainConfigAudit`` already fixes one that is declared on, and off is the owner's choice.
    static func evaluateSecureRedirect(
        domain: String, declared: DomainConfig, live: CloudflareZoneState
    ) -> [DomainConfigAudit.Finding] {
        guard !live.alwaysUseHTTPS, declared.edge?.alwaysUseHTTPS == nil else { return [] }
        return [finding(
            title: "Visitors aren't always moved to the secure address",
            detail: "Someone who opens http://\(domain) can stay on a connection that isn't secure, because Cloudflare's Always Use HTTPS setting is off. Choose Website ▸ Harden… to turn it on.")]
    }

    private static func finding(title: String, detail: String) -> DomainConfigAudit.Finding {
        .init(category: .edge, title: title, detail: detail, remediation: .informational)
    }
}
