import Foundation

/// One Check result — real-time availability + pricing, or the reason a candidate isn't
/// registrable. `registrationCost`/`renewalCost`/`currency` are `nil` when pricing wasn't returned — most
/// commonly (but not exclusively) when `registrable` is `false`; the live API can also omit
/// pricing for a registrable result, so callers must not assume the two always move together.
public struct RegistrarDomainCheck: Sendable, Equatable {
    public let name: String
    public let registrable: Bool
    /// Set when `registrable` is `false` — e.g. `domain_unavailable`,
    /// `extension_not_supported_via_api`, `extension_not_supported`,
    /// `extension_disallows_registration`.
    public let reason: String?
    /// The price of the first year.
    public let registrationCost: String?
    /// The price of each later year, which can differ from ``registrationCost`` (#2778).
    /// Cloudflare charges it for an automatic renewal, and it can change over time.
    public let renewalCost: String?
    public let currency: String?

    /// - Parameters:
    ///   - name: The domain name that was checked.
    ///   - registrable: Whether the domain can be registered now.
    ///   - reason: Why the domain can't be registered, or `nil` when it can.
    ///   - registrationCost: The price of the first year, or `nil` if Cloudflare gave none.
    ///   - renewalCost: The price of each later year, or `nil` if Cloudflare gave none.
    ///   - currency: The ISO 4217 code of both prices, or `nil` if Cloudflare gave none.
    public init(
        name: String, registrable: Bool, reason: String?,
        registrationCost: String?, renewalCost: String?, currency: String?
    ) {
        self.name = name
        self.registrable = registrable
        self.reason = reason
        self.registrationCost = registrationCost
        self.renewalCost = renewalCost
        self.currency = currency
    }
}

/// A domain that the Cloudflare account has registered (#2778).
public struct RegistrarRegistration: Sendable, Equatable {
    /// The registered domain, such as `example.com`. Never a subdomain.
    public let domain: String
    /// Cloudflare's status, such as `active`, `expired` or `redemption_period`.
    public let status: String
    /// Raw ISO 8601 date, or `nil` while a registration or a transfer is still pending.
    public let expiresAt: String?
    /// Whether Cloudflare renews the domain, and charges the account for it, before it expires.
    public let autoRenew: Bool

    /// - Parameters:
    ///   - domain: The registered domain.
    ///   - status: Cloudflare's registration status.
    ///   - expiresAt: The raw ISO 8601 expiration date, or `nil` if there is none yet.
    ///   - autoRenew: Whether automatic renewal is on.
    public init(domain: String, status: String, expiresAt: String?, autoRenew: Bool) {
        self.domain = domain
        self.status = status
        self.expiresAt = expiresAt
        self.autoRenew = autoRenew
    }
}

/// Read-only Cloudflare Registrar API seam (search, check, registration), deliberately separate from
/// `CloudflareReading` — see this plan's Global Constraints for why. The concrete
/// `HTTPCloudflareClient` conforms via an extension; tests provide a fake.
public protocol CloudflareRegistrarReading: Sendable {
    /// Candidate domain names for a keyword/phrase (cached server-side by Cloudflare). Availability
    /// and pricing come back with each candidate too, but are not authoritative — follow up with
    /// `checkDomainAvailability` for a real-time, registry-authoritative answer before registering.
    func searchDomains(query: String, apiToken: String) async throws -> [String]
    /// Real-time availability + pricing for up to 20 domain names in one call (the API's own cap).
    func checkDomainAvailability(domains: [String], apiToken: String) async throws -> [RegistrarDomainCheck]
    /// Reads one of the account's registered domains (#2778).
    ///
    /// - Parameters:
    ///   - domain: The domain name to read.
    ///   - apiToken: The Cloudflare credential.
    /// - Returns: The registration, or `nil` when the account has not registered `domain`.
    /// - Throws: ``CloudflareError``, or the transport's error, when Cloudflare gave no answer.
    func registration(domain: String, apiToken: String) async throws -> RegistrarRegistration?
}

/// The resolved outcome of a `registerDomain` or `setAutoRenew` call — the 201-vs-202-and-poll distinction is
/// already resolved by the time callers see this; no polling primitive is exposed above the
/// HTTP client.
public enum RegistrarRegistrationOutcome: Sendable, Equatable {
    case succeeded
    case failed(reason: String)
    case actionRequired
    case blocked
    case stillProcessing
}

/// Write-side Cloudflare Registrar API seam (register, renewal), deliberately separate from
/// `CloudflareWriting` — see this plan's Global Constraints for why.
public protocol CloudflareRegistrarWriting: Sendable {
    /// Registers `name` for one year against the token's account, so that the charge is
    /// ``RegistrarDomainCheck/registrationCost``. An extension that needs a longer term is refused. Cloudflare completes most registrations
    /// synchronously within ~10s; slower ones are polled internally for up to ~15s before
    /// resolving to `.stillProcessing` — this call always returns a single resolved outcome.
    ///
    /// - Parameters:
    ///   - name: The domain to buy.
    ///   - autoRenew: Whether Cloudflare renews the domain by itself. `true` permits Cloudflare to
    ///     charge the account's default payment method up to 30 days before each expiration, so it
    ///     must be the owner's choice, made with the price in view (#2778).
    ///   - apiToken: The Cloudflare credential.
    /// - Returns: What became of the registration.
    /// - Throws: ``CloudflareRequestNotSent`` when nothing was sent, ``CloudflareWriteUnconfirmed``
    ///   when Cloudflare accepted the request and its answer is missing, or ``CloudflareError``.
    func registerDomain(name: String, autoRenew: Bool, apiToken: String) async throws -> RegistrarRegistrationOutcome
    /// Turns automatic renewal on or off for a domain that the account has registered (#2778).
    /// A slow change is polled the same way as a registration.
    ///
    /// - Parameters:
    ///   - domain: The registered domain, from ``RegistrarRegistration/domain``.
    ///   - enabled: The new setting. `true` permits the same charge as `registerDomain`'s
    ///     `autoRenew`.
    ///   - apiToken: The Cloudflare credential.
    /// - Returns: What became of the change.
    /// - Throws: The same errors as `registerDomain`.
    func setAutoRenew(domain: String, enabled: Bool, apiToken: String) async throws -> RegistrarRegistrationOutcome
}
