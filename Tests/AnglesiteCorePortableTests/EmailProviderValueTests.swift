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
        id: "signature", kind: .signatureKey(selector: "google"))
    static let zoho = EmailProviderValue(
        id: "signature", kind: .signatureKey(selector: nil))
    static let proton1 = EmailProviderValue(
        id: "signature-1", kind: .signatureHost(name: "protonmail._domainkey"))
    static let protonVerify = EmailProviderValue(
        id: "verification", kind: .verification(prefix: "protonmail-verification="))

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

    @Test func aStrayQuoteIsDropped() throws {
        #expect(try Self.google.record(for: Self.key + "\"").get().content == "v=DKIM1; k=rsa; p=\(Self.key)")
        #expect(try Self.google.record(for: "\"" + Self.key).get().content == "v=DKIM1; k=rsa; p=\(Self.key)")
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
        let apple = EmailProviderValue(id: "v", kind: .verification(prefix: nil))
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
            // Same name, other value: a CNAME can't share its name, so it isn't added either.
            DNSRecord(id: "4", type: "CNAME", name: "fm2._domainkey.example.com", content: "elsewhere.example.net", ttl: 1, proxied: false),
        ]
        let left = EmailSetupPlanner.removingExisting(existing, from: plan, domain: "example.com")
        #expect(left.records.count == plan.records.count - 4)
        #expect(!left.records.contains { $0.name == "fm1._domainkey" || $0.name == "_dmarc" })
        #expect(!left.records.contains { $0.name == "fm2._domainkey" })
        #expect(left.records.contains { $0.name == "fm3._domainkey" })
        #expect(left.records.filter { $0.type == "MX" }.map(\.content) == ["in2-smtp.messagingengine.com"])
        #expect(EmailSetupPlanner.removingExisting([], from: plan, domain: "example.com") == plan)
    }

    static func zone(_ type: String, _ name: String, _ content: String, comment: String? = nil) -> DNSRecord {
        DNSRecord(id: UUID().uuidString, type: type, name: name, content: content, ttl: 1, proxied: false, comment: comment)
    }

    @Test func aDMARCRecordWithAnotherAddressIsNotAddedTwice() {
        let plan = EmailSetupPlanner.dnsPlan(for: .fastmail, domain: "example.com", dmarcReportEmail: "new@example.com")
        let left = EmailSetupPlanner.removingExisting(
            [Self.zone("TXT", "_dmarc.example.com", "\"v=DMARC1; p=none; rua=mailto:old@example.com\"")],
            from: plan, domain: "example.com")
        #expect(!left.records.contains { $0.name == "_dmarc" })
    }

    @Test func aCNAMENameThatIsTakenIsNotAddedAgain() {
        let plan = EmailSetupPlanner.dnsPlan(for: .icloudPlus, domain: "example.com", dmarcReportEmail: "o@example.com")
        let left = EmailSetupPlanner.removingExisting(
            [Self.zone("CNAME", "sig1._domainkey.example.com", "sig1.dkim.example.com.at.icloudmailadmin.com.")],
            from: plan, domain: "example.com")
        #expect(!left.records.contains { $0.type == "CNAME" })
        let handMade = EmailSetupPlanner.removingExisting(
            [Self.zone("TXT", "sig1._domainkey.example.com", "v=DKIM1; p=abc")], from: plan, domain: "example.com")
        #expect(!handMade.records.contains { $0.type == "CNAME" })
    }

    @Test func valuesTheZoneHasAreNotAskedForAgain() {
        let google = EmailSetupPlanner.dnsPlan(for: .googleWorkspace, domain: "example.com", dmarcReportEmail: "o@example.com")
        let key = Self.zone("TXT", "google._domainkey.example.com", "v=DKIM1; k=rsa; p=\(Self.key)")
        #expect(EmailSetupPlanner.removingExisting([key], from: google, domain: "example.com").providerValues.isEmpty)
        #expect(EmailSetupPlanner.removingExisting([], from: google, domain: "example.com").providerValues.count == 1)

        let proton = EmailSetupPlanner.dnsPlan(for: .protonMail, domain: "example.com", dmarcReportEmail: "o@example.com")
        let protonLeft = EmailSetupPlanner.removingExisting([
            Self.zone("TXT", "example.com", "\"protonmail-verification=abc123def\""),
            Self.zone("CNAME", "protonmail._domainkey.example.com", "x.domains.proton.ch"),
        ], from: proton, domain: "example.com")
        #expect(protonLeft.providerValues.map(\.id) == ["signature-2", "signature-3"])
    }

    @Test func valuesWithoutAFixedShapeCountOnlyWhenAnglesiteAddedThem() {
        let icloud = EmailSetupPlanner.dnsPlan(for: .icloudPlus, domain: "example.com", dmarcReportEmail: "o@example.com")
        let ours = Self.zone("TXT", "example.com", "apple-domain=AbCd1234", comment: "anglesite:email:icloud-plus")
        let other = Self.zone("TXT", "example.com", "google-site-verification=xyz12345")
        let spf = Self.zone("TXT", "example.com", "v=spf1 include:icloud.com ~all", comment: "anglesite:email:icloud-plus")
        #expect(EmailSetupPlanner.removingExisting([ours], from: icloud, domain: "example.com").providerValues.isEmpty)
        #expect(EmailSetupPlanner.removingExisting([other, spf], from: icloud, domain: "example.com").providerValues.count == 1)

        let zoho = EmailSetupPlanner.dnsPlan(for: .zohoMail, domain: "example.com", dmarcReportEmail: "o@example.com")
        let zohoKey = Self.zone("TXT", "zmail._domainkey.example.com", "v=DKIM1; p=abc", comment: "anglesite:email:zoho-mail")
        #expect(EmailSetupPlanner.removingExisting([zohoKey], from: zoho, domain: "example.com").providerValues.map(\.id)
            == ["verification"])
    }

    @Test func selectorsComeFromTheValueKind() {
        #expect(Self.google.selector == "google")
        #expect(Self.proton1.selector == "protonmail")
        #expect(Self.zoho.selector == nil)
        #expect(Self.protonVerify.selector == nil)
    }

    // MARK: Apple Business values (#2381)

    static let mx1 = EmailProviderValue(id: "mail-server-1", kind: .mailServer(priority: 10))
    static let mx2 = EmailProviderValue(id: "mail-server-2", kind: .mailServer(priority: 20))
    static let appleSignature = EmailProviderValue(id: "signature", kind: .signatureHost(name: nil))
    static let spf = EmailProviderValue(id: "sender-policy", kind: .senderPolicy)

    @Test func aMailServerBecomesAnMXAtTheApex() throws {
        #expect(try Self.mx1.record(for: "10 mx01.mail.icloud.com.").get()
            == .init(type: "MX", name: "@", content: "mx01.mail.icloud.com", priority: 10))
        #expect(Self.mx1.record(for: "icloud") == .failure(.notAHostName))
    }

    @Test func thePastedPriorityWinsOverThePlans() throws {
        // #2401 review: iCloud+ uses 10 for both servers, so Apple Business may too.
        #expect(try Self.mx2.record(for: "10 mx02.mail.icloud.com").get().priority == 10)
        #expect(try Self.mx2.record(for: "MX\t5 mx02.mail.icloud.com.").get().priority == 5)
        #expect(try Self.mx2.record(for: "mx02.mail.icloud.com").get().priority == 20)
        #expect(try Self.mx2.record(for: "99999 mx02.mail.icloud.com").get().priority == 20)
    }

    @Test func aSignatureHostCanTakeItsNameFromTheOwner() throws {
        #expect(Self.appleSignature.needsName && Self.zoho.needsName && !Self.google.needsName)
        let host = "sig1.dkim.example.com.at.icloudmailadmin.com"
        #expect(try Self.appleSignature.record(for: host, selector: "sig1._domainkey.example.com").get()
            == .init(type: "CNAME", name: "sig1._domainkey", content: host))
        #expect(Self.appleSignature.record(for: host, selector: "") == .failure(.notASelector))
        #expect(Self.appleSignature.selector == nil)
    }

    @Test func aSenderPolicyMustBeSPF() throws {
        #expect(try Self.spf.record(for: "\"v=spf1  include:icloud.com ~all\"").get()
            == .init(type: "TXT", name: "@", content: "v=spf1 include:icloud.com ~all"))
        #expect(Self.spf.record(for: "include:icloud.com") == .failure(.notASenderPolicy))
        #expect(Self.spf.record(for: "v=spf1") == .failure(.notASenderPolicy))
        #expect(!Self.spf.isSignature && !Self.mx1.isSignature && Self.appleSignature.isSignature)
    }

    @Test func appleBusinessValuesCountOnlyWhenAnglesiteAddedThem() {
        let ours = "anglesite:email:apple-business"
        let zone = [
            Self.zone("MX", "example.com", "mx01.mail.icloud.com", comment: ours),
            Self.zone("MX", "example.com", "old.mailhost.example", comment: "anglesite:email:fastmail"),
            Self.zone("TXT", "example.com", "v=spf1 include:icloud.com ~all", comment: ours),
            Self.zone("CNAME", "sig1._domainkey.example.com", "sig1.dkim.example.com.at.icloudmailadmin.com", comment: ours),
        ]
        let set = { (value: EmailProviderValue) in value.isSet(in: zone, domain: "example.com", purpose: "email:apple-business") }
        #expect(!set(Self.mx1) && !set(Self.mx2), "one server doesn't finish the pair; an earlier provider's MX doesn't count")
        #expect(set(Self.spf))
        #expect(set(Self.appleSignature))
        #expect(!Self.spf.isSet(in: [Self.zone("TXT", "example.com", "v=spf1 include:icloud.com ~all")],
                                domain: "example.com", purpose: "email:apple-business"))
    }

    @Test func theMailServersAreSetAsAPair() {
        // #2401 review: a first run with only server 2 must ask for both again, not for server 2.
        let ours = "anglesite:email:apple-business"
        let one = [Self.zone("MX", "example.com", "mx02.mail.icloud.com", comment: ours)]
        let two = one + [Self.zone("MX", "example.com", "mx01.mail.icloud.com", comment: ours)]
        for value in [Self.mx1, Self.mx2] {
            #expect(!value.isSet(in: one, domain: "example.com", purpose: "email:apple-business"))
            #expect(value.isSet(in: two, domain: "example.com", purpose: "email:apple-business"))
        }
    }

    // MARK: Pasted SPF merge (#2401 review)

    @Test func aPastedSPFJoinsTheZonesSPF() {
        let existing = [Self.zone("TXT", "example.com", "\"v=spf1 include:_spf.example.net ~all\"")]
        let pasted = [EmailSetupPlanner.RecordTemplate(type: "TXT", name: "@", content: "v=spf1 include:icloud.com -all")]
        let merged = EmailSetupPlanner.reconcilingPastedSPF(pasted, existing: existing, domain: "example.com")
        #expect(merged == [.init(type: "TXT", name: "@", content: "v=spf1 include:_spf.example.net include:icloud.com ~all")])
    }

    @Test func aPastedSPFWithNoZoneSPFIsUsedAsIs() {
        let pasted = [EmailSetupPlanner.RecordTemplate(type: "TXT", name: "@", content: "v=spf1 include:icloud.com ~all")]
        #expect(EmailSetupPlanner.reconcilingPastedSPF(pasted, existing: [], domain: "example.com") == pasted)
    }

    @Test func mergingSkipsWhatTheRecordHasAndKeepsOtherRecords() {
        #expect(EmailSetupPlanner.mergedSPF(existing: "v=spf1 include:icloud.com mx ~all", policy: "v=spf1 include:icloud.com redirect=x.example")
            == "v=spf1 include:icloud.com mx ~all")
        let cname = EmailSetupPlanner.RecordTemplate(type: "CNAME", name: "sig1._domainkey", content: "a.b.c")
        #expect(EmailSetupPlanner.reconcilingPastedSPF([cname], existing: [], domain: "example.com") == [cname])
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
