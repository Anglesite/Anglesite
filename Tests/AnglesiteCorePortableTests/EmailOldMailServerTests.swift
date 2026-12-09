import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

/// #2423: switching provider stops mail going to the old service's mail servers, only when the
/// owner agrees and only once the new ones are in.
@Suite struct EmailOldMailServerTests {
    static func mx(_ id: String, _ host: String, name: String = "example.com") -> DNSRecord {
        DNSRecord(id: id, type: "MX", name: name, content: host, ttl: 1, proxied: false)
    }

    static let googleMX = [mx("g1", "aspmx.l.google.com"), mx("g2", "alt1.aspmx.l.google.com")]

    static func plan(_ provider: EmailSetupPlanner.Provider, zone: [DNSRecord]) -> EmailSetupPlanner.DNSPlan {
        let base = EmailSetupPlanner.dnsPlan(for: provider, domain: "example.com", dmarcReportEmail: "me@example.com")
        let reconciled = EmailSetupPlanner.reconcilingExistingSPF(in: base, existing: zone, domain: "example.com")
        return EmailSetupPlanner.removingExisting(zone, from: reconciled, domain: "example.com")
    }

    // MARK: Planner

    @Test func namesAnotherProvidersMailServers() {
        let plan = Self.plan(.fastmail, zone: Self.googleMX)
        #expect(plan.replacedMailServers == Self.googleMX)
        #expect(plan.replacedMailServices == ["Google Workspace"])
        // Nothing is removed until the owner agrees.
        #expect(plan.staleRecords.isEmpty)
    }

    @Test func keepsTheProvidersOwnMailServers() {
        let zone = [Self.mx("f1", "in1-smtp.messagingengine.com."), Self.mx("f2", "IN2-SMTP.messagingengine.com")]
        #expect(Self.plan(.fastmail, zone: zone).replacedMailServers.isEmpty)
    }

    @Test func keepsOtherServersOfTheSameService() {
        // Review on #2474: a regional or newer host of the same service is not "another service".
        let zoho = [Self.mx("z1", "mx.zoho.eu"), Self.mx("z2", "mx2.zoho.eu")]
        #expect(Self.plan(.zohoMail, zone: zoho).replacedMailServers.isEmpty)
        #expect(Self.plan(.googleWorkspace, zone: [Self.mx("g", "smtp.google.com")]).replacedMailServers.isEmpty)
    }

    @Test func emailRoutingIsNotOfferedForRemoval() {
        // Its records are locked while Email Routing is on, so a delete would always fail.
        let routing = [Self.mx("r1", "route1.mx.cloudflare.net"), Self.mx("r2", "route2.mx.cloudflare.net")]
        let plan = Self.plan(.fastmail, zone: routing + Self.googleMX)
        #expect(plan.replacedMailServers == Self.googleMX)
        #expect(plan.usesEmailRouting)
        #expect(plan.replacingOldMailServers().usesEmailRouting)
        #expect(plan.adding([]).usesEmailRouting)
        #expect(!Self.plan(.fastmail, zone: Self.googleMX).usesEmailRouting)
    }

    @Test func leavesMailServersAtOtherNames() {
        let zone = [Self.mx("s1", "mx.sendgrid.net", name: "bounces.example.com")]
        #expect(Self.plan(.fastmail, zone: zone).replacedMailServers.isEmpty)
    }

    @Test func anUnknownMailServerHasNoName() {
        let plan = Self.plan(.fastmail, zone: [Self.mx("x", "mail.example.net")] + Self.googleMX)
        #expect(plan.replacedMailServices == [nil, "Google Workspace"])
    }

    @Test func namesKnownMailServices() {
        #expect(EmailSetupPlanner.mailServiceName(forMailServer: "ASPMX.L.GOOGLE.COM.") == "Google Workspace")
        #expect(EmailSetupPlanner.mailServiceName(forMailServer: "mx01.mail.icloud.com") == "iCloud+")
        #expect(EmailSetupPlanner.mailServiceName(forMailServer: "mailsec.protonmail.ch") == "Proton Mail")
        #expect(EmailSetupPlanner.mailServiceName(forMailServer: "mx.zoho.eu") == "Zoho Mail")
        #expect(EmailSetupPlanner.mailServiceName(forMailServer: "example-com.mail.protection.outlook.com") == "Microsoft 365")
        #expect(EmailSetupPlanner.mailServiceName(forMailServer: "route1.mx.cloudflare.net") == "Cloudflare Email Routing")
        #expect(EmailSetupPlanner.mailServiceName(forMailServer: "notgoogle.com") == nil)
        #expect(EmailSetupPlanner.mailServiceName(forMailServer: "mx.zohocloud.ca") == "Zoho Mail")
        #expect(EmailSetupPlanner.mailServiceName(forMailServer: "zoho.example.com") == nil)
    }

    @Test func agreeingMovesTheOldServersIntoStaleRecords() {
        let plan = Self.plan(.fastmail, zone: Self.googleMX).replacingOldMailServers()
        #expect(plan.staleRecords == Self.googleMX)
        #expect(plan.replacedMailServers.isEmpty)
    }

