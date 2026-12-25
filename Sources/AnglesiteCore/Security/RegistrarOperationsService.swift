import Foundation

/// Errors surfaced by `RegistrarOperationsService`. Mirrors `DomainOperationError`'s shape
/// (minus `.zoneNotFound`, not meaningful for account-scoped Registrar calls).
public enum RegistrarOperationError: Error, Equatable, Sendable {
    /// No Cloudflare API token was available from the token provider — the operation never
    /// reached the network.
    case noToken
    /// A Cloudflare API failure that changed nothing, wrapping the underlying ``CloudflareError``.
    case cloudflare(CloudflareError)
    /// The connection failed before the request reached Cloudflare, so nothing was bought
    /// (#2454 review). `detail` is for Show Details.
    case connection(detail: String)
    /// A registration or a renewal change was sent and no clear answer came back, so it may have gone through
    /// (#2454 review). `detail` is for Show Details.
    case writeUnconfirmed(detail: String)

    init(_ failure: CloudflareFailureKind) {
        switch failure {
        case .cloudflare(let error): self = .cloudflare(error)
        case .connection(let detail): self = .connection(detail: detail)
        case .writeUnconfirmed(let detail): self = .writeUnconfirmed(detail: detail)
        }
    }
}

/// Domain search/check/register/renewal operations, centralizing token lookup so `BuyDomainModel`
/// and `ConnectDomainModel` don't do their own — mirrors `DomainOperationsService`'s role for DNS operations.
public protocol RegistrarOperationsService: Sendable {
    func searchDomains(query: String) async -> Result<[String], RegistrarOperationError>
    func checkDomainAvailability(domains: [String]) async -> Result<[RegistrarDomainCheck], RegistrarOperationError>
    /// Buys `name` for one year. `autoRenew` is the owner's answer to whether Cloudflare renews the domain, and
    /// charges for it, each year (#2778). There is no default, so no caller can leave it out.
    func registerDomain(name: String, autoRenew: Bool) async -> Result<RegistrarRegistrationOutcome, RegistrarOperationError>
    /// Finds the account's registration that `hostname` belongs to: `hostname` itself, or for a
    /// subdomain such as `www.example.com` the domain above it (#2778).
    ///
    /// - Parameter hostname: The site's address.
    /// - Returns: The registration, or `nil` when the account has registered no such domain, for
    ///   example because the owner bought it from another company.
    func registration(forHostname hostname: String) async -> Result<RegistrarRegistration?, RegistrarOperationError>
    /// Turns automatic renewal on or off for `domain`, which must be the
    /// ``RegistrarRegistration/domain`` of a registration in the account (#2778).
    func setAutoRenew(domain: String, enabled: Bool) async -> Result<RegistrarRegistrationOutcome, RegistrarOperationError>
}

/// The production ``RegistrarOperationsService``, backed by the Cloudflare HTTP client. Every
/// operation re-runs token lookup rather than caching it — mirrors `DomainOperations`'s reasoning.
public struct RegistrarOperations: RegistrarOperationsService {
    private let reader: any CloudflareRegistrarReading
    private let writer: any CloudflareRegistrarWriting
    private let tokenProvider: @Sendable () async -> String?

    public init(
        reader: any CloudflareRegistrarReading = HTTPCloudflareClient(),
        writer: any CloudflareRegistrarWriting = HTTPCloudflareClient(),
        tokenProvider: (@Sendable () async -> String?)? = nil
    ) {
        self.reader = reader
        self.writer = writer
        // #1990: see scripts/check-async-closure-default-args.sh — no function/value defaults on
        // async closure parameters; resolve the optional here instead.
        self.tokenProvider = tokenProvider ?? DomainOperations.defaultTokenProvider
    }

    public func searchDomains(query: String) async -> Result<[String], RegistrarOperationError> {
        guard let token = await tokenProvider() else { return .failure(.noToken) }
        do {
            return .success(try await reader.searchDomains(query: query, apiToken: token))
        } catch {
            return .failure(RegistrarOperationError(CloudflareFailureKind.classify(error, isWrite: false)))
        }
    }

    public func checkDomainAvailability(domains: [String]) async -> Result<[RegistrarDomainCheck], RegistrarOperationError> {
        guard let token = await tokenProvider() else { return .failure(.noToken) }
        do {
            return .success(try await reader.checkDomainAvailability(domains: domains, apiToken: token))
        } catch {
            return .failure(RegistrarOperationError(CloudflareFailureKind.classify(error, isWrite: false)))
        }
    }

    public func registerDomain(
        name: String, autoRenew: Bool
    ) async -> Result<RegistrarRegistrationOutcome, RegistrarOperationError> {
        guard let token = await tokenProvider() else { return .failure(.noToken) }
        do {
            return .success(try await writer.registerDomain(name: name, autoRenew: autoRenew, apiToken: token))
        } catch {
            return .failure(RegistrarOperationError(CloudflareFailureKind.classify(error, isWrite: true)))
        }
    }

    public func registration(
        forHostname hostname: String
    ) async -> Result<RegistrarRegistration?, RegistrarOperationError> {
        guard let token = await tokenProvider() else { return .failure(.noToken) }
        do {
            for domain in Self.registrableCandidates(for: hostname) {
                if let found = try await reader.registration(domain: domain, apiToken: token) {
                    return .success(found)
                }
            }
            return .success(nil)
        } catch {
            return .failure(RegistrarOperationError(CloudflareFailureKind.classify(error, isWrite: false)))
        }
    }

    public func setAutoRenew(
        domain: String, enabled: Bool
    ) async -> Result<RegistrarRegistrationOutcome, RegistrarOperationError> {
        guard let token = await tokenProvider() else { return .failure(.noToken) }
        do {
            return .success(try await writer.setAutoRenew(domain: domain, enabled: enabled, apiToken: token))
        } catch {
            return .failure(RegistrarOperationError(CloudflareFailureKind.classify(error, isWrite: true)))
        }
    }

    /// `hostname` and each domain above it that still has a dot, longest first:
    /// `shop.example.com` gives `shop.example.com`, `example.com`. Cloudflare has no list of public
    /// suffixes to ask, so a name like `co.uk` can be in the result; the account never owns it.
    static func registrableCandidates(for hostname: String) -> [String] {
        let labels = hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .split(separator: ".")
        guard labels.count >= 2 else { return [] }
        return (0...(labels.count - 2)).map { labels[$0...].joined(separator: ".") }
    }
}
