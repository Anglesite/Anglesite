import Foundation

/// Checks that the site's main address leads to the place the site is published, and not to
/// another host (#1994). Companion to ``DomainResolutionAudit``, which only sees that the address
/// leads somewhere, and to ``MainAddressAudit``, which follows its redirects.
///
/// A site behind Cloudflare answers with one of Cloudflare's own addresses, and so does every
/// other site there. So a DNS answer can show that an address is wrong, but never that it is
/// right. This check asks Cloudflare which Worker answers at the address, and uses the public DNS
/// answer only to find a domain whose nameservers have left Cloudflare.
///
/// It reports only what it is sure of. An answer that can't be had, or that a working site could
/// give too, is no finding.
public enum SiteHostAudit {
    /// What the check reads, so that tests can answer in place of the network.
    public struct Sources: Sendable {
        let reader: any CloudflareReading
        let writer: any CloudflareWriting
        let publicDNS: any PublicDNSLooking
        let landingProbe: any LandingAddressProbing
        let headersProbe: any ServedHeadersProbing

        /// - Parameters:
        ///   - reader: Lists the account's Workers and the zone's Workers routes.
        ///   - writer: Finds the Worker an address is attached to. Nothing is written.
        ///   - publicDNS: The DNS answers that visitors get.
        ///   - landingProbe: Follows an address to the one it ends on.
        ///   - headersProbe: Reads the headers of the page that answers.
        public init(
            reader: any CloudflareReading, writer: any CloudflareWriting, publicDNS: any PublicDNSLooking,
            landingProbe: any LandingAddressProbing, headersProbe: any ServedHeadersProbing
        ) {
            self.reader = reader
            self.writer = writer
            self.publicDNS = publicDNS
            self.landingProbe = landingProbe
            self.headersProbe = headersProbe
        }
    }

    /// An address of the site at which another host answers.
    public struct WrongHost: Sendable, Equatable {
        /// The site's main address: the declared domain or its `www.` form.
        public let host: String
        /// What to tell the owner.
        public let finding: DomainConfigAudit.Finding
    }

