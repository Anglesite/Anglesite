import Testing
import Foundation
@testable import AnglesiteCore

@Suite struct EmailSetupExecutorTests {
    private actor RecordingOps: DomainOperationsService {
        var addedPurposes: [String?] = []
        var addedTypes: [String] = []
        func listRecords(domain: String) async -> Result<[DNSRecord], DomainOperationError> { .success([]) }
        func addRecord(
            domain: String, type: String, name: String, content: String, ttl: Int, priority: Int?,
            purpose: String?, sourceDirectory: URL?
        ) async -> Result<Void, DomainOperationError> {
            addedPurposes.append(purpose)
            addedTypes.append(type)
            return .success(())
        }
        func deleteRecord(
            domain: String, recordID: String, type: String?, name: String?, content: String?,
            sourceDirectory: URL?
        ) async -> Result<Void, DomainOperationError> { .success(()) }
    }

    @Test func applyAddsEveryRecordTaggedWithProvider() async {
        let ops = RecordingOps()
        let plan = EmailSetupPlanner.dnsPlan(for: .fastmail, domain: "example.com", dmarcReportEmail: "me@example.com")
        let executor = EmailSetupExecutor(ops: ops)
        let result = await executor.apply(plan: plan, domain: "example.com", dmarcReportEmail: "me@example.com", sourceDirectory: nil)
        #expect(result.addedCount == plan.records.count)
        #expect(result.failures.isEmpty)
        let purposes = await ops.addedPurposes
        #expect(purposes.allSatisfy { $0 == "email:fastmail" })
    }

    @Test func applyWritesEmailSectionThrough() async throws {
        // Uses the real `DomainOperations` (backed by `FakeReader`/`FakeWriter` from
        // `DomainOperationsServiceTests.swift`, visible here since both files are in the same
        // `AnglesiteCoreTests` target) rather than `RecordingOps`, so this test exercises
        // `addRecord`'s actual documented `dns.managedRecords` write-through instead of any
        // bookkeeping `EmailSetupExecutor` might otherwise duplicate.
        let ops = DomainOperations(reader: FakeReader(zoneID: "z1"), writer: FakeWriter(), tokenProvider: { "tok" })
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let plan = EmailSetupPlanner.dnsPlan(for: .icloudPlus, domain: "example.com", dmarcReportEmail: "me@example.com")
        let executor = EmailSetupExecutor(ops: ops)
        _ = await executor.apply(plan: plan, domain: "example.com", dmarcReportEmail: "me@example.com", sourceDirectory: tmp)

        let config = try DomainConfigStore(sourceDirectory: tmp).load()
        #expect(config.email?.provider == "icloud-plus")
        #expect(config.email?.dmarcReportEmail == "me@example.com")
        #expect(config.dns?.managedRecords?.count == plan.records.count)
    }

