import Foundation

/// Orchestrates provisioning a Cloudflare AI Search instance for a site: a policy preflight
/// (pure, callable before any network I/O), then provisioning plus a Bot Fight Mode check.
/// Deliberately standalone rather than routed through `HardenPlanner`/`HardenExecutor` — see
/// this plan's Global Constraints.
public struct AISearchExecutor: Sendable {
    public struct ProvisionedResult: Sendable, Equatable {
        public let instance: AISearchInstance
        /// User-facing warning when Bot Fight Mode is on, or couldn't be checked, and so may stop
        /// the AI Search crawler. `nil` when Bot Fight Mode is off.
        public let crawlerWarning: String?
        /// Whether Search for Agents (`/.well-known/search`) was turned on and linked to this
        /// AI Search instance (#2780).
        public let searchForAgentsEnabled: Bool
        /// User-facing warning when Search for Agents was requested but could not be fully
        /// enabled. `nil` when not requested or when it succeeded.
        public let searchForAgentsWarning: String?
        public let dashboardURL: URL

        public init(
            instance: AISearchInstance,
            crawlerWarning: String?,
            searchForAgentsEnabled: Bool = false,
            searchForAgentsWarning: String? = nil,
            dashboardURL: URL
        ) {
            self.instance = instance
            self.crawlerWarning = crawlerWarning
            self.searchForAgentsEnabled = searchForAgentsEnabled
            self.searchForAgentsWarning = searchForAgentsWarning
            self.dashboardURL = dashboardURL
        }
    }

    private let reader: any CloudflareReading
    private let provisioner: any AISearchProvisioning

    public init(reader: any CloudflareReading, provisioner: any AISearchProvisioning) {
        self.reader = reader
        self.provisioner = provisioner
    }

    /// `nil` when the site's AI usage policy doesn't object; a user-facing explanation otherwise.
    public static func policyBlockReason(for policy: LicensingPolicy) -> String? {
        guard policy.usage.aiInput == .no else { return nil }
        return "This site's AI usage policy currently says no to AI input. Update it in Content Licensing settings before enabling AI Search."
    }

    public func provision(
        zoneID: String, domain: String, apiToken: String, enableSearchForAgents: Bool = false
    ) async throws -> ProvisionedResult {
        let namespace = Self.namespaceID(for: domain)
        let normalizedDomain = domain.lowercased()
        // Fetch-or-create semantics (#1478): `namespace` is derived deterministically from
        // `domain`, so an "already exists" error usually means an earlier run of this wizard
        // (complete or interrupted before this point) already created exactly the instance we're
        // asking for — re-running is the natural response to any failed/interrupted attempt, and
        // it should succeed rather than fail on a duplicate-id error. But `namespaceID(for:)`'s
        // dot-to-dash normalization isn't injective ("a.b.com" and "a-b.com" collide), so an
        // "already exists" doesn't *guarantee* the existing instance is this domain's — fetch it
        // and compare `source` before trusting that (review finding on #1504). A mismatch means a
        // genuine id collision with a different site, which must fail loudly rather than silently
        // "succeed" against someone else's instance. Any other creation error propagates as-is:
        // nothing has been provisioned yet, so there's no partial state to degrade gracefully from.
        let instance: AISearchInstance
        do {
            instance = try await provisioner.createAISearchInstance(domain: domain, instanceID: namespace, apiToken: apiToken)
        } catch AISearchProvisionError.instanceAlreadyExists {
            let existingSource = try await provisioner.aiSearchInstanceSource(instanceID: namespace, apiToken: apiToken)
            guard existingSource.lowercased() == normalizedDomain else {
                throw AISearchProvisionError.instanceIDCollision
            }
            instance = AISearchInstance(id: namespace, name: namespace)
        }

        // From here on, the AI Search instance already exists, so optional post-create steps
        // degrade to warnings on an otherwise-successful result instead of throwing.
        var searchForAgentsEnabled = false
        var searchForAgentsWarning: String?
        if enableSearchForAgents {
            do {
                try await provisioner.setSearchForAgents(zoneID: zoneID, enabled: true, apiToken: apiToken)
                do {
                    try await provisioner.linkSearchForAgents(
                        instanceID: instance.id, zoneID: zoneID,
                        zoneName: normalizedDomain, hostname: normalizedDomain, apiToken: apiToken)
                    searchForAgentsEnabled = true
                } catch {
                    searchForAgentsWarning = "AI Search is set up and search for AI assistants is on for your domain, but Anglesite couldn't connect it to this instance. Set up AI Search again to retry, or connect it in the Cloudflare dashboard."
                }
            } catch {
                searchForAgentsWarning = "AI Search is set up, but Anglesite couldn't turn on search for AI assistants. Set up AI Search again to retry, or turn on Search for Agents in the Cloudflare dashboard."
            }
        }

        // Bot Fight Mode can't make an exception for the crawler: it runs outside Cloudflare's
        // rules engine, so a WAF skip rule has no effect on it
        // (https://developers.cloudflare.com/bots/get-started/bot-fight-mode/#limitations). Turning
        // it off is the owner's call, so say what it may do and where to change it.
        let botFightMode = (try? await reader.zoneState(zoneID: zoneID, domain: domain, apiToken: apiToken))?.botFightMode
        let crawlerWarning: String? = switch botFightMode {
        case false?:
            nil
        case true?:
            "Bot Fight Mode is on, and it may stop AI Search from reading your site. Cloudflare can't make an exception for AI Search. If your pages don't show up in AI Search, turn off Bot Fight Mode in the Cloudflare dashboard, under Security ▸ Settings."
        case nil:
            "Anglesite couldn't check Bot Fight Mode. If it is on, it may stop AI Search from reading your site. You can check it in the Cloudflare dashboard, under Security ▸ Settings."
        }

        // Best-effort deep link — Cloudflare's dashboard URL scheme for an AI Search instance's
        // Settings page; re-verify at implementation time since this is a preview product.
        let dashboardURL = URL(string: "https://dash.cloudflare.com/?to=/:account/ai-search/\(namespace)/settings")!
        return ProvisionedResult(
            instance: instance, crawlerWarning: crawlerWarning,
            searchForAgentsEnabled: searchForAgentsEnabled,
            searchForAgentsWarning: searchForAgentsWarning,
            dashboardURL: dashboardURL)
    }

    /// The AI Search instance id Anglesite derives from `domain`. Public so the app can name it
    /// in Show Details when the id is taken by another site (#2292).
    public static func namespaceID(for domain: String) -> String {
        domain.lowercased().replacingOccurrences(of: ".", with: "-")
    }
}
