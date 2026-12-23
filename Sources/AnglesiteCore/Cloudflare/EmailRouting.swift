import Foundation

/// Whether Cloudflare Email Routing receives mail for a zone.
public struct EmailRoutingState: Sendable, Equatable {
    public let isEnabled: Bool
    public init(isEnabled: Bool) { self.isEnabled = isEnabled }
}

/// A mailbox that Email Routing can forward to. Cloudflare rejects a rule whose destination
/// isn't verified yet.
public struct EmailDestination: Sendable, Equatable {
    public let email: String
    public let isVerified: Bool
    public init(email: String, isVerified: Bool) {
        self.email = email
        self.isVerified = isVerified
    }
}

/// One Email Routing rule for one address at the zone's domain.
public struct EmailRoutingRule: Sendable, Equatable {
    /// The address the rule matches, or `nil` for a rule that matches something else.
    public let address: String?
    /// The mailboxes it forwards to; empty when it drops the mail or gives it to a Worker.
    public let destinations: [String]
    public let isEnabled: Bool
    public init(address: String?, destinations: [String], isEnabled: Bool) {
        self.address = address
        self.destinations = destinations
        self.isEnabled = isEnabled
    }
}

/// Errors only Email Routing returns.
public enum EmailRoutingError: Error, Equatable, Sendable {
    /// Cloudflare code 2008: the domain still has another service's mail servers, so Cloudflare
    /// won't turn Email Routing on.
    case otherMailServers
}

/// The Email Routing calls that ``EmailForwardingSetup`` makes. Conformed by
/// `HTTPCloudflareClient` in production and by a fake in tests.
public protocol EmailRoutingProviding: Sendable {
    func emailRoutingState(zoneID: String, apiToken: String) async throws -> EmailRoutingState
    /// Turns Email Routing on. Cloudflare adds its mail servers and locks them. Throws
    /// ``EmailRoutingError/otherMailServers`` when another service's mail servers are there.
    func enableEmailRouting(zoneID: String, apiToken: String) async throws
    func emailRoutingRules(zoneID: String, apiToken: String) async throws -> [EmailRoutingRule]
    func addEmailForwardingRule(zoneID: String, address: String, destination: String, apiToken: String) async throws
    /// The mailboxes of the account that owns the zone.
    func emailDestinations(zoneID: String, apiToken: String) async throws -> [EmailDestination]
    /// Adds a mailbox. Cloudflare then emails it a link that its owner has to open.
    func addEmailDestination(_ email: String, zoneID: String, apiToken: String) async throws -> EmailDestination
}
