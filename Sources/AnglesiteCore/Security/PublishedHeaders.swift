import Foundation

/// The `_headers` file of the site's last Cloudflare publish, kept in `Config/`, and the domain
/// check's comparison of it with what the live site serves (#2007, #2601).
///
/// The build's `dist/` exists only in the site's container, so the check can't read it from the
/// Mac. `CloudflareDeployTarget` saves the file at each publish instead. That also means the live
/// site is compared with what was published, not with a later build, and the check works while the
/// container is stopped.
public enum PublishedHeaders {
    /// The copy's filename inside the package's `Config/` directory.
    public static let filename = "last-published-headers.txt"

    /// The saved file's contents, or `nil` when there is none.
    public static func load(from configDirectory: URL) -> String? {
        try? String(contentsOf: configDirectory.appendingPathComponent(filename), encoding: .utf8)
    }

    /// Records what the version that is now live declares. `nil` (it couldn't be read, or an
    /// earlier version was put back) removes the previous copy, so the live site is never
    /// compared with headers from another version.
    public static func record(_ contents: String?, in configDirectory: URL) throws {
        let url = configDirectory.appendingPathComponent(filename)
        if let contents {
            try contents.write(to: url, atomically: true, encoding: .utf8)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Compares the live site's headers with the last publish's.
    ///
    /// Returns nothing for a site this doesn't apply to: one on GitHub Pages, which serves no
    /// custom headers; one whose pages a Worker renders, because Cloudflare applies `_headers` to
    /// static files only; one that was never published; and one whose `domain` isn't attached to
    /// it yet, because that address can still be another website. Returns nothing either when the live
    /// site gives no usable answer (#2007). A published site with no saved copy gets one finding
    /// that says the check didn't run, so an empty result always means that it did or that it
    /// doesn't apply.
    public static func findings(
        deployTarget: String?, domain: String, sourceDirectory: URL, configDirectory: URL,
        probe: any ServedHeadersProbing
    ) async -> [DomainConfigAudit.Finding] {
        guard DeployTargetKind(identifier: deployTarget) != .githubPages,
              !SiteEditingSurfaces.forSourceDirectory(sourceDirectory).serverRenderedDeploy
        else { return [] }
        let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory)) ?? ""
        guard SiteAddress.confirmedDomain(in: config)?.lowercased() == domain.lowercased() else { return [] }
        guard let contents = load(from: configDirectory) else {
            return await CloudflareDeployTarget.hasDeployedBefore(configDirectory: configDirectory)
                ? [notChecked] : []
        }
        guard let expected = HeadersFileParser.headers(forPath: "/*", in: contents), !expected.isEmpty,
              let served = await probe.fetchHeaders(domain: domain)
        else { return [] }
        return ServedHeadersAudit.evaluate(expected: expected, served: served)
    }

    static let notChecked = DomainConfigAudit.Finding(
        category: .edge,
        title: "Security headers weren't checked",
        detail: "Anglesite has no record of the security headers in the version that is live now. "
            + "It makes one each time you publish. Check again after your next publish.",
        remediation: .informational)
}
