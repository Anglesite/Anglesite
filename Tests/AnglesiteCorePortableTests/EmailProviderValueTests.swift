import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

/// #2311: provider-issued email values the owner pastes once, and the DKIM check after.
@Suite struct EmailProviderValueTests {
    static let key = String(repeating: "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA", count: 4)
    static let google = EmailProviderValue(
        id: "signature", kind: .signatureKey(selector: "google"), title: "", whereToFind: "")
    static let zoho = EmailProviderValue(
        id: "signature", kind: .signatureKey(selector: nil), title: "", whereToFind: "")
    static let proton1 = EmailProviderValue(
        id: "signature-1", kind: .signatureHost(name: "protonmail._domainkey"), title: "", whereToFind: "")
    static let protonVerify = EmailProviderValue(
        id: "verification", kind: .verification(prefix: "protonmail-verification="), title: "", whereToFind: "")

    // MARK: Signature keys

    @Test func fullDKIMValueBecomesATXTRecordAtTheSelector() throws {
        let record = try Self.google.record(for: "v=DKIM1; k=rsa; p=\(Self.key)").get()
        #expect(record == .init(type: "TXT", name: "google._domainkey", content: "v=DKIM1; k=rsa; p=\(Self.key)"))
    }

    @Test func aBareKeyIsWrapped() throws {
        let record = try Self.google.record(for: "  \(Self.key)\n").get()
        #expect(record.content == "v=DKIM1; k=rsa; p=\(Self.key)")
    }

    @Test func quotedSplitStringsAreJoined() throws {
        let half = Self.key.count / 2
        let pasted = "\"v=DKIM1; k=rsa; p=\(Self.key.prefix(half))\" \"\(Self.key.dropFirst(half))\""
        #expect(try Self.google.record(for: pasted).get().content == "v=DKIM1; k=rsa; p=\(Self.key)")
    }

    @Test func aPastedRowKeepsOnlyTheValue() throws {
        let record = try Self.google.record(for: "google._domainkey  TXT  v=DKIM1; k=rsa; p=\(Self.key)").get()
        #expect(record.content == "v=DKIM1; k=rsa; p=\(Self.key)")
    }

    @Test(arguments: ["", "hello", "v=DKIM1; k=rsa; p=", "v=DKIM1; k=rsa; p=short", "zoho-verification=zb123"])
    func notAKeyIsRefused(input: String) {
        #expect(Self.google.record(for: input) == .failure(.notASignatureKey))
    }

    @Test func zohoTakesTheOwnersSelector() throws {
        let record = try Self.zoho.record(for: Self.key, selector: " Zmail._domainkey ").get()
        #expect(record.name == "zmail._domainkey")
        #expect(Self.zoho.record(for: Self.key, selector: "") == .failure(.notASelector))
        #expect(Self.zoho.record(for: Self.key, selector: "two words") == .failure(.notASelector))
    }

    // MARK: Signature hosts

