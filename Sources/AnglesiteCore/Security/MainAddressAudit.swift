import Foundation

/// Checks that every way to type a site's address leads to its main one (#1994). The main address
/// is the domain the owner declared in `anglesite.json`; the site's links, feeds and sitemap
/// already use it (``SiteAddress``). Companion to ``DomainResolutionAudit`` and
/// ``TLSCertificateAudit``.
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
    ///   - domain: The declared domain, which is also its Cloudflare zone's name.
    ///   - www: Whether `www.<domain>` resolves. It is checked only when it does; one that doesn't
    ///     is ``DomainResolutionAudit``'s to report.
    public static func findings(
        declared: DomainConfig, live: CloudflareZoneState, domain: String, www: DomainResolutionResult,
        sourceDirectory: URL, landingProbe: any LandingAddressProbing, certificateProbe: any TLSCertificateProbing
    ) async -> [DomainConfigAudit.Finding] {
        let onCloudflare = DeployTargetKind(identifier: declared.deployTarget) != .githubPages
        if onCloudflare {
            let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory)) ?? ""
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
        return evaluate(domain: domain, landing: await landing, wwwLanding: wwwLanding)
            + wwwCertificate
            + (onCloudflare ? evaluateSecureRedirect(domain: domain, declared: declared, live: live) : [])
    }

    /// Grades where the two addresses lead.
    ///
    /// - Parameters:
    ///   - domain: The site's main address.
    ///   - landing: The host a visitor to `domain` ends up at; `nil` for "don't know".
    ///   - wwwLanding: The same for `www.<domain>`.
    /// - Returns: Zero or one finding. A main address that leads elsewhere comes first, because
    ///   `www` is usually where it leads.
    static func evaluate(domain: String, landing: String?, wwwLanding: String?) -> [DomainConfigAudit.Finding] {
        let main = domain.lowercased(), www = "www.\(main)"
        if let landing = landing?.lowercased(), landing != main {
            return [finding(
                title: "Main address leads somewhere else",
                detail: "Your site's main address is \(main), and its links use it, but \(main) sends visitors to \(landing). Remove that redirect where you manage the domain.")]
        }
        switch wwwLanding?.lowercased() {
        case nil, main:
            return []
        case www:
            return [finding(
                title: "www doesn't lead to your main address",
                detail: "Your site's main address is \(main), but \(www) shows a page without sending visitors there. Search engines can treat the two as different sites. Where you manage the domain, set \(www) to redirect to \(main).")]
        case let other?:
            return [finding(
                title: "www leads somewhere else",
                detail: "\(www) sends visitors to \(other) and not to your site's main address, \(main). It may still be set up for an earlier site. Where you manage the domain, set \(www) to redirect to \(main).")]
        }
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
