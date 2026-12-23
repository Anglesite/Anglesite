import Testing
import Foundation
@testable import AnglesiteAppCore
@testable import AnglesiteCore
import AnglesiteTestSupport

/// `.timeLimit`: see #1349 — the full `AnglesiteAppTests` target has hung indefinitely under
/// local machine contention (many concurrent `swift test` runs oversubscribing the cooperative
/// thread pool), with this suite one of the observed stall points. A wedged test now fails as an
/// unambiguous time-limit violation instead of hanging the whole run forever.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct EmailSetupModelTests {
    private actor FakeOps: DomainOperationsService {
        var existingRecords: [DNSRecord]
        var addedTypes: [String] = []
        var addedPurposes: [String?] = []
        var deletedIDs: [String] = []
        var listFails: Bool

        init(existingRecords: [DNSRecord] = [], listFails: Bool = false) {
            self.existingRecords = existingRecords
            self.listFails = listFails
        }

        func setListFails(_ fails: Bool) { listFails = fails }

        func listRecords(domain: String) async -> Result<[DNSRecord], DomainOperationError> {
            listFails ? .failure(.noToken) : .success(existingRecords)
        }
        func addRecord(
            domain: String, type: String, name: String, content: String, ttl: Int, priority: Int?,
            purpose: String?, sourceDirectory: URL?
        ) async -> Result<Void, DomainOperationError> {
            addedTypes.append(type)
            addedPurposes.append(purpose)
            return .success(())
        }
        func deleteRecord(
            domain: String, recordID: String, type: String?, name: String?, content: String?,
            sourceDirectory: URL?
        ) async -> Result<Void, DomainOperationError> {
            deletedIDs.append(recordID)
            return .success(())
        }
    }

    /// Answers every DKIM question with `status` and no records, so no test asks real DNS.
    private static func lookup(status: Int = 3) -> DKIMLookup {
        DKIMLookup(transport: { request in
            (Data(#"{"Status":\#(status)}"#.utf8),
             HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
    }

    private func tempDirectory() throws -> URL {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return tmp
    }

    // MARK: - Forwarding first

    /// Email Routing with nothing set up yet. `confirm()` stands for the owner opening the link.
    private actor FakeRouting: EmailRoutingProviding {
        private var destinations: [EmailDestination] = []
        private(set) var rules: [EmailRoutingRule] = []
        private var enabled = false
        func confirm() { destinations = destinations.map { EmailDestination(email: $0.email, isVerified: true) } }

        func emailRoutingState(zoneID: String, apiToken: String) async throws -> EmailRoutingState {
            EmailRoutingState(isEnabled: enabled)
        }
        func enableEmailRouting(zoneID: String, apiToken: String) async throws { enabled = true }
        func emailRoutingRules(zoneID: String, apiToken: String) async throws -> [EmailRoutingRule] { rules }
        func addEmailForwardingRule(zoneID: String, address: String, destination: String, apiToken: String) async throws {
            rules.append(EmailRoutingRule(address: address, destinations: [destination], isEnabled: true))
        }
        func emailDestinations(zoneID: String, apiToken: String) async throws -> [EmailDestination] { destinations }
        func addEmailDestination(_ email: String, zoneID: String, apiToken: String) async throws -> EmailDestination {
            let added = EmailDestination(email: email, isVerified: false)
            destinations.append(added)
            return added
        }
    }

    /// Answers the zone lookup and an empty DNS listing; nothing in these tests needs more.
    private static let emptyZone = HTTPCloudflareClient(transport: { request in
        let result = request.url!.path.hasSuffix("/zones")
            ? #"[{"id":"z1","name":"example.com","status":"active"}]"# : "[]"
        return (Data(#"{"success":true,"errors":[],"result":\#(result)}"#.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    })

    @Test func opensOnForwardingUnlessTheSiteHasAMailboxService() {
        func step(_ provider: String?) -> EmailSetupModel.Step {
            EmailSetupModel(
                siteID: "s1", sourceDirectory: URL(fileURLWithPath: "/tmp"), domain: "", currentProvider: provider,
                ops: FakeOps()
            ).step
        }
        for provider in [nil, EmailForwardingSetup.providerID] {
            guard case .forwarding = step(provider) else {
                Issue.record("expected .forwarding for \(provider ?? "no provider")")
                return
            }
        }
        guard case .ecosystem = step("fastmail") else {
            Issue.record("expected .ecosystem for a site that uses Fastmail")
            return
        }
    }

    @Test func choosingAMailboxKeepsTheTypedDomainAndBackReturnsToForwarding() {
        let model = EmailSetupModel(siteID: "s1", sourceDirectory: URL(fileURLWithPath: "/tmp"), domain: "", ops: FakeOps())
        model.forwarding.domain = " example.com "
        model.chooseMailbox()
        guard case .ecosystem = model.step else {
            Issue.record("expected .ecosystem, got \(model.step)")
            return
        }
        #expect(model.domain == "example.com")
        model.back()
        guard case .forwarding = model.step else {
            Issue.record("expected .forwarding, got \(model.step)")
            return
        }
    }

    @Test func forwardingWaitsForTheOwnerToConfirmTheMailbox() async throws {
        let routing = FakeRouting()
        let site = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: site) }
        let config = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: config) }
        let setup = EmailForwardingSetup(
            routing: routing, reader: Self.emptyZone, ops: FakeOps(), tokenProvider: { "tok" })
        let first = EmailForwardingModel(
            sourceDirectory: site, configDirectory: config, domain: "example.com", setup: setup)

        await first.restore()
        first.destination = "not an address"
        first.start()
        #expect(first.phase == .form)
        #expect(first.failure != nil)

        first.destination = "me@icloud.com"
        first.start()
        repeat { await Task.yield() } while first.isRunning
        let request = try EmailForwardingSetup.request(
            name: "hello", domain: "example.com", destination: "me@icloud.com").get()
        #expect(first.phase == .waitingForConfirmation(request))
        #expect(first.failure == nil)

        // The owner closes the sheet. The next one opens at the same step.
        let model = EmailForwardingModel(
            sourceDirectory: site, configDirectory: config, domain: "", setup: setup)
        await model.restore()
        #expect(model.phase == .waitingForConfirmation(request))

        // Check Again before the owner opens the link says so.
        model.start()
        repeat { await Task.yield() } while model.isRunning
        #expect(model.phase == .waitingForConfirmation(request))
        #expect(model.failure != nil)

        await routing.confirm()
        model.start()
        repeat { await Task.yield() } while model.isRunning
        #expect(model.phase == .done(request, needsSPFFix: false))
        #expect(await routing.rules.map(\.address) == ["hello@example.com"])
        #expect(try await SiteConfigStore(configDirectory: config).load().pendingEmailForwarding == nil)
    }

    // MARK: - A separate mailbox

    @Test func mixedEcosystemGoesStraightToDetailsWithFastmailRecommended() {
        let model = EmailSetupModel(siteID: "s1", sourceDirectory: URL(fileURLWithPath: "/tmp"), domain: "", ops: FakeOps())
        model.choose(ecosystem: .mixedOrOther)
        guard case .details = model.step else {
            Issue.record("expected .details, got \(model.step)")
            return
        }
        #expect(model.recommendation?.provider == .fastmail)
        #expect(model.selectedProvider == .fastmail)
    }

    @Test func appleEcosystemAsksTierFirst() {
        let model = EmailSetupModel(siteID: "s1", sourceDirectory: URL(fileURLWithPath: "/tmp"), domain: "", ops: FakeOps())
        model.choose(ecosystem: .apple)
        guard case .appleTier = model.step else {
            Issue.record("expected .appleTier, got \(model.step)")
            return
        }
        model.choose(appleTier: .registeredBusiness)
        #expect(model.recommendation?.provider == .appleBusiness)
        guard case .details = model.step else {
            Issue.record("expected .details, got \(model.step)")
            return
        }
    }

    @Test func buildPlanMergesExistingSPFFromAnotherProvider() async throws {
        let existing = DNSRecord(
            id: "r1", type: "TXT", name: "example.com",
            content: "v=spf1 include:_spf.mx.cloudflare.net ~all", ttl: 1, proxied: false)
        let ops = FakeOps(existingRecords: [existing])
        let model = EmailSetupModel(siteID: "s1", sourceDirectory: try tempDirectory(), domain: "example.com", ops: ops)
        model.choose(ecosystem: .apple)
        model.choose(appleTier: .personal)
        model.dmarcReportEmail = "owner@example.com"
        model.buildPlan()
        repeat { await Task.yield() } while model.isRunning

        guard case .review(let plan, let spfWasMerged) = model.step else {
            Issue.record("expected .review, got \(model.step)")
            return
        }
        #expect(spfWasMerged)
        let spf = plan.records.first { $0.type == "TXT" && $0.name == "@" }
        #expect(spf?.content == "v=spf1 include:icloud.com include:_spf.mx.cloudflare.net ~all")
    }

    @Test func applyRemovesTheOldSPFRecordItMergedFrom() async throws {
        // #2422: the merged record replaces the old one. Cloudflare can return TXT content in quotes.
        let existing = DNSRecord(
            id: "r1", type: "TXT", name: "example.com",
            content: "\"v=spf1 include:_spf.mx.cloudflare.net ~all\"", ttl: 1, proxied: false)
        let ops = FakeOps(existingRecords: [existing])
        let model = EmailSetupModel(
            siteID: "s1", sourceDirectory: try tempDirectory(), domain: "example.com", ops: ops,
            dkimLookup: Self.lookup())
        model.choose(ecosystem: .apple)
        model.choose(appleTier: .personal)
        model.dmarcReportEmail = "owner@example.com"
        model.buildPlan()
        repeat { await Task.yield() } while model.isRunning
        let plan = try #require(model.reviewPlan)
        let spf = plan.records.first { $0.type == "TXT" && $0.name == "@" }
        #expect(spf?.content == "v=spf1 include:icloud.com include:_spf.mx.cloudflare.net ~all")

        model.apply()
        repeat { await Task.yield() } while model.isRunning
        #expect(await ops.deletedIDs == ["r1"])
    }

    /// Apple Business mail servers are pasted, so the reviewed plan has none of its own. The
    /// question about the old servers comes once they are pasted, and apply removes the old
    /// servers only when the owner leaves the answer on (#2423).
    private func appleBusinessModel(_ ops: FakeOps) throws -> EmailSetupModel {
        let model = EmailSetupModel(
            siteID: "s1", sourceDirectory: try tempDirectory(), domain: "example.com", ops: ops,
            dkimLookup: Self.lookup())
        model.choose(ecosystem: .apple)
        model.choose(appleTier: .registeredBusiness)
        model.selectProvider(.appleBusiness)
        model.dmarcReportEmail = "owner@example.com"
        return model
    }

    private static let googleMX = DNSRecord(
        id: "g1", type: "MX", name: "example.com", content: "aspmx.l.google.com", ttl: 1, proxied: false)

    @Test func pastedMailServersBringTheOldServerQuestion() async throws {
        let model = try appleBusinessModel(FakeOps(existingRecords: [Self.googleMX]))
        model.buildPlan()
        repeat { await Task.yield() } while model.isRunning
        #expect(model.reviewPlanWithPastes?.replacedMailServers.isEmpty == true)

        model.providerInputs["mail-server-1"] = "10 mx01.mail.icloud.com"
        #expect(model.reviewPlanWithPastes?.replacedMailServers == [Self.googleMX])
    }

    @Test func pastedMailServersReplaceTheOldOnesOnlyWhenTheOwnerAgrees() async throws {
        for agrees in [true, false] {
            let ops = FakeOps(existingRecords: [Self.googleMX])
            let model = try appleBusinessModel(ops)
            model.buildPlan()
            repeat { await Task.yield() } while model.isRunning
            model.providerInputs["mail-server-1"] = "10 mx01.mail.icloud.com"
            model.providerInputs["mail-server-2"] = "20 mx02.mail.icloud.com"
            model.removeOldMailServers = agrees
            model.apply()
            repeat { await Task.yield() } while model.isRunning
            #expect(await ops.deletedIDs == (agrees ? ["g1"] : []))
        }
    }

    @Test func buildPlanStopsWhenTheDomainCannotBeRead() async throws {
        // Without the zone's records the plan can't merge the SPF record, so it would add a second one.
        let ops = FakeOps(listFails: true)
        let model = EmailSetupModel(siteID: "s1", sourceDirectory: try tempDirectory(), domain: "example.com", ops: ops)
        model.choose(ecosystem: .mixedOrOther)
        model.dmarcReportEmail = "owner@example.com"
        model.buildPlan()
        repeat { await Task.yield() } while model.isRunning
        guard case .details = model.step else {
            Issue.record("expected .details, got \(model.step)")
            return
        }
        #expect(model.couldNotReadDomain)
        #expect(model.reviewPlan == nil)

        await ops.setListFails(false)
        model.buildPlan()
        repeat { await Task.yield() } while model.isRunning
        #expect(!model.couldNotReadDomain)
        #expect(model.reviewPlan != nil)
    }

    @Test func buildPlanLeavesPlanAloneWhenNoExistingSPF() async throws {
        let ops = FakeOps()
        let model = EmailSetupModel(siteID: "s1", sourceDirectory: try tempDirectory(), domain: "example.com", ops: ops)
        model.choose(ecosystem: .mixedOrOther)
        model.dmarcReportEmail = "owner@example.com"
        model.buildPlan()
        repeat { await Task.yield() } while model.isRunning

        guard case .review(_, let spfWasMerged) = model.step else {
            Issue.record("expected .review, got \(model.step)")
            return
        }
        #expect(!spfWasMerged)
    }

    @Test func applyAddsEveryRecordAndReportsResult() async throws {
        let ops = FakeOps()
        let model = EmailSetupModel(
            siteID: "s1", sourceDirectory: try tempDirectory(), domain: "example.com", ops: ops,
            dkimLookup: Self.lookup())
        model.choose(ecosystem: .mixedOrOther)
        model.dmarcReportEmail = "owner@example.com"
        model.buildPlan()
        repeat { await Task.yield() } while model.isRunning

        model.apply()
        repeat { await Task.yield() } while model.isRunning

        guard case .result(let result) = model.step else {
            Issue.record("expected .result, got \(model.step)")
            return
        }
        #expect(result.failures.isEmpty)
        #expect(result.addedCount == (await ops.addedTypes).count)
        #expect((await ops.addedPurposes).allSatisfy { $0 == "email:fastmail" })
    }

    // MARK: - Values from the provider (#2311)

    private static let key = String(repeating: "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA", count: 4)

    private func googleReview(ops: FakeOps, lookup: DKIMLookup? = nil) async throws -> EmailSetupModel {
        let model = EmailSetupModel(
            siteID: "s1", sourceDirectory: try tempDirectory(), domain: "example.com", ops: ops,
            dkimLookup: lookup ?? Self.lookup())
        model.choose(ecosystem: .mixedOrOther)
        model.selectProvider(.googleWorkspace)
        model.dmarcReportEmail = "owner@example.com"
        model.buildPlan()
        repeat { await Task.yield() } while model.isRunning
        return model
    }

    @Test func aPastedKeyIsAddedAsItsOwnRecord() async throws {
        let ops = FakeOps()
        let model = try await googleReview(ops: ops)
        model.providerInputs["signature"] = "v=DKIM1; k=rsa; p=\(Self.key)"
        #expect(model.canApply)
        model.apply()
        repeat { await Task.yield() } while model.isRunning
        guard case .result(let result) = model.step else {
            Issue.record("expected .result, got \(model.step)")
            return
        }
        // 5 MX + SPF + DMARC + the pasted key.
        #expect(result.addedCount == 8)
        #expect(model.unfinishedValues.isEmpty)
        #expect(model.appliedSelectors == ["google"])
    }

    @Test func aBlankValueStaysUnfinishedAndABadOneBlocksApply() async throws {
        let model = try await googleReview(ops: FakeOps())
        model.providerInputs["signature"] = "not a key"
        #expect(model.problem(for: model.reviewPlan!.providerValues[0]) == .notASignatureKey)
        #expect(!model.canApply)
        model.apply()
        guard case .review = model.step else {
            Issue.record("a bad value must not apply, got \(model.step)")
            return
        }
        model.providerInputs["signature"] = "  "
        #expect(model.canApply)
        model.apply()
        repeat { await Task.yield() } while model.isRunning
        #expect(model.unfinishedValues.map(\.id) == ["signature"])
        #expect(model.appliedSelectors.isEmpty)
    }

    @Test func theSignatureIsCheckedAfterApply() async throws {
        let found = DKIMLookup(transport: { request in
            (Data(#"{"Status":0,"Answer":[{"name":"x","type":16,"data":"v=DKIM1; p=MIIB"}]}"#.utf8),
             HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let model = try await googleReview(ops: FakeOps(), lookup: found)
        model.providerInputs["signature"] = Self.key
        model.apply()
        repeat { await Task.yield() } while model.isRunning || model.isCheckingSignature
        #expect(model.signatureCheck == .found)
    }

    @Test func aSecondRunAddsOnlyWhatIsNew() async throws {
        let existing = [
            DNSRecord(id: "1", type: "MX", name: "example.com", content: "aspmx.l.google.com", ttl: 1, proxied: false),
            DNSRecord(id: "2", type: "TXT", name: "example.com", content: "\"v=spf1 include:_spf.google.com ~all\"", ttl: 1, proxied: false),
        ]
        let model = try await googleReview(ops: FakeOps(existingRecords: existing))
        let plan = try #require(model.reviewPlan)
        #expect(!plan.records.contains { $0.type == "MX" && $0.content == "aspmx.l.google.com" })
        #expect(!plan.records.contains { $0.type == "TXT" && $0.name == "@" })
        #expect(plan.records.filter { $0.type == "MX" }.count == 4)
    }

    @Test func aSecondRunDoesntAskForAKeyTheZoneHas() async throws {
        let key = DNSRecord(
            id: "k", type: "TXT", name: "google._domainkey.example.com",
            content: "v=DKIM1; k=rsa; p=\(Self.key)", ttl: 1, proxied: false)
        let ops = FakeOps(existingRecords: [key])
        let model = try await googleReview(ops: ops)
        let plan = try #require(model.reviewPlan)
        #expect(plan.providerValues.isEmpty)
        model.apply()
        repeat { await Task.yield() } while model.isRunning
        // No false "Not finished yet", and the key already there is still checked.
        #expect(model.unfinishedValues.isEmpty)
        #expect(model.appliedSelectors == ["google"])
        // 5 MX + SPF + DMARC; the key is not added again.
        #expect((await ops.addedTypes).count == 7)
    }

    @Test func aSecondRunWithAnotherDMARCAddressKeepsOneDMARCRecord() async throws {
        let dmarc = DNSRecord(
            id: "d", type: "TXT", name: "_dmarc.example.com",
            content: "\"v=DMARC1; p=none; rua=mailto:old@example.com\"", ttl: 1, proxied: false)
        let model = EmailSetupModel(
            siteID: "s1", sourceDirectory: try tempDirectory(), domain: "example.com",
            ops: FakeOps(existingRecords: [dmarc]), dkimLookup: Self.lookup())
        model.choose(ecosystem: .mixedOrOther)
        model.dmarcReportEmail = "new@example.com"
        model.buildPlan()
        repeat { await Task.yield() } while model.isRunning
        let plan = try #require(model.reviewPlan)
        #expect(!plan.records.contains { $0.name == "_dmarc" })
    }

    @Test func aBusinessOutsideTheUSIsOfferedFastmailFirst() {
        // #2381: Apple Business email is US-only.
        let model = EmailSetupModel(siteID: "s1", sourceDirectory: URL(fileURLWithPath: "/tmp"), domain: "", ops: FakeOps())
        model.choose(ecosystem: .apple)
        model.choose(appleTier: .registeredBusinessOutsideUS)
        #expect(model.recommendation?.provider == .fastmail)
        #expect(model.availableProviders.contains(.icloudPlus))
        #expect(!model.availableProviders.contains(.appleBusiness))
    }

    // MARK: Zoho key from Zoho's API (#2380)

    /// Answers Zoho's Mail API by path and mode: one account, one key `zmail` not yet verified.
    private static let zohoTransport: CloudflareTransport = { request in
        let url = request.url!
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let json: String
        if url.path == "/api/accounts" {
            json = #"{"status":{"code":200},"data":[{"zoid":42}]}"#
        } else if body.contains("verifyDkimKey") {
            json = #"{"status":{"code":200},"data":{"dkimstatus":true}}"#
        } else if body.contains("makeDkimDefault") {
            json = #"{"status":{"code":200}}"#
        } else {
            json = #"{"status":{"code":200},"data":{"dkimDetailList":[{"dkimId":"7","selector":"zmail","publicKey":"v=DKIM1; k=rsa; p=\#(key)","isVerified":false,"isDefault":true}]}}"#
        }
        return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    private func zohoReview(lookup: DKIMLookup? = nil) async throws -> EmailSetupModel {
        let store = InMemorySecretStore()
        try store.writeZohoCredential(.init(
            accessToken: "at", refreshToken: "rt", expiresAt: Date().addingTimeInterval(3600), region: .us))
        let zoho = ZohoEmailSetup(
            signIn: ZohoDeviceSignIn(proxy: URL(string: "https://zoho.example.test")!, transport: Self.zohoTransport),
            store: store, transport: Self.zohoTransport)
        let model = EmailSetupModel(
            siteID: "s1", sourceDirectory: try tempDirectory(), domain: "example.com", ops: FakeOps(),
            dkimLookup: lookup ?? Self.lookup(), zoho: zoho)
        model.choose(ecosystem: .mixedOrOther)
        model.selectProvider(.zohoMail)
        model.dmarcReportEmail = "owner@example.com"
        model.buildPlan()
        repeat { await Task.yield() } while model.isRunning
        return model
    }

    private func waitForZohoKey(_ model: EmailSetupModel) async {
        for _ in 0..<10_000 {
            switch model.zohoKeyStep {
            case .filled, .failed: return
            default: await Task.yield()
            }
        }
    }

    @Test func withoutTheZohoProxyThereIsNoGetItFromZohoButton() async throws {
        let model = EmailSetupModel(
            siteID: "s1", sourceDirectory: try tempDirectory(), domain: "example.com", ops: FakeOps(),
            dkimLookup: Self.lookup(), zoho: nil)
        model.choose(ecosystem: .mixedOrOther)
        model.selectProvider(.zohoMail)
        model.dmarcReportEmail = "owner@example.com"
        model.buildPlan()
        repeat { await Task.yield() } while model.isRunning
        #expect(!model.canGetKeyFromZoho)
    }

    @Test func getItFromZohoFillsTheKeyAndItsName() async throws {
        let model = try await zohoReview()
        #expect(model.canGetKeyFromZoho)
        model.getKeyFromZoho()
        await waitForZohoKey(model)
        #expect(model.zohoKeyStep == .filled)
        #expect(model.selectorInput == "zmail")
        #expect(model.providerInputs["signature"] == "v=DKIM1; k=rsa; p=\(Self.key)")
        #expect(model.canApply)
    }

    @Test func onceTheRecordAnswersZohoSignsWithTheKey() async throws {
        let found = DKIMLookup(transport: { request in
            (Data(#"{"Status":0,"Answer":[{"name":"x","type":16,"data":"v=DKIM1; p=MIIB"}]}"#.utf8),
             HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let model = try await zohoReview(lookup: found)
        model.getKeyFromZoho()
        await waitForZohoKey(model)
        model.apply()
        for _ in 0..<10_000 {
            guard model.isRunning || model.isCheckingSignature || model.zohoFinish == nil else { break }
            await Task.yield()
        }
        #expect(model.appliedSelectors == ["zmail"])
        #expect(model.zohoFinish == .success(true))
    }

    /// Counts requests by path; answers the device flow and Zoho Mail as `answer` says.
    private final class ZohoServer: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]
        let answer: @Sendable (String) -> (Int, String)
        init(_ answer: @escaping @Sendable (String) -> (Int, String)) { self.answer = answer }
        func count(_ path: String) -> Int { lock.withLock { counts[path] ?? 0 } }
        var transport: CloudflareTransport {
            { request in
                let path = request.url!.path
                self.lock.withLock { self.counts[path, default: 0] += 1 }
                let (status, json) = self.answer(path)
                return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
        }
    }

    private static let deviceCode = #"{"user_code":"ABCD","device_code":"d","verification_url":"https://accounts.zoho.com/x","interval":5000,"expires_in":60000}"#

    private func signedOutZohoReview(_ server: ZohoServer) async throws -> EmailSetupModel {
        let zoho = ZohoEmailSetup(
            signIn: ZohoDeviceSignIn(
                proxy: URL(string: "https://zoho.example.test")!, transport: server.transport,
                sleep: { _ in await Task.yield() }),
            store: InMemorySecretStore(), transport: server.transport)
        let model = EmailSetupModel(
            siteID: "s1", sourceDirectory: try tempDirectory(), domain: "example.com", ops: FakeOps(),
            dkimLookup: Self.lookup(), zoho: zoho)
        model.choose(ecosystem: .mixedOrOther)
        model.selectProvider(.zohoMail)
        model.dmarcReportEmail = "owner@example.com"
        model.buildPlan()
        repeat { await Task.yield() } while model.isRunning
        return model
    }

    @Test func aFreshSignInZohoRefusesIsNotRetried() async throws {
        // #2413 review: the owner must not be asked to approve a second code for nothing.
        let server = ZohoServer { path in
            switch path {
            case "/device/code": return (200, Self.deviceCode)
            case "/device/token": return (200, #"{"access_token":"at","expires_in":3600}"#)
            default: return (401, #"{"status":{"code":401}}"#)
            }
        }
        let model = try await signedOutZohoReview(server)
        model.getKeyFromZoho()
        await waitForZohoKey(model)
        #expect(model.zohoKeyStep == .failed(.notAllowed))
        #expect(server.count("/device/code") == 1)
    }

    @Test func cancelStopsWaitingForApproval() async throws {
        let server = ZohoServer { path in
            path == "/device/code" ? (200, Self.deviceCode) : (400, #"{"error":"authorization_pending"}"#)
        }
        let model = try await signedOutZohoReview(server)
        model.getKeyFromZoho()
        for _ in 0..<10_000 {
            if case .approve = model.zohoKeyStep { break }
            await Task.yield()
        }
        guard case .approve = model.zohoKeyStep else {
            Issue.record("expected .approve, got \(model.zohoKeyStep)")
            return
        }
        model.cancelZoho()
        for _ in 0..<100 { await Task.yield() }
        #expect(model.zohoKeyStep == .idle)
        #expect(model.canGetKeyFromZoho)
    }
}