    @Test func aHostNameBecomesACNAME() throws {
        let host = "protonmail.domainkey.dabc123.domains.proton.ch"
        #expect(try Self.proton1.record(for: host + ".").get()
            == .init(type: "CNAME", name: "protonmail._domainkey", content: host))
        // The whole dashboard row pasted: the last part is the target.
        #expect(try Self.proton1.record(for: "protonmail._domainkey CNAME \(host)").get().content == host)
    }

    @Test(arguments: ["", "proton.ch", "not a host", "bad_.-host.example.com", "https://proton.me/x"])
    func notAHostIsRefused(input: String) {
        #expect(Self.proton1.record(for: input) == .failure(.notAHostName))
    }

    // MARK: Verification

    @Test func verificationBecomesAnApexTXT() throws {
        #expect(try Self.protonVerify.record(for: "\"protonmail-verification=abc123def\"").get()
            == .init(type: "TXT", name: "@", content: "protonmail-verification=abc123def"))
    }

    @Test func verificationChecksTheProvidersPrefix() {
        #expect(Self.protonVerify.record(for: "zoho-verification=zb12345678")
            == .failure(.wrongPrefix(expected: "protonmail-verification=")))
        #expect(Self.protonVerify.record(for: "protonmail verification") == .failure(.notAToken))
    }

    @Test func verificationWithoutAKnownPrefixTakesAnyToken() throws {
        let apple = EmailProviderValue(id: "v", kind: .verification(prefix: nil), title: "", whereToFind: "")
        #expect(try apple.record(for: "apple-domain=AbCdEf123").get().content == "apple-domain=AbCdEf123")
    }

    // MARK: Plans

    @Test func everyProviderExceptFastmailAsksForValues() {
        for provider in EmailSetupPlanner.Provider.allCases {
            let plan = EmailSetupPlanner.dnsPlan(for: provider, domain: "example.com", dmarcReportEmail: "o@example.com")
            #expect(plan.providerValues.isEmpty == (provider == .fastmail), "\(provider)")
            #expect(Set(plan.providerValues.map(\.id)).count == plan.providerValues.count, "ids are unique: \(provider)")
        }
    }

    @Test func iCloudSignatureRecordIsBuiltFromTheDomain() {
        let plan = EmailSetupPlanner.dnsPlan(for: .icloudPlus, domain: "example.com", dmarcReportEmail: "o@example.com")
        #expect(plan.records.contains(.init(
            type: "CNAME", name: "sig1._domainkey", content: "sig1.dkim.example.com.at.icloudmailadmin.com")))
        #expect(!plan.providerValues.contains { $0.isSignature })
    }

    @Test func protonAsksForThreeSignatureHostsAndVerification() {
        let plan = EmailSetupPlanner.dnsPlan(for: .protonMail, domain: "example.com", dmarcReportEmail: "o@example.com")
        #expect(plan.providerValues.compactMap {
            if case .signatureHost(let name) = $0.kind { return name } else { return nil }
        } == ["protonmail._domainkey", "protonmail2._domainkey", "protonmail3._domainkey"])
        #expect(plan.providerValues.contains { $0.kind == .verification(prefix: "protonmail-verification=") })
    }

    @Test func addingKeepsTheProviderValues() {
        let plan = EmailSetupPlanner.dnsPlan(for: .zohoMail, domain: "example.com", dmarcReportEmail: "o@example.com")
        let extra = EmailSetupPlanner.RecordTemplate(type: "TXT", name: "@", content: "zoho-verification=zb1")
        let added = plan.adding([extra])
        #expect(added.records == plan.records + [extra])
        #expect(added.providerValues == plan.providerValues)
    }

    @Test func removingExistingDropsOnlyRecordsTheZoneHas() {
        let plan = EmailSetupPlanner.dnsPlan(for: .fastmail, domain: "example.com", dmarcReportEmail: "o@example.com")
        let existing = [
            DNSRecord(id: "1", type: "MX", name: "example.com", content: "IN1-SMTP.messagingengine.com.", ttl: 1, proxied: false),
            DNSRecord(id: "2", type: "CNAME", name: "fm1._domainkey.example.com", content: "fm1.example.com.dkim.fmhosted.com", ttl: 1, proxied: false),
            DNSRecord(id: "3", type: "TXT", name: "_dmarc.example.com", content: "\"v=DMARC1; p=none; rua=mailto:o@example.com\"", ttl: 1, proxied: false),
            // Same name, other value: still added.
            DNSRecord(id: "4", type: "CNAME", name: "fm2._domainkey.example.com", content: "elsewhere.example.net", ttl: 1, proxied: false),
        ]
        let left = EmailSetupPlanner.removingExisting(existing, from: plan, domain: "example.com")
        #expect(left.records.count == plan.records.count - 3)
        #expect(!left.records.contains { $0.name == "fm1._domainkey" || $0.name == "_dmarc" })
        #expect(left.records.contains { $0.name == "fm2._domainkey" })
        #expect(left.records.filter { $0.type == "MX" }.map(\.content) == ["in2-smtp.messagingengine.com"])
        #expect(EmailSetupPlanner.removingExisting([], from: plan, domain: "example.com") == plan)
    }

    // MARK: DKIM lookup

    static func lookup(_ answers: [String: (Int, String)]) -> (DKIMLookup, @Sendable () -> [String]) {
        final class Log: @unchecked Sendable {
            let lock = NSLock()
            var names: [String] = []
        }
        let log = Log()
        let lookup = DKIMLookup(transport: { request in
            let name = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "name" }?.value ?? ""
            log.lock.withLock { log.names.append(name) }
            guard let (status, body) = answers[name] else { throw URLError(.notConnectedToInternet) }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        })
        return (lookup, { log.lock.withLock { log.names } })
    }

    static func txtAnswer(_ data: String) -> String {
        #"{"Status":0,"Answer":[{"name":"x","type":5,"data":"target."},{"name":"y","type":16,"data":"\#(data)"}]}"#
    }

    @Test func lookupFindsAKeyBehindACNAME() async {
        let (lookup, names) = Self.lookup([
            "sig1._domainkey.example.com": (200, Self.txtAnswer(#"\"v=DKIM1; k=rsa; p=MIIB\""#)),
        ])
        #expect(await lookup.check(selector: "sig1", domain: "example.com") == .found)
        #expect(names() == ["sig1._domainkey.example.com"])
    }

    @Test func lookupReportsNotYetForMissingOrEmptyKeys() async {
        let (lookup, _) = Self.lookup([
            "a._domainkey.example.com": (200, #"{"Status":3}"#),
            "b._domainkey.example.com": (200, Self.txtAnswer("v=DKIM1; p=")),
        ])
        #expect(await lookup.check(selector: "a", domain: "example.com") == .notYet)
        #expect(await lookup.check(selector: "b", domain: "example.com") == .notYet)
    }

    @Test func lookupCantCheckOfflineOrOnAResolverError() async {
        let (lookup, _) = Self.lookup(["s._domainkey.example.com": (200, #"{"Status":2}"#)])
        #expect(await lookup.check(selector: "s", domain: "example.com") == .couldNotCheck)
        #expect(await lookup.check(selector: "offline", domain: "example.com") == .couldNotCheck)
    }

    @Test func allSelectorsMustAnswer() async {
        let (lookup, _) = Self.lookup([
            "fm1._domainkey.example.com": (200, Self.txtAnswer("v=DKIM1; k=rsa; p=MIIB")),
            "fm2._domainkey.example.com": (200, #"{"Status":3}"#),
        ])
        #expect(await lookup.check(selectors: ["fm1"], domain: "example.com") == .found)
        #expect(await lookup.check(selectors: ["fm1", "fm2"], domain: "example.com") == .notYet)
        #expect(await lookup.check(selectors: [], domain: "example.com") == .notYet)
    }

    @Test func selectorsComeFromTheSignatureRecordNames() {
        let plan = EmailSetupPlanner.dnsPlan(for: .fastmail, domain: "example.com", dmarcReportEmail: "o@example.com")
        #expect(DKIMLookup.selectors(in: plan.records) == ["fm1", "fm2", "fm3"])
    }
}