    @Test func pastedMailServersFindTheOldOnes() {
        // Apple Business mail servers are pasted values, so the plan has none until apply.
        let base = EmailSetupPlanner.dnsPlan(for: .appleBusiness, domain: "example.com", dmarcReportEmail: "me@example.com")
        let pasted = base.adding([.init(type: "MX", name: "@", content: "mx01.mail.icloud.com", priority: 10)])
        let plan = EmailSetupPlanner.removingExisting(Self.googleMX, from: pasted, domain: "example.com")
        #expect(plan.replacedMailServers == Self.googleMX)
        #expect(EmailSetupPlanner.removingExisting(Self.googleMX, from: base, domain: "example.com").replacedMailServers.isEmpty)
    }

    @Test func pastedValuesKeepTheOldServers() {
        let plan = Self.plan(.fastmail, zone: Self.googleMX)
            .adding([.init(type: "TXT", name: "@", content: "verify=1")])
        #expect(plan.replacedMailServers == Self.googleMX)
    }

    @Test func aSecondRunStillNamesServersLeftBehind() {
        // The first run added Fastmail's servers but the owner kept Google's.
        let zone = Self.googleMX + [
            Self.mx("f1", "in1-smtp.messagingengine.com"), Self.mx("f2", "in2-smtp.messagingengine.com"),
        ]
        let plan = Self.plan(.fastmail, zone: zone)
        #expect(!plan.records.contains { $0.type == "MX" })
        #expect(plan.replacedMailServers == Self.googleMX)
    }

    // MARK: Executor

    private actor ZoneOps: DomainOperationsService {
        var records: [DNSRecord]
        var log: [String] = []
        let failAddOfType: String?
        let failDelete: Bool
        private var nextID = 0

        init(records: [DNSRecord], failAddOfType: String? = nil, failDelete: Bool = false) {
            self.records = records
            self.failAddOfType = failAddOfType
            self.failDelete = failDelete
        }

        func listRecords(domain: String) async -> Result<[DNSRecord], DomainOperationError> { .success(records) }
        func addRecord(
            domain: String, type: String, name: String, content: String, ttl: Int, priority: Int?,
            purpose: String?, sourceDirectory: URL?
        ) async -> Result<Void, DomainOperationError> {
            if type == failAddOfType { return .failure(.noToken) }
            nextID += 1
            let fqdn = name == "@" ? domain : "\(name).\(domain)"
            records.append(DNSRecord(id: "added-\(nextID)", type: type, name: fqdn, content: content, ttl: ttl, proxied: false))
            log.append("add \(type) \(content)")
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

        var mailServers: [String] {
            records.filter { $0.type == "MX" }.map(\.content)
        }
    }

    private func apply(_ plan: EmailSetupPlanner.DNSPlan, to ops: ZoneOps) async -> EmailSetupExecutor.Result {
        await EmailSetupExecutor(ops: ops).apply(
            plan: plan, domain: "example.com", dmarcReportEmail: "me@example.com", sourceDirectory: nil)
    }

    @Test func applyRemovesTheOldServersAfterAddingTheNewOnes() async {
        let ops = ZoneOps(records: Self.googleMX)
        let result = await apply(Self.plan(.fastmail, zone: Self.googleMX).replacingOldMailServers(), to: ops)
        #expect(await ops.mailServers == ["in1-smtp.messagingengine.com", "in2-smtp.messagingengine.com"])
        #expect(result.removalFailures.isEmpty)
        let log = await ops.log
        let lastAdd = log.lastIndex { $0.hasPrefix("add MX") }
        let firstDelete = log.firstIndex { $0.hasPrefix("delete") }
        #expect(lastAdd != nil && firstDelete != nil)
        if let lastAdd, let firstDelete { #expect(lastAdd < firstDelete) }
    }

    @Test func applyKeepsTheOldServersWhenTheOwnerSaysNo() async {
        let ops = ZoneOps(records: Self.googleMX)
        _ = await apply(Self.plan(.fastmail, zone: Self.googleMX), to: ops)
        #expect(await ops.mailServers.filter { $0.hasSuffix("google.com") }.count == 2)
    }

    @Test func applyKeepsTheOldServersWhenANewOneFails() async {
        let ops = ZoneOps(records: Self.googleMX, failAddOfType: "MX")
        let result = await apply(Self.plan(.fastmail, zone: Self.googleMX).replacingOldMailServers(), to: ops)
        #expect(await ops.mailServers == Self.googleMX.map(\.content))
        #expect(result.removalFailures.isEmpty)
    }

    @Test func aFailedSPFAddDoesNotKeepTheOldServers() async {
        let ops = ZoneOps(records: Self.googleMX, failAddOfType: "TXT")
        _ = await apply(Self.plan(.fastmail, zone: Self.googleMX).replacingOldMailServers(), to: ops)
        #expect(await ops.mailServers == ["in1-smtp.messagingengine.com", "in2-smtp.messagingengine.com"])
    }

    @Test func applyReportsAnOldServerItCouldNotRemove() async {
        let ops = ZoneOps(records: Self.googleMX, failDelete: true)
        let result = await apply(Self.plan(.fastmail, zone: Self.googleMX).replacingOldMailServers(), to: ops)
        #expect(result.removalFailures.map(\.record) == Self.googleMX)
    }
}
