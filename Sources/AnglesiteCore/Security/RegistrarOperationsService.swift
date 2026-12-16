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
    /// A registration was sent and no clear answer came back, so it may have gone through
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

/// Domain search/check/register operations, centralizing token lookup so `BuyDomainModel`
/// doesn't do its own — mirrors `DomainOperationsService`'s role for DNS operations.
public protocol RegistrarOperationsService: Sendable {
    func searchDomains(query: String) async -> Result<[String], RegistrarOperationError>
    func checkDomainAvailability(domains: [String]) async -> Result<[RegistrarDomainCheck], RegistrarOperationError>
    func registerDomain(name: String) async -> Result<RegistrarRegistrationOutcome, RegistrarOperationError>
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

    public func registerDomain(name: String) async -> Result<RegistrarRegistrationOutcome, RegistrarOperationError> {
        guard let token = await tokenProvider() else { return .failure(.noToken) }
        do {
            return .success(try await writer.registerDomain(name: name, apiToken: token))
        } catch {
            return .failure(RegistrarOperationError(CloudflareFailureKind.classify(error, isWrite: true)))
        }
    }
}
