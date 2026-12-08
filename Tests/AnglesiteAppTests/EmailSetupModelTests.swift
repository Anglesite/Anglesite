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

        init(existingRecords: [DNSRecord] = []) {
            self.existingRecords = existingRecords
        }

        func listRecords(domain: String) async -> Result<[DNSRecord], DomainOperationError> {
            .success(existingRecords)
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
        ) async -> Result<Void, DomainOperationError> { .success(()) }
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
        for _ in 0..<10_000 where model.isRunning || model.isCheckingSignature || model.zohoSigning == nil {
            await Task.yield()
        }
        #expect(model.appliedSelectors == ["zmail"])
        #expect(model.zohoSigning == true)
    }
}
