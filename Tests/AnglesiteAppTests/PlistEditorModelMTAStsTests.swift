import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore
import AnglesiteTestSupport
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("PlistEditorModel MTA-STS (#851)")
@MainActor
struct PlistEditorModelMTAStsTests {
    actor RecordingDNS: DomainOperationsService {
        var existing: [DNSRecord] = []
        var added: [(type: String, name: String, content: String)] = []
        var addedPurposes: [String?] = []
        var deletedIDs: [String] = []
        /// Every add/delete in call order, e.g. `add:_mta-sts.example.com`, `delete:old`.
        var operations: [String] = []
        init(existing: [DNSRecord] = []) { self.existing = existing }
        func listRecords(domain: String) async -> Result<[DNSRecord], DomainOperationError> { .success(existing) }
        func addRecord(
            domain: String, type: String, name: String, content: String, ttl: Int, priority: Int?,
            purpose: String?, sourceDirectory: URL?
        ) async -> Result<Void, DomainOperationError> {
            added.append((type, name, content))
            addedPurposes.append(purpose)
            operations.append("add:\(name)")
            return .success(())
        }
        func deleteRecord(
            domain: String, recordID: String, type: String?, name: String?, content: String?,
            sourceDirectory: URL?
        ) async -> Result<Void, DomainOperationError> {
            deletedIDs.append(recordID)
            operations.append("delete:\(recordID)")
            return .success(())
        }
    }

