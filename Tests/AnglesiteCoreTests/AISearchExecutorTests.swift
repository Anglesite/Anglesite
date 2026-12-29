import Testing
import Foundation
@testable import AnglesiteCore
import AnglesiteTestSupport

private final class StubProvisioner: AISearchProvisioning, @unchecked Sendable {
    private(set) var lastDomain: String?
    private(set) var lastInstanceID: String?
    private(set) var events: [String] = []
    private(set) var lastSearchForAgentsLink: (instanceID: String, zoneID: String, zoneName: String, hostname: String)?
    var errorToThrow: (any Error)?
    var searchForAgentsSettingError: (any Error)?
    var linkSearchForAgentsError: (any Error)?
    /// The `source` `aiSearchInstanceSource` reports for the existing instance — only consulted
    /// by `AISearchExecutor.provision` after an `.instanceAlreadyExists` create error.
    var existingInstanceSource = ""

    func createAISearchInstance(domain: String, instanceID: String, apiToken: String) async throws -> AISearchInstance {
        if let errorToThrow { throw errorToThrow }
        lastDomain = domain
        lastInstanceID = instanceID
        events.append("create")
        return AISearchInstance(id: "inst1", name: instanceID)
    }

    func aiSearchInstanceSource(instanceID: String, apiToken: String) async throws -> String {
        existingInstanceSource
    }

    func setSearchForAgents(zoneID: String, enabled: Bool, apiToken: String) async throws {
        events.append("set:\(zoneID):\(enabled)")
        if let searchForAgentsSettingError { throw searchForAgentsSettingError }
    }

    func linkSearchForAgents(
        instanceID: String, zoneID: String, zoneName: String, hostname: String, apiToken: String
    ) async throws {
        events.append("link:\(instanceID)")
        lastSearchForAgentsLink = (instanceID, zoneID, zoneName, hostname)
        if let linkSearchForAgentsError { throw linkSearchForAgentsError }
    }
}

private final class FailingReader: CloudflareReading, @unchecked Sendable {
    func resolveZoneID(domain: String, apiToken: String) async throws -> String? { "z1" }
    func zoneState(zoneID: String, domain: String, apiToken: String) async throws -> CloudflareZoneState {
        throw CloudflareError.http(status: 500)
    }
    func listDNSRecords(zoneID: String, apiToken: String) async throws -> [DNSRecord] { [] }
    func workerScriptNames(apiToken: String) async throws -> [String] { [] }
}

private func zoneState(botFightMode: Bool?) -> CloudflareZoneState {
    CloudflareZoneState(
        dnssecActive: true, sslMode: "strict", alwaysUseHTTPS: true, hsts: nil,
        caaRecords: [], mxRecords: [], spfRecords: [], dmarcRecords: [], botFightMode: botFightMode)
}

struct AISearchExecutorTests {
    @Test("policyBlockReason is nil when aiInput is unset")
    func policyAllowsUnset() {
        #expect(AISearchExecutor.policyBlockReason(for: LicensingPolicy()) == nil)
    }

    @Test("policyBlockReason is nil when aiInput is yes")
    func policyAllowsYes() {
        var policy = LicensingPolicy()
        policy.usage.aiInput = .yes
        #expect(AISearchExecutor.policyBlockReason(for: policy) == nil)
    }

    @Test("policyBlockReason is non-nil when aiInput is no")
    func policyBlocksNo() {
        var policy = LicensingPolicy()
        policy.usage.aiInput = .no
        #expect(AISearchExecutor.policyBlockReason(for: policy) != nil)
    }

    @Test("provision warns when Bot Fight Mode is on, and says how to turn it off")
    func provisionWarnsWhenBotFightModeOn() async throws {
        let executor = AISearchExecutor(reader: StubCloudflareReader(state: zoneState(botFightMode: true)), provisioner: StubProvisioner())
        let result = try await executor.provision(zoneID: "z1", domain: "Example.com", apiToken: "t")
        #expect(result.crawlerWarning?.contains("Bot Fight Mode is on") == true)
        // The instance itself must still be reported as provisioned.
        #expect(result.instance.id == "inst1")
    }

