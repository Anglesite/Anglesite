import Foundation
import Testing
@testable import AnglesiteCore

struct RegistrarOperationsServiceTests {
    private func service(
        reader: FakeRegistrarReader = FakeRegistrarReader(),
        writer: FakeRegistrarWriter = FakeRegistrarWriter(),
        token: String? = "tok"
    ) -> RegistrarOperations {
        RegistrarOperations(reader: reader, writer: writer, tokenProvider: { token })
    }

    @Test("searchDomains resolves the reader's names")
    func searchSucceeds() async {
        let reader = FakeRegistrarReader(searchNames: ["example.dev"])
        let result = await service(reader: reader).searchDomains(query: "example")
        guard case .success(let names) = result else { Issue.record("expected success"); return }
        #expect(names == ["example.dev"])
        #expect(reader.searchedQuery == "example")
    }

    @Test("searchDomains fails with .noToken when no token is available")
    func searchNoToken() async {
        let result = await service(token: nil).searchDomains(query: "example")
        guard case .failure(.noToken) = result else { Issue.record("expected .noToken"); return }
    }

    @Test("searchDomains surfaces a CloudflareError as .cloudflare")
    func searchCloudflareError() async {
        let reader = FakeRegistrarReader(searchError: .unauthorized)
        let result = await service(reader: reader).searchDomains(query: "example")
        guard case .failure(.cloudflare(.unauthorized)) = result else { Issue.record("expected .cloudflare(.unauthorized)"); return }
    }

    @Test("checkDomainAvailability resolves the reader's results")
    func checkSucceeds() async {
        let reader = FakeRegistrarReader(checkResults: [
            RegistrarDomainCheck(name: "example.dev", registrable: true, reason: nil, registrationCost: "10.11", renewalCost: "10.11", currency: "USD"),
        ])
        let result = await service(reader: reader).checkDomainAvailability(domains: ["example.dev"])
        guard case .success(let checks) = result else { Issue.record("expected success"); return }
        #expect(checks.count == 1)
        #expect(reader.checkedDomains == ["example.dev"])
    }

    @Test("registerDomain resolves the writer's outcome")
    func registerSucceeds() async {
        let writer = FakeRegistrarWriter(registerOutcome: .succeeded)
        let result = await service(writer: writer).registerDomain(name: "example.dev", autoRenew: true)
        guard case .success(.succeeded) = result else { Issue.record("expected success(.succeeded)"); return }
        #expect(writer.registeredName == "example.dev")
        #expect(writer.registeredAutoRenew == true)
    }

    @Test("registerDomain fails with .noToken when no token is available")
    func registerNoToken() async {
        let result = await service(token: nil).registerDomain(name: "example.dev", autoRenew: true)
        guard case .failure(.noToken) = result else { Issue.record("expected .noToken"); return }
    }

    // MARK: Automatic renewal (#2778)

    @Test("registration finds the domain above a subdomain")
    func registrationForSubdomain() async {
        let owned = RegistrarRegistration(domain: "example.com", status: "active", expiresAt: nil, autoRenew: false)
        let reader = FakeRegistrarReader(registrations: ["example.com": owned])
        let result = await service(reader: reader).registration(forHostname: " WWW.Example.com ")
        #expect(result == .success(owned))
        #expect(reader.readDomains == ["www.example.com", "example.com"])
    }

    @Test("registration is nil when the account owns no such domain")
    func registrationNotOwned() async {
        #expect(await service().registration(forHostname: "example.com") == .success(nil))
        #expect(await service().registration(forHostname: "localhost") == .success(nil))
    }

    @Test("registrableCandidates stops before the last label")
    func candidates() {
        #expect(RegistrarOperations.registrableCandidates(for: "a.example.co.uk") == ["a.example.co.uk", "example.co.uk", "co.uk"])
        #expect(RegistrarOperations.registrableCandidates(for: "example.com") == ["example.com"])
        #expect(RegistrarOperations.registrableCandidates(for: "com").isEmpty)
        #expect(RegistrarOperations.registrableCandidates(for: "").isEmpty)
    }

    @Test("setAutoRenew passes the owner's answer on, and needs a token")
    func setAutoRenew() async {
        let writer = FakeRegistrarWriter()
        #expect(await service(writer: writer).setAutoRenew(domain: "example.com", enabled: true) == .success(.succeeded))
        #expect(writer.renewalChange?.domain == "example.com")
        #expect(writer.renewalChange?.enabled == true)
        #expect(await service(token: nil).setAutoRenew(domain: "example.com", enabled: true) == .failure(.noToken))
    }
}

// MARK: - Fakes

final class FakeRegistrarReader: CloudflareRegistrarReading, @unchecked Sendable {
    private let searchNames: [String]
    private let searchError: CloudflareError?
    private let checkResults: [RegistrarDomainCheck]
    private(set) var searchedQuery: String?
    private(set) var checkedDomains: [String] = []
    private let registrations: [String: RegistrarRegistration]
    private(set) var readDomains: [String] = []

    init(
        searchNames: [String] = [], searchError: CloudflareError? = nil, checkResults: [RegistrarDomainCheck] = [],
        registrations: [String: RegistrarRegistration] = [:]
    ) {
        self.registrations = registrations
        self.searchNames = searchNames
        self.searchError = searchError
        self.checkResults = checkResults
    }

    func searchDomains(query: String, apiToken: String) async throws -> [String] {
        searchedQuery = query
        if let searchError { throw searchError }
        return searchNames
    }
    func checkDomainAvailability(domains: [String], apiToken: String) async throws -> [RegistrarDomainCheck] {
        checkedDomains = domains
        return checkResults
    }
    func registration(domain: String, apiToken: String) async throws -> RegistrarRegistration? {
        readDomains.append(domain)
        return registrations[domain]
    }
}

final class FakeRegistrarWriter: CloudflareRegistrarWriting, @unchecked Sendable {
    private let registerOutcome: RegistrarRegistrationOutcome
    private(set) var registeredName: String?
    private(set) var registeredAutoRenew: Bool?
    private(set) var renewalChange: (domain: String, enabled: Bool)?

    init(registerOutcome: RegistrarRegistrationOutcome = .succeeded) {
        self.registerOutcome = registerOutcome
    }

    func registerDomain(name: String, autoRenew: Bool, apiToken: String) async throws -> RegistrarRegistrationOutcome {
        registeredName = name
        registeredAutoRenew = autoRenew
        return registerOutcome
    }
    func setAutoRenew(domain: String, enabled: Bool, apiToken: String) async throws -> RegistrarRegistrationOutcome {
        renewalChange = (domain, enabled)
        return .succeeded
    }
}