    /// A host command that never touches the network: the attach always succeeds and the policy
    /// fetch answers `status` with `body`.
    private static func hostCommand(
        status: Int = 200, body: String = "version: STSv1\nmode: testing\nmx: mx.example.com\n", token: String? = "t"
    ) -> MTAStsPolicyHostCommand {
        MTAStsPolicyHostCommand(
            client: StubCloudflareWriter(), tokenProvider: { token },
            transport: { request in
                (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            })
    }
    private static let emptyPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict/></plist>
        """

    private func makeModel(
        config: String? = nil, domainOperations: any DomainOperationsService = DomainOperations(),
        mtaStsHost: MTAStsPolicyHostCommand = PlistEditorModelMTAStsTests.hostCommand()
    ) throws -> PlistEditorModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PlistEditorModelMTAStsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let plistURL = directory.appendingPathComponent("Info.plist")
        try Self.emptyPlist.write(to: plistURL, atomically: true, encoding: .utf8)
        if let config { try config.write(to: directory.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8) }
        return PlistEditorModel(file: FileRef(url: plistURL, group: .metadata, name: "Info.plist"), websiteTitle: "Test Site", sourceDirectory: directory, domainOperations: domainOperations, mtaStsHost: mtaStsHost)
    }

    @Test("loads MTA-STS settings from .site-config")
    func load() async throws {
        let model = try makeModel(config: "MTA_STS_MODE=testing\nMTA_STS_DOMAIN=example.com\nMTA_STS_MX=mx.example.com\nTLS_RPT_RUA=reports@example.com\n")
        await model.load()
        #expect(model.mtaStsSettings == .init(mode: .testing, domain: "example.com", mxHosts: "mx.example.com", reportMailbox: "reports@example.com"))
        #expect(!model.isMtaStsDirty)
    }

    @Test("saves a dirty MTA-STS facet and includes it in aggregate saves")
    func save() async throws {
        let model = try makeModel()
        await model.load()
        model.mtaStsSettings = .init(mode: .testing, domain: "example.com", mxHosts: "mx.example.com", reportMailbox: "reports@example.com")
        #expect(model.isMtaStsDirty)
        #expect(model.hasAnyUnsavedEdits)
        await model.saveAllDirty()
        #expect(!model.isMtaStsDirty)
        let config = try String(contentsOf: model.sourceDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(MTAStsPolicyAsset.parseSettings(from: config) == model.mtaStsSettings)
    }

    @Test("publishes the required MTA-STS and optional TLS-RPT TXT records through DomainOperations")
    func publishDNS() async throws {
        let dns = RecordingDNS()
        let model = try makeModel(config: Self.publishedConfig, domainOperations: dns)
        await model.load()
        model.mtaStsSettings = .init(mode: .testing, domain: "example.com", mxHosts: "mx.example.com", reportMailbox: "reports@example.com")
        await model.publishMtaStsDNSRecords()
        let added = await dns.added
        #expect(added.count == 2)
        #expect(added[0].type == "TXT")
        #expect(added[0].name == "_mta-sts.example.com")
        #expect(added[1].type == "TXT")
        #expect(added[1].name == "_smtp._tls.example.com")
        #expect(added[1].content == "v=TLSRPTv1; rua=mailto:reports@example.com")
        #expect(await dns.addedPurposes.allSatisfy { $0 == "email:mta-sts" })
    }

    private static let publishedConfig = "CF_PROJECT_NAME=my-site\n"
    private static let settings = MTAStsPolicyAsset.Settings(mode: .testing, domain: "example.com", mxHosts: "mx.example.com")

    private static func txt(_ id: String, _ name: String, _ content: String) -> DNSRecord {
        DNSRecord(id: id, type: "TXT", name: name, content: content, ttl: 1, proxied: false)
    }

    /// #2313: after the records, the policy host is connected and checked — no manual step.
    @Test("publishing also connects mta-sts.<domain> and reports it ready")
    func publishConnectsPolicyHost() async throws {
        let dns = RecordingDNS()
        let model = try makeModel(config: Self.publishedConfig, domainOperations: dns)
        await model.load()
        model.mtaStsSettings = Self.settings
        await model.publishMtaStsDNSRecords()
        #expect(model.mtaStsError == nil)
        #expect(model.mtaStsHostOutcome == .ready(host: "mta-sts.example.com"))
    }

    /// #2320 review: the host is checked first. If it can't be connected, the records stay as
    /// they are — a new `_mta-sts` id would send mail servers to a host that can't answer.
    @Test("an unpublished site is told to publish first, and no record changes")
    func unpublishedSiteReportsPublishFirst() async throws {
        let dns = RecordingDNS()
        let model = try makeModel(domainOperations: dns)
        await model.load()
        model.mtaStsSettings = Self.settings
        await model.publishMtaStsDNSRecords()
        #expect(model.mtaStsHostOutcome == .siteNotPublished)
        #expect(PlistEditorModel.mtaStsHostMessage(.siteNotPublished).isProblem)
        #expect(await dns.operations.isEmpty)
    }

    @Test("no Cloudflare credential: no record changes")
    func noTokenLeavesRecordsAlone() async throws {
        let dns = RecordingDNS()
        let model = try makeModel(config: Self.publishedConfig, domainOperations: dns, mtaStsHost: Self.hostCommand(token: nil))
        await model.load()
        model.mtaStsSettings = Self.settings
        await model.publishMtaStsDNSRecords()
        #expect(model.mtaStsHostOutcome == .noToken)
        #expect(await dns.operations.isEmpty)
    }

    /// #2320 review: add first, then delete, so a failure part-way leaves a record at the name.
    @Test("the new record is added before the old one is removed")
    func addsBeforeDeleting() async throws {
        let dns = RecordingDNS(existing: [Self.txt("old", "_mta-sts.example.com", "v=STSv1; id=old0;")])
        let model = try makeModel(config: Self.publishedConfig, domainOperations: dns)
        await model.load()
        model.mtaStsSettings = Self.settings
        await model.publishMtaStsDNSRecords()
        #expect(await dns.operations == ["add:_mta-sts.example.com", "delete:old"])
    }

    /// The report mailbox saved before this edit is the site's own earlier record.
    @Test("a TLS-RPT record with the previously saved mailbox is replaced without asking")
    func previousMailboxReplacedWithoutAsking() async throws {
        let dns = RecordingDNS(existing: [Self.txt("rpt", "_smtp._tls.example.com", "v=TLSRPTv1; rua=mailto:old@example.com")])
        let model = try makeModel(
            config: Self.publishedConfig + "MTA_STS_MODE=testing\nMTA_STS_DOMAIN=example.com\nMTA_STS_MX=mx.example.com\nTLS_RPT_RUA=mailto:old@example.com\n",
            domainOperations: dns)
        await model.load()
        model.mtaStsSettings.reportMailbox = "new@example.com"
        await model.publishMtaStsDNSRecords()
        #expect(!model.mtaStsReplaceConfirmationPresented)
        #expect(await dns.deletedIDs == ["rpt"])
    }

    @Test("a reporting service's TLS-RPT record asks first")
    func foreignMailboxAsks() async throws {
        let dns = RecordingDNS(existing: [Self.txt("vendor", "_smtp._tls.example.com", "v=TLSRPTv1; rua=mailto:tls@reports.vendor.example")])
        let model = try makeModel(config: Self.publishedConfig, domainOperations: dns)
        await model.load()
        model.mtaStsSettings = .init(mode: .testing, domain: "example.com", mxHosts: "mx.example.com", reportMailbox: "reports@example.com")
        await model.publishMtaStsDNSRecords()
        #expect(model.mtaStsReplaceConfirmationPresented)
        #expect(model.mtaStsReplacementNames == ["_smtp._tls.example.com"])
        #expect(await dns.deletedIDs.isEmpty)
    }

    /// An older policy id is the same setting: replaced without a question.
    @Test("an older MTA-STS record is replaced without asking")
    func olderRecordReplacedWithoutAsking() async throws {
        let dns = RecordingDNS(existing: [Self.txt("old", "_mta-sts.example.com", "\"v=STSv1; id=old0;\"")])
        let model = try makeModel(config: Self.publishedConfig, domainOperations: dns)
        await model.load()
        model.mtaStsSettings = Self.settings
        await model.publishMtaStsDNSRecords()
        #expect(!model.mtaStsReplaceConfirmationPresented)
        #expect(await dns.deletedIDs == ["old"])
        #expect(await dns.added.map { $0.name } == ["_mta-sts.example.com"])
    }

    /// Anything else at the name waits for the owner; nothing changes until they answer.
    @Test("an unrelated record asks first, then Replace applies the plan")
    func unrelatedRecordAsksThenReplaces() async throws {
        let dns = RecordingDNS(existing: [Self.txt("other", "_mta-sts.example.com", "verification=abc")])
        let model = try makeModel(config: Self.publishedConfig, domainOperations: dns)
        await model.load()
        model.mtaStsSettings = Self.settings
        await model.publishMtaStsDNSRecords()
        #expect(model.mtaStsReplaceConfirmationPresented)
        #expect(model.mtaStsReplacementNames == ["_mta-sts.example.com"])
        #expect(await dns.deletedIDs.isEmpty)
        #expect(await dns.added.isEmpty)

        // The alert clears its binding as it closes; that must not drop the plan.
        model.mtaStsReplaceConfirmationPresented = false
        await model.confirmMtaStsReplacement()
        #expect(await dns.operations == ["add:_mta-sts.example.com", "delete:other"])
        #expect(await dns.deletedIDs == ["other"])
        #expect(await dns.added.map { $0.name } == ["_mta-sts.example.com"])
        #expect(model.mtaStsHostOutcome == .ready(host: "mta-sts.example.com"))
    }

    @Test("Cancel leaves the records alone and says so")
    func cancelLeavesRecordsAlone() async throws {
        let dns = RecordingDNS(existing: [Self.txt("other", "_mta-sts.example.com", "verification=abc")])
        let model = try makeModel(config: Self.publishedConfig, domainOperations: dns)
        await model.load()
        model.mtaStsSettings = Self.settings
        await model.publishMtaStsDNSRecords()
        model.cancelMtaStsReplacement()
        await model.confirmMtaStsReplacement()  // a late Replace after Cancel is a no-op
        #expect(await dns.deletedIDs.isEmpty)
        #expect(await dns.added.isEmpty)
        #expect(model.mtaStsError != nil)
        #expect(model.mtaStsHostOutcome == nil)
    }

    @Test("a host that is connected but not serving yet is a wait, not a problem")
    func notServingYetIsAWait() async throws {
        let model = try makeModel(config: Self.publishedConfig, domainOperations: RecordingDNS(), mtaStsHost: Self.hostCommand(status: 404))
        await model.load()
        model.mtaStsSettings = Self.settings
        await model.publishMtaStsDNSRecords()
        #expect(model.mtaStsHostOutcome == .connectedNotServingYet(host: "mta-sts.example.com"))
        #expect(!PlistEditorModel.mtaStsHostMessage(.connectedNotServingYet(host: "mta-sts.example.com")).isProblem)
    }
}