    @Test("provision has no warning when Bot Fight Mode is off")
    func provisionHasNoWarningWhenBotFightModeOff() async throws {
        let executor = AISearchExecutor(reader: StubCloudflareReader(state: zoneState(botFightMode: false)), provisioner: StubProvisioner())
        let result = try await executor.provision(zoneID: "z1", domain: "example.com", apiToken: "t")
        #expect(result.crawlerWarning == nil)
    }

    @Test("provision says it couldn't check when Bot Fight Mode is unknown")
    func provisionWarnsWhenBotFightModeUnknown() async throws {
        let executor = AISearchExecutor(reader: StubCloudflareReader(state: zoneState(botFightMode: nil)), provisioner: StubProvisioner())
        let result = try await executor.provision(zoneID: "z1", domain: "example.com", apiToken: "t")
        #expect(result.crawlerWarning?.contains("couldn't check Bot Fight Mode") == true)
    }

    @Test("provision degrades to a warning when the zone-state read fails")
    func provisionDegradesGracefullyWhenZoneStateReadFails() async throws {
        let executor = AISearchExecutor(reader: FailingReader(), provisioner: StubProvisioner())
        let result = try await executor.provision(zoneID: "z1", domain: "example.com", apiToken: "t")
        #expect(result.crawlerWarning != nil)
        #expect(result.instance.id == "inst1")
    }

    @Test("provision derives the instance namespace from the lowercased, dot-free domain")
    func provisionDerivesNamespace() async throws {
        let provisioner = StubProvisioner()
        let executor = AISearchExecutor(reader: StubCloudflareReader(state: zoneState(botFightMode: false)), provisioner: provisioner)
        _ = try await executor.provision(zoneID: "z1", domain: "Example.com", apiToken: "t")
        #expect(provisioner.lastInstanceID == "example-com")
    }