    @Test func applyKeepsWhereContactMessagesGo() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        DomainConfigStore.update(sourceDirectory: tmp) { config in
            config.email = DomainConfig.Email(inboxForwardAddress: "contact@example.net")
        }
        let plan = EmailSetupPlanner.dnsPlan(for: .fastmail, domain: "example.com", dmarcReportEmail: "me@example.com")
        _ = await EmailSetupExecutor(ops: RecordingOps()).apply(
            plan: plan, domain: "example.com", dmarcReportEmail: "me@example.com", sourceDirectory: tmp)
        let email = try DomainConfigStore(sourceDirectory: tmp).load().email
        #expect(email?.provider == "fastmail")
        #expect(email?.inboxForwardAddress == "contact@example.net")
    }

    @Test func applyContinuesPastPerRecordFailures() async {
        let ops = FailingOps()
        let plan = EmailSetupPlanner.dnsPlan(for: .zohoMail, domain: "example.com", dmarcReportEmail: "me@example.com")
        let executor = EmailSetupExecutor(ops: ops)
        let result = await executor.apply(plan: plan, domain: "example.com", dmarcReportEmail: "me@example.com", sourceDirectory: nil)
        #expect(result.addedCount == 0)
        #expect(result.failures.count == plan.records.count)
    }

    // MARK: - Replacing the old SPF record (#2422)

    /// A zone that holds records, so a test can read what apply left behind.
    private actor ZoneOps: DomainOperationsService {
        var records: [DNSRecord]
        var log: [String] = []
        private let failAddOfType: String?
        private let failAddContaining: String?
        private let failDelete: Bool
        private var nextID = 0

        init(
            records: [DNSRecord], failAddOfType: String? = nil, failAddContaining: String? = nil,
            failDelete: Bool = false
        ) {
            self.records = records
            self.failAddOfType = failAddOfType
            self.failAddContaining = failAddContaining
            self.failDelete = failDelete
        }

        func listRecords(domain: String) async -> Result<[DNSRecord], DomainOperationError> { .success(records) }
        func addRecord(
            domain: String, type: String, name: String, content: String, ttl: Int, priority: Int?,
            purpose: String?, sourceDirectory: URL?
        ) async -> Result<Void, DomainOperationError> {
            if type == failAddOfType { return .failure(.noToken) }
            if let failAddContaining, content.contains(failAddContaining) { return .failure(.noToken) }
            nextID += 1
            let fqdn = name == "@" ? domain : "\(name).\(domain)"
            records.append(DNSRecord(id: "added-\(nextID)", type: type, name: fqdn, content: content, ttl: ttl, proxied: false))
            log.append("add \(type) \(name)")
            return .success(())
        }
        func deleteRecord(
            domain: String, recordID: String, type: String?, name: String?, content: String?,
            sourceDirectory: URL?
        ) async -> Result<Void, DomainOperationError> {
            if failDelete { return .failure(.noToken) }
            records.removeAll { $0.id == recordID }
            log.append("delete \(recordID)")
            return .success(())
        }

        var apexSPF: [String] {
            records.filter { $0.type == "TXT" && $0.name == "example.com" && $0.content.hasPrefix("v=spf1") }.map(\.content)
        }
    }

    private static let oldSPF = DNSRecord(
        id: "old", type: "TXT", name: "example.com", content: "v=spf1 include:old.example ~all", ttl: 1, proxied: false)

    private func mergedPlan(zone: [DNSRecord]) -> EmailSetupPlanner.DNSPlan {
        let base = EmailSetupPlanner.dnsPlan(for: .icloudPlus, domain: "example.com", dmarcReportEmail: "me@example.com")
        let reconciled = EmailSetupPlanner.reconcilingExistingSPF(in: base, existing: zone, domain: "example.com")
        return EmailSetupPlanner.removingExisting(zone, from: reconciled, domain: "example.com")
    }

    private func apply(_ plan: EmailSetupPlanner.DNSPlan, to ops: ZoneOps) async -> EmailSetupExecutor.Result {
        await EmailSetupExecutor(ops: ops).apply(
            plan: plan, domain: "example.com", dmarcReportEmail: "me@example.com", sourceDirectory: nil)
    }

    @Test func applyLeavesOneSPFRecordHoldingBothIncludes() async {
        let ops = ZoneOps(records: [Self.oldSPF])
        let result = await apply(mergedPlan(zone: [Self.oldSPF]), to: ops)
        #expect(await ops.apexSPF == ["v=spf1 include:icloud.com include:old.example ~all"])
        #expect(result.failures.isEmpty)
        #expect(result.removalFailures.isEmpty)
    }

    @Test func applyAddsTheNewSPFBeforeRemovingTheOldOne() async {
        let ops = ZoneOps(records: [Self.oldSPF])
        _ = await apply(mergedPlan(zone: [Self.oldSPF]), to: ops)
        let log = await ops.log
        let added = log.firstIndex(of: "add TXT @")
        let deleted = log.firstIndex(of: "delete old")
        #expect(added != nil && deleted != nil)
        if let added, let deleted { #expect(added < deleted) }
    }

    @Test func applyKeepsTheOldSPFWhenTheNewOneFails() async {
        let ops = ZoneOps(records: [Self.oldSPF], failAddOfType: "TXT")
        let result = await apply(mergedPlan(zone: [Self.oldSPF]), to: ops)
        #expect(await ops.apexSPF == ["v=spf1 include:old.example ~all"])
        #expect(result.failures.count == 1)
        #expect(result.removalFailures.isEmpty)
    }

    @Test func aFailedVerificationRecordDoesNotKeepTheOldSPF() async {
        // The verification value is a TXT record at the apex too. Its failure is not the SPF's.
        let plan = mergedPlan(zone: [Self.oldSPF]).adding([
            .init(type: "TXT", name: "@", content: "apple-domain-verification=abc123")
        ])
        let ops = ZoneOps(records: [Self.oldSPF], failAddContaining: "apple-domain-verification")
        let result = await apply(plan, to: ops)
        #expect(await ops.apexSPF == ["v=spf1 include:icloud.com include:old.example ~all"])
        #expect(result.failures.map(\.record.content) == ["apple-domain-verification=abc123"])
        #expect(result.removalFailures.isEmpty)
    }

    @Test func applyReportsAnOldSPFItCouldNotRemove() async {
        let ops = ZoneOps(records: [Self.oldSPF], failDelete: true)
        let result = await apply(mergedPlan(zone: [Self.oldSPF]), to: ops)
        #expect(result.failures.isEmpty)
        #expect(result.removalFailures.map(\.record) == [Self.oldSPF])
    }

    @Test func secondApplyRemovesAnOldSPFLeftBehind() async {
        let failing = ZoneOps(records: [Self.oldSPF], failDelete: true)
        _ = await apply(mergedPlan(zone: [Self.oldSPF]), to: failing)
        let zone = await failing.records
        let ops = ZoneOps(records: zone)
        let result = await apply(mergedPlan(zone: zone), to: ops)
        #expect(await ops.apexSPF == ["v=spf1 include:icloud.com include:old.example ~all"])
        #expect(result.removalFailures.isEmpty)
    }

    @Test func removingTheOldSPFDropsItFromTheSiteConfig() async throws {
        let writer = FakeWriter()
        let ops = DomainOperations(reader: FakeReader(zoneID: "z1"), writer: writer, tokenProvider: { "tok" })
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        // The old record is one Anglesite added for an earlier provider.
        _ = await ops.addRecord(
            domain: "example.com", type: "TXT", name: "@", content: "v=spf1 include:old.example ~all",
            ttl: 1, priority: nil, purpose: "email:fastmail", sourceDirectory: tmp)

        let plan = mergedPlan(zone: [Self.oldSPF])
        _ = await EmailSetupExecutor(ops: ops).apply(
            plan: plan, domain: "example.com", dmarcReportEmail: "me@example.com", sourceDirectory: tmp)

        #expect(writer.deletedRecordIDs == ["old"])
        let managed = try DomainConfigStore(sourceDirectory: tmp).load().dns?.managedRecords ?? []
        let spf = managed.filter { $0.type == "TXT" && $0.content.hasPrefix("v=spf1") }
        #expect(spf.map(\.content) == ["v=spf1 include:icloud.com include:old.example ~all"])
    }

    private actor FailingOps: DomainOperationsService {
        func listRecords(domain: String) async -> Result<[DNSRecord], DomainOperationError> { .success([]) }
        func addRecord(
            domain: String, type: String, name: String, content: String, ttl: Int, priority: Int?,
            purpose: String?, sourceDirectory: URL?
        ) async -> Result<Void, DomainOperationError> { .failure(.noToken) }
        func deleteRecord(
            domain: String, recordID: String, type: String?, name: String?, content: String?,
            sourceDirectory: URL?
        ) async -> Result<Void, DomainOperationError> { .success(()) }
    }
}