    /// Asks where the site's main address leads and grades the answer.
    ///
    /// Returns `nil` also for a site on Cloudflare whose domain isn't attached to it yet, because that
    /// address can still be another website, and for a site not yet published on GitHub Pages.
    ///
    /// - Parameters:
    ///   - declared: The site's `anglesite.json`.
    ///   - domain: The declared domain, which is also its Cloudflare zone's name.
    ///   - zoneID: The zone's id. The zone is active.
    ///   - records: The zone's DNS records.
    ///   - sourceDirectory: The site's `Source/` directory, for its Worker's name and its address.
    ///   - apiToken: The Cloudflare token.
    ///   - sources: What to ask.
    /// - Returns: `nil` unless another host answers. If one does, what other checks read from the
    ///   live page says nothing about this site.
    public static func wrongHost(
        declared: DomainConfig, domain: String, zoneID: String, records: [DNSRecord],
        sourceDirectory: URL, apiToken: String, sources: Sources
    ) async -> WrongHost? {
        let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory)) ?? ""
        let check = Check(
            domain: domain.lowercased(), host: MainAddressAudit.mainAddress(domain: domain, config: config),
            zoneID: zoneID, records: records, apiToken: apiToken, sources: sources)
        do {
            let finding: DomainConfigAudit.Finding?
            switch DeployTargetKind(identifier: declared.deployTarget) {
            case .cloudflare:
                guard SiteAddress.confirmedDomain(in: config)?.lowercased() == check.domain,
                      let worker = SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: config), !worker.isEmpty
                else { return nil }
                finding = try await check.cloudflare(worker: worker)
            case .githubPages:
                guard let owner = declared.githubPages?.owner, !owner.isEmpty else { return nil }
                finding = try await check.gitHubPages(owner: owner)
            }
            return finding.map { WrongHost(host: check.host, finding: $0) }
        } catch {
            await LogCenter.shared.append(
                source: "domain-check", stream: .stderr, text: "couldn't check where \(check.host) leads: \(error)")
            return nil
        }
    }

    /// One run of the check. A thrown error is "don't know".
    private struct Check {
        let domain: String
        /// The site's main address: `domain` or its `www.` form.
        let host: String
        let zoneID: String
        let records: [DNSRecord]
        let apiToken: String
        let sources: Sources

        private var otherHost: String { host == domain ? "www.\(domain)" : domain }

        // MARK: Cloudflare

        /// An address leads to a Worker in two ways only: a custom domain, or a route of its zone.
        func cloudflare(worker: String) async throws -> DomainConfigAudit.Finding? {
            let attached = try await sources.writer.workerAttached(to: host, apiToken: apiToken)
            if attached == worker { return await movedNameservers(expected: HostAddress.cloudflare) }

            guard let routes = try await sources.reader.workerRoutes(zoneID: zoneID, apiToken: apiToken) else { return nil }
            let records = hostRecords
            // A route runs only for an address that Cloudflare answers for. With a record that is
            // "DNS only", visitors go straight to what the record names.
            let routesRun = attached != nil || records.contains(where: \.proxied)
            if routesRun, routes.contains(where: { $0.script == worker && $0.matches(host: host) }) {
                return await movedNameservers(expected: HostAddress.cloudflare)
            }
            // The token can see more than one account, and only the first is asked. An account
            // without this site's Worker knows nothing about where the Worker answers.
            guard try await sources.reader.workerScriptNames(apiToken: apiToken).contains(worker) else { return nil }

            if let others = OtherWorkers(routed: routesRun ? routedWorker(in: routes) : nil, attached: attached) {
                // A custom domain's record goes with it, but a route's stays.
                let removeRecord = attached == nil ? removeOwnRecord : ""
                return SiteHostAudit.finding(
                    title: "\(host) leads to another site",
                    detail: "Your site was published at \(host), but that address is now connected to another site on your Cloudflare account (\(others.first)), so visitors see that one. To change it back, remove \(host) from \(others.quoted) in your Cloudflare dashboard, then \(removeRecord)\(connect(to: worker)).")
            }
            // With no record at all the address leads nowhere, which `DomainResolutionAudit` reports.
            guard !records.isEmpty, try await !leadsOn(worker: worker) else { return nil }
            let target = records.map(\.content).first { !HostAddress.isAddress($0, in: HostAddress.placeholder) }
            if !routesRun, routedWorker(in: routes) == worker {
                let visitors = target.map { "visitors go to \($0) and don't see" } ?? "visitors don't see"
                return SiteHostAudit.finding(
                    title: "\(host) isn't connected to your site",
                    detail: "Your site was published at \(host), but the DNS record for that address is set to “DNS only”, so \(visitors) your site there. To change it back, open the DNS record for \(host) in your Cloudflare dashboard and turn on its proxy.")
            }
            let leads = target.map { " It leads to \($0) instead, so visitors" } ?? " Visitors"
            return SiteHostAudit.finding(
                title: "\(host) isn't connected to your site",
                detail: "Your site was published at \(host), but Cloudflare no longer connects that address to it.\(leads) don't see your site there. To change it back in your Cloudflare dashboard, \(removeOwnRecord)\(connect(to: worker)).")
        }

        /// The Workers that have the address in place of the site's. A route runs before a custom
        /// domain, so with both the route's Worker is the one that visitors see.
        private struct OtherWorkers {
            let first: String
            let quoted: String

            init?(routed: String?, attached: String?) {
                guard let first = routed ?? attached else { return nil }
                self.first = first
                let second = attached.flatMap { $0 == first ? nil : $0 }
                quoted = "“\(first)”" + (second.map { " and “\($0)”" } ?? "")
            }
        }

        /// The step before ``connect(to:)``: Cloudflare can refuse a custom domain at a name that has
        /// a record of its own. A `*` record isn't in the way, and other addresses can need it.
        private var removeOwnRecord: String {
            addressRecords(of: host).isEmpty ? "" : "remove the DNS record for \(host), and "
        }

        private func connect(to worker: String) -> String {
            "open “\(worker)” under Workers & Pages, choose Settings ▸ Domains & Routes, and add \(host) as a custom domain"
        }

        /// The Worker whose route answers the home page. The most specific route decides, and it
        /// can say that no Worker does.
        private func routedWorker(in routes: [WorkerRoute]) -> String? {
            routes.filter { $0.matchesHomePage(of: host) }.max { $0.pattern.count < $1.pattern.count }?.script
        }

        /// Whether the address sends visitors on, which ``MainAddressAudit`` reports. When its page
        /// gives no answer, the site being attached to the other address is enough: that is how an
        /// owner makes the other one the main address in the Cloudflare dashboard.
        private func leadsOn(worker: String) async throws -> Bool {
            if let landed = await sources.landingProbe.landingHost(from: host) { return landed.lowercased() != WebAddress.asciiHost(host) }
            return try await sources.writer.workerAttached(to: otherHost, apiToken: apiToken) == worker
        }

        // MARK: GitHub Pages

        /// GitHub answers at the same few addresses for every site, and picks the site by the
        /// domain it was asked for. So a record that leads to GitHub is right, whatever name it has.
        func gitHubPages(owner: String) async throws -> DomainConfigAudit.Finding? {
            let records = hostRecords
            guard let first = records.first else { return nil }
            switch await leadsToGitHub(records) {
            case nil: return nil
            case true?: return await movedNameservers(expected: HostAddress.cloudflare + HostAddress.gitHubPages)
            case false?: break
            }
            let pages = "\(owner).github.io"
            if records.contains(where: \.proxied) {
                let routes = try await sources.reader.workerRoutes(zoneID: zoneID, apiToken: apiToken)
                if let attached = try await sources.writer.workerAttached(to: host, apiToken: apiToken),
                   let others = OtherWorkers(routed: routes.flatMap { routedWorker(in: $0) }, attached: attached) {
                    return SiteHostAudit.finding(
                        title: "\(host) leads to another site",
                        detail: "Your site is published on GitHub Pages, but \(host) is connected to another site on your Cloudflare account (\(others.first)), so visitors see that one. To change it, remove \(host) from \(others.quoted) in your Cloudflare dashboard, then point \(host) to \(pages).")
                }
                // Cloudflare answers for the record, so a Worker or a rule can decide where it leads.
                guard let routes, routedWorker(in: routes) == nil,
                      !records.contains(where: { HostAddress.isAddress($0.content, in: HostAddress.placeholder) })
                else { return nil }
            }
            if let landed = await sources.landingProbe.landingHost(from: host), landed.lowercased() != WebAddress.asciiHost(host) { return nil }
            // Another service can stand between visitors and GitHub, whose own header still shows.
            if let headers = await sources.headersProbe.fetchHeaders(domain: host),
               headers.keys.contains(where: { $0.lowercased() == "x-github-request-id" }) { return nil }
            return SiteHostAudit.finding(
                title: "\(host) doesn't lead to your site",
                detail: "Your site is published on GitHub Pages, but \(host) leads to \(first.content), so visitors don't see your site there. To use this address, enter it as the custom domain in the Pages settings of your site's GitHub repository, then point \(host) to \(pages) where you manage the domain.")
        }

        /// Whether `records` lead to GitHub Pages, with aliases followed. `nil` for "don't know".
        private func leadsToGitHub(_ records: [DNSRecord]) async -> Bool? {
            var records = records
            // An alias to another name in the zone, such as `www` to the bare domain. The limit
            // stops two that name each other.
            for _ in 0..<8 {
                guard let alias = records.first(where: { $0.type.uppercased() == "CNAME" }) else {
                    return isGitHub(records.map(\.content))
                }
                let target = HostAddress.normalizedName(alias.content)
                if target.hasSuffix(".github.io") { return true }
                records = addressRecords(of: target)
                if records.isEmpty {
                    guard let addresses = await sources.publicDNS.addresses(of: target), !addresses.isEmpty else { return nil }
                    return isGitHub(addresses)
                }
            }
            return nil
        }

        /// `nil` for an address of Cloudflare, which can pass visitors on to GitHub.
        private func isGitHub(_ addresses: [String]) -> Bool? {
            if addresses.contains(where: { HostAddress.isAddress($0, in: HostAddress.gitHubPages) }) { return true }
            return addresses.contains { HostAddress.isAddress($0, in: HostAddress.cloudflare) } ? nil : false
        }

        // MARK: DNS

        /// The records that decide where the main address leads: its own, else the zone's `*` ones.
        private var hostRecords: [DNSRecord] {
            let own = addressRecords(of: host)
            return own.isEmpty && host != domain ? addressRecords(of: "*.\(domain)") : own
        }

        private func addressRecords(of name: String) -> [DNSRecord] {
            records.filter {
                ["A", "AAAA", "CNAME"].contains($0.type.uppercased()) && HostAddress.normalizedName($0.name) == name
            }
        }

        /// Cloudflare's own settings are right, but they count only while the domain's nameservers
        /// are Cloudflare's. Cloudflare can take days to notice that they aren't.
        ///
        /// Two answers must agree. Nameservers alone can carry a company's own name and still be
        /// Cloudflare's, and an address alone can be one that `expected` doesn't list yet.
        private func movedNameservers(expected: [HostAddress.Range]) async -> DomainConfigAudit.Finding? {
            async let addressAnswer = sources.publicDNS.addresses(of: host)
            async let nameserverAnswer = sources.publicDNS.nameservers(of: domain)
            guard let addresses = await addressAnswer, let nameservers = await nameserverAnswer,
                  let address = addresses.first, let nameserver = nameservers.min(),
                  !addresses.contains(where: { HostAddress.isAddress($0, in: expected) }),
                  !nameservers.contains(where: { $0.hasSuffix(".cloudflare.com") })
            else { return nil }
            return SiteHostAudit.finding(
                title: "\(host) leads to another host",
                detail: "\(domain) no longer uses Cloudflare's nameservers, so visitors to \(host) go to \(address) and don't see your site. It uses \(nameserver) now. Where you registered the domain, set its nameservers to the ones that your Cloudflare dashboard shows for it. If you did that already, the change can take a day or two to reach everyone.")
        }
    }

    private static func finding(title: String, detail: String) -> DomainConfigAudit.Finding {
        .init(category: .dns, title: title, detail: detail, remediation: .informational)
    }
}