    @Test("provision surfaces the provisioner's thrown error")
    func provisionPropagatesProvisionerError() async throws {
        let provisioner = StubProvisioner()
        provisioner.errorToThrow = CloudflareError.unauthorized
        let executor = AISearchExecutor(reader: StubCloudflareReader(state: zoneState(botFightMode: false)), provisioner: provisioner)
        await #expect(throws: CloudflareError.unauthorized) {
            try await executor.provision(zoneID: "z1", domain: "example.com", apiToken: "t")
        }
    }

    @Test("provision treats an already-exists create error as success when the existing instance's source matches the domain (#1478)")
    func provisionIsReRunnableAfterInstanceAlreadyExists() async throws {
        let provisioner = StubProvisioner()
        provisioner.errorToThrow = AISearchProvisionError.instanceAlreadyExists
        provisioner.existingInstanceSource = "Example.com"
        let executor = AISearchExecutor(reader: StubCloudflareReader(state: zoneState(botFightMode: false)), provisioner: provisioner)
        let result = try await executor.provision(zoneID: "z1", domain: "Example.com", apiToken: "t")
        #expect(result.instance.id == "example-com")
        #expect(result.instance.name == "example-com")
    }

    @Test("provision fails with instanceIDCollision when the existing instance's source is a different domain (#1478 review)")
    func provisionFailsOnNamespaceCollisionWithADifferentDomain() async throws {
        let provisioner = StubProvisioner()
        provisioner.errorToThrow = AISearchProvisionError.instanceAlreadyExists
        provisioner.existingInstanceSource = "a-b.com"
        let executor = AISearchExecutor(reader: StubCloudflareReader(state: zoneState(botFightMode: false)), provisioner: provisioner)
        await #expect(throws: AISearchProvisionError.instanceIDCollision) {
            // "a.b.com" and "a-b.com" both normalize to instance id "a-b-com".
            try await executor.provision(zoneID: "z1", domain: "a.b.com", apiToken: "t")
        }
    }

    @Test("provision leaves Search for Agents untouched when opt-in is false")
    func provisionSkipsSearchForAgentsByDefault() async throws {
        let provisioner = StubProvisioner()
        let executor = AISearchExecutor(reader: StubCloudflareReader(state: zoneState(botFightMode: false)), provisioner: provisioner)
        let result = try await executor.provision(zoneID: "z1", domain: "example.com", apiToken: "t")
        #expect(result.searchForAgentsEnabled == false)
        #expect(result.searchForAgentsWarning == nil)
        #expect(provisioner.events == ["create"])
    }

    @Test("provision turns on the zone setting before linking the instance when Search for Agents is requested")
    func provisionEnablesSearchForAgentsInOrder() async throws {
        let provisioner = StubProvisioner()
        let executor = AISearchExecutor(reader: StubCloudflareReader(state: zoneState(botFightMode: false)), provisioner: provisioner)
        let result = try await executor.provision(
            zoneID: "z1", domain: "Example.com", apiToken: "t", enableSearchForAgents: true)
        #expect(result.searchForAgentsEnabled == true)
        #expect(result.searchForAgentsWarning == nil)
        #expect(provisioner.events == ["create", "set:z1:true", "link:inst1"])
        #expect(provisioner.lastSearchForAgentsLink?.zoneID == "z1")
        #expect(provisioner.lastSearchForAgentsLink?.zoneName == "example.com")
        #expect(provisioner.lastSearchForAgentsLink?.hostname == "example.com")
    }

    @Test("provision degrades to a warning when turning on the Search for Agents zone setting fails")
    func provisionWarnsWhenSearchForAgentsSettingFails() async throws {
        let provisioner = StubProvisioner()
        provisioner.searchForAgentsSettingError = CloudflareError.unauthorized
        let executor = AISearchExecutor(reader: StubCloudflareReader(state: zoneState(botFightMode: false)), provisioner: provisioner)
        let result = try await executor.provision(
            zoneID: "z1", domain: "example.com", apiToken: "t", enableSearchForAgents: true)
        #expect(result.instance.id == "inst1")
        #expect(result.searchForAgentsEnabled == false)
        #expect(result.searchForAgentsWarning?.contains("couldn't turn on") == true)
        #expect(provisioner.events == ["create", "set:z1:true"])
    }

    @Test("provision degrades to a warning when linking Search for Agents fails")
    func provisionWarnsWhenSearchForAgentsLinkFails() async throws {
        let provisioner = StubProvisioner()
        provisioner.linkSearchForAgentsError = CloudflareError.http(status: 500)
        let executor = AISearchExecutor(reader: StubCloudflareReader(state: zoneState(botFightMode: false)), provisioner: provisioner)
        let result = try await executor.provision(
            zoneID: "z1", domain: "example.com", apiToken: "t", enableSearchForAgents: true)
        #expect(result.instance.id == "inst1")
        #expect(result.searchForAgentsEnabled == false)
        #expect(result.searchForAgentsWarning?.contains("couldn't connect") == true)
        #expect(provisioner.events == ["create", "set:z1:true", "link:inst1"])
    }

    @Test("provision links Search for Agents onto the recovered instance when it already exists")
    func provisionLinksSearchForAgentsForExistingInstance() async throws {
        let provisioner = StubProvisioner()
        provisioner.errorToThrow = AISearchProvisionError.instanceAlreadyExists
        provisioner.existingInstanceSource = "Example.com"
        let executor = AISearchExecutor(reader: StubCloudflareReader(state: zoneState(botFightMode: false)), provisioner: provisioner)
        let result = try await executor.provision(
            zoneID: "z1", domain: "Example.com", apiToken: "t", enableSearchForAgents: true)
        #expect(result.instance.id == "example-com")
        #expect(result.searchForAgentsEnabled == true)
        #expect(provisioner.lastSearchForAgentsLink?.instanceID == "example-com")
        #expect(provisioner.lastSearchForAgentsLink?.hostname == "example.com")
    }
}
