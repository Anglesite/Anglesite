import Testing
import Foundation
@testable import AnglesiteCore

@Suite struct EmailSetupPlannerTests {
    // MARK: - Decision tree

    @Test func applePersonalRoutesToICloudPlus() {
        let rec = EmailSetupPlanner.recommend(ecosystem: .apple, appleTier: .personal)
        #expect(rec.provider == .icloudPlus)
        #expect(rec.alternatives.isEmpty)
    }

    @Test func aUSBusinessRoutesToAppleBusiness() {
        let rec = EmailSetupPlanner.recommend(ecosystem: .apple, appleTier: .registeredBusiness)
        #expect(rec.provider == .appleBusiness)
        #expect(rec.alternatives == [.icloudPlus])
    }

    @Test func aBusinessOutsideTheUSRoutesToFastmail() {
        // #2381: Apple Business email is offered only to businesses based in the US. The iCloud
        // terms describe iCloud as for personal use, so iCloud+ is an alternative only.
        let rec = EmailSetupPlanner.recommend(ecosystem: .apple, appleTier: .registeredBusinessOutsideUS)
        #expect(rec.provider == .fastmail)
        #expect(rec.alternatives.first == .icloudPlus)
        #expect(!rec.alternatives.contains(.appleBusiness))
    }

    @Test func mixedEcosystemRecommendsFastmailWithAlternatives() {
        let rec = EmailSetupPlanner.recommend(ecosystem: .mixedOrOther)
        #expect(rec.provider == .fastmail)
        #expect(rec.alternatives == [.googleWorkspace, .protonMail, .zohoMail])
    }

    // MARK: - DNS plans

    @Test func iCloudPlusUsesItsDocumentedMXAndSPF() {
        let personal = EmailSetupPlanner.dnsPlan(for: .icloudPlus, domain: "example.com", dmarcReportEmail: "me@example.com")
        #expect(personal.records.filter { $0.type == "MX" }.map(\.content)
            == ["mx01.mail.icloud.com", "mx02.mail.icloud.com"])
        #expect(personal.records.contains(
            EmailSetupPlanner.RecordTemplate(type: "TXT", name: "@", content: "v=spf1 include:icloud.com ~all")))
    }

    @Test func appleAddsItsSignatureRecordAndAsksOnlyForVerification() {
        let plan = EmailSetupPlanner.dnsPlan(for: .icloudPlus, domain: "example.com", dmarcReportEmail: "me@example.com")
        // #2311: Apple's DKIM CNAME follows from the domain, so only the verification token is pasted.
        #expect(plan.records.contains(EmailSetupPlanner.RecordTemplate(
            type: "CNAME", name: "sig1._domainkey", content: "sig1.dkim.example.com.at.icloudmailadmin.com")))
        #expect(plan.providerValues.map(\.kind) == [.verification(prefix: nil)])
    }

    @Test func appleBusinessAsksForEveryValueBecauseAppleDoesntPublishThem() {
        // #2381: no hard-coded iCloud values; the owner pastes Apple Business's five values.
        let business = EmailSetupPlanner.dnsPlan(for: .appleBusiness, domain: "example.com", dmarcReportEmail: "me@example.com")
        #expect(business.records.isEmpty)
        #expect(business.providerValues.map(\.kind) == [
            .verification(prefix: "apple-domain-verification="),
            .mailServer(priority: 10), .mailServer(priority: 20),
            .signatureHost(name: nil), .senderPolicy,
        ])
        #expect(EmailSetupPlanner.Provider.appleBusiness.displayName == "Apple Business")
    }

    @Test func fastmailPlanIsFullyPrefillable() {
        let plan = EmailSetupPlanner.dnsPlan(for: .fastmail, domain: "example.com", dmarcReportEmail: "owner@example.com")
        // Fastmail's DKIM CNAMEs are derivable from the domain — nothing to paste at all.
        #expect(plan.providerValues.isEmpty)
        let dkim = plan.records.filter { $0.type == "CNAME" }
        #expect(dkim.map(\.name) == ["fm1._domainkey", "fm2._domainkey", "fm3._domainkey"])
        #expect(dkim.first?.content == "fm1.example.com.dkim.fmhosted.com")
        #expect(plan.records.contains(EmailSetupPlanner.RecordTemplate(
            type: "TXT", name: "_dmarc", content: "v=DMARC1; p=none; rua=mailto:owner@example.com")))
    }

    @Test func googlePlanHasFiveMXRecordsWithDocPriorities() {
        let plan = EmailSetupPlanner.dnsPlan(for: .googleWorkspace, domain: "example.com", dmarcReportEmail: "o@example.com")
        let mx = plan.records.filter { $0.type == "MX" }
        #expect(mx.count == 5)
        #expect(mx.map { $0.priority } == [1, 5, 5, 10, 10])
        // DKIM is account-generated: the owner pastes the key, Anglesite adds it at google._domainkey.
        #expect(plan.providerValues.map(\.kind) == [.signatureKey(selector: "google")])
    }

    @Test func protonUsesQuarantineDMARC() {
        let plan = EmailSetupPlanner.dnsPlan(for: .protonMail, domain: "example.com", dmarcReportEmail: "o@example.com")
        let dmarc = plan.records.first { $0.name == "_dmarc" }
        #expect(dmarc?.content == "v=DMARC1; p=quarantine; rua=mailto:o@example.com")
    }

    @Test func zohoPlanMatchesReferenceTable() {
        let plan = EmailSetupPlanner.dnsPlan(for: .zohoMail, domain: "example.com", dmarcReportEmail: "o@example.com")
        let mx = plan.records.filter { $0.type == "MX" }
        #expect(mx.map(\.content) == ["mx.zoho.com", "mx2.zoho.com", "mx3.zoho.com"])
        #expect(mx.map { $0.priority } == [10, 20, 50])
    }

    @Test func emailRecordsAreNeverProxied() {
        for provider in EmailSetupPlanner.Provider.allCases {
            let plan = EmailSetupPlanner.dnsPlan(for: provider, domain: "example.com", dmarcReportEmail: "o@example.com")
            #expect(plan.records.allSatisfy { !$0.proxied }, "email records must bypass the proxy (\(provider))")
        }
    }

    // MARK: - SPF merge

    @Test func spfMergeCreatesFreshRecordWhenNoneExists() {
        #expect(EmailSetupPlanner.mergedSPF(existing: nil, adding: "include:icloud.com")
            == "v=spf1 include:icloud.com ~all")
        #expect(EmailSetupPlanner.mergedSPF(existing: "  ", adding: "include:icloud.com")
            == "v=spf1 include:icloud.com ~all")
    }

    @Test func spfMergeInsertsIntoExistingRecord() {
        // The skill's own example: merging iCloud into an existing Cloudflare SPF.
        let merged = EmailSetupPlanner.mergedSPF(
            existing: "v=spf1 include:_spf.mx.cloudflare.net ~all",
            adding: "include:icloud.com")
        #expect(merged == "v=spf1 include:icloud.com include:_spf.mx.cloudflare.net ~all")
    }

    @Test func spfMergeIsIdempotent() {
        let existing = "v=spf1 include:icloud.com ~all"
        #expect(EmailSetupPlanner.mergedSPF(existing: existing, adding: "include:icloud.com") == existing)
    }

    @Test func spfMergeIgnoresNonSPFContent() {
        // A non-SPF TXT value must not be corrupted into a hybrid record.
        let merged = EmailSetupPlanner.mergedSPF(existing: "some-verification=abc", adding: "include:zoho.com")
        #expect(merged == "v=spf1 include:zoho.com ~all")
    }

    // MARK: - Existing-SPF reconciliation (wizard-facing)

    @Test func reconcilingExistingSPFLeavesPlanAloneWhenNoExistingRecord() {
        let plan = EmailSetupPlanner.dnsPlan(for: .fastmail, domain: "example.com", dmarcReportEmail: "o@example.com")
        let reconciled = EmailSetupPlanner.reconcilingExistingSPF(in: plan, existingSPFRecordContent: nil)
        #expect(reconciled == plan)
    }

    @Test func reconcilingExistingSPFMergesIntoAnotherProvidersRecord() {
        let plan = EmailSetupPlanner.dnsPlan(for: .icloudPlus, domain: "example.com", dmarcReportEmail: "o@example.com")
        let reconciled = EmailSetupPlanner.reconcilingExistingSPF(
            in: plan, existingSPFRecordContent: "v=spf1 include:_spf.mx.cloudflare.net ~all")
        let spf = reconciled.records.first { $0.type == "TXT" && $0.name == "@" }
        #expect(spf?.content == "v=spf1 include:icloud.com include:_spf.mx.cloudflare.net ~all")
        // Every other record (MX, provider values) is untouched.
        #expect(reconciled.records.filter { $0.type == "MX" } == plan.records.filter { $0.type == "MX" })
        #expect(reconciled.providerValues == plan.providerValues)
    }

    @Test func reconcilingExistingSPFIsIdempotentWhenIncludeAlreadyPresent() {
        let plan = EmailSetupPlanner.dnsPlan(for: .zohoMail, domain: "example.com", dmarcReportEmail: "o@example.com")
        let reconciled = EmailSetupPlanner.reconcilingExistingSPF(
            in: plan, existingSPFRecordContent: "v=spf1 include:zoho.com ~all")
        #expect(reconciled == plan)
    }

    // MARK: - Replacing the old SPF record (#2422)

    private func spfRecord(_ id: String, _ content: String) -> DNSRecord {
        DNSRecord(id: id, type: "TXT", name: "example.com", content: content, ttl: 1, proxied: false)
    }

    private func plan(_ provider: EmailSetupPlanner.Provider, zone: [DNSRecord]) -> EmailSetupPlanner.DNSPlan {
        let base = EmailSetupPlanner.dnsPlan(for: provider, domain: "example.com", dmarcReportEmail: "o@example.com")
        let reconciled = EmailSetupPlanner.reconcilingExistingSPF(in: base, existing: zone, domain: "example.com")
        return EmailSetupPlanner.removingExisting(zone, from: reconciled, domain: "example.com")
    }

    @Test func mergedSPFMarksTheOldRecordStale() {
        let old = spfRecord("old", "v=spf1 include:old.example ~all")
        let plan = plan(.icloudPlus, zone: [old])
        let spf = plan.records.filter { $0.type == "TXT" && $0.name == "@" }
        #expect(spf.map(\.content) == ["v=spf1 include:icloud.com include:old.example ~all"])
        #expect(plan.staleRecords == [old])
    }

    @Test func mergeReadsAQuotedSPFRecord() {
        // Cloudflare can return TXT content in quotes.
        let old = spfRecord("old", "\"v=spf1 include:old.example ~all\"")
        let plan = plan(.icloudPlus, zone: [old])
        let spf = plan.records.first { $0.type == "TXT" && $0.name == "@" }
        #expect(spf?.content == "v=spf1 include:icloud.com include:old.example ~all")
        #expect(plan.staleRecords == [old])
    }

    @Test func mergeJoinsAnSPFRecordSplitIntoSeveralStrings() {
        // A value over 255 characters comes back as several quoted strings that join with nothing
        // between them. Here the split falls inside a term.
        let old = spfRecord("old", "\"v=spf1 include:_spf.exam\" \"ple.com ip4:192.0.2.1 ~all\"")
        let plan = plan(.icloudPlus, zone: [old])
        let spf = plan.records.first { $0.type == "TXT" && $0.name == "@" }
        #expect(spf?.content == "v=spf1 include:icloud.com include:_spf.example.com ip4:192.0.2.1 ~all")
        #expect(plan.staleRecords == [old])
    }

    @Test func aSplitSPFRecordThatAlreadyHasTheProviderIsLeftAlone() {
        let current = spfRecord("cur", "\"v=spf1 include:iclo\" \"ud.com ~all\"")
        let plan = plan(.icloudPlus, zone: [current])
        #expect(plan.staleRecords.isEmpty)
        #expect(!plan.records.contains { $0.type == "TXT" && $0.name == "@" })
    }

    @Test func aRecordThatOnlyStartsLikeSPFIsNotTouched() {
        // `v=spf10` is not the SPF version tag, so this is some other TXT record.
        let other = spfRecord("other", "v=spf10 include:icloud.com ~all")
        let plan = plan(.icloudPlus, zone: [other])
        let spf = plan.records.first { $0.type == "TXT" && $0.name == "@" }
        #expect(spf?.content == "v=spf1 include:icloud.com ~all")
        #expect(plan.staleRecords.isEmpty)
    }

    @Test func aPastedSPFPolicyReplacesTheOldRecordToo() {
        // Apple Business has no SPF record of its own: the owner pastes one (#2381). The old
        // record here is long enough to come back as two strings, split inside a term.
        let old = spfRecord("old", "\"v=spf1 include:_spf.exam\" \"ple.com ~all\"")
        let pasted = EmailSetupPlanner.reconcilingPastedSPF(
            [.init(type: "TXT", name: "@", content: "v=spf1 include:icloud.com ~all")],
            existing: [old], domain: "example.com")
        #expect(pasted.map(\.content) == ["v=spf1 include:_spf.example.com include:icloud.com ~all"])
        let base = EmailSetupPlanner.dnsPlan(for: .appleBusiness, domain: "example.com", dmarcReportEmail: "o@example.com")
        let plan = EmailSetupPlanner.removingExisting([old], from: base.adding(pasted), domain: "example.com")
        #expect(plan.staleRecords == [old])
    }

    @Test func noStaleRecordWhenTheZoneHasNoSPF() {
        #expect(plan(.icloudPlus, zone: []).staleRecords.isEmpty)
    }

    @Test func noStaleRecordWhenTheSPFAlreadyHasTheProvider() {
        let current = spfRecord("cur", "v=spf1 include:icloud.com ~all")
        let plan = plan(.icloudPlus, zone: [current])
        #expect(plan.staleRecords.isEmpty)
        #expect(!plan.records.contains { $0.type == "TXT" && $0.name == "@" })
    }

    @Test func secondRunRemovesAnOldRecordLeftBehind() {
        // An earlier run added the merged record but could not remove the old one.
        let old = spfRecord("old", "v=spf1 include:old.example ~all")
        let merged = spfRecord("new", "v=spf1 include:icloud.com include:old.example ~all")
        for zone in [[old, merged], [merged, old]] {
            let plan = plan(.icloudPlus, zone: zone)
            #expect(!plan.records.contains { $0.type == "TXT" && $0.name == "@" })
            #expect(plan.staleRecords == [old])
        }
    }

    @Test func anSPFRecordThePlanDoesNotCoverIsKept() {
        // The plan's SPF was not merged with this record, so removing it would lose a sender.
        let other = spfRecord("other", "v=spf1 include:other.example ~all")
        let base = EmailSetupPlanner.dnsPlan(for: .icloudPlus, domain: "example.com", dmarcReportEmail: "o@example.com")
        let plan = EmailSetupPlanner.removingExisting([other], from: base, domain: "example.com")
        #expect(plan.staleRecords.isEmpty)
    }

    @Test func spfOnASubdomainIsNotStale() {
        let sub = DNSRecord(
            id: "sub", type: "TXT", name: "mail.example.com", content: "v=spf1 include:old.example ~all",
            ttl: 1, proxied: false)
        #expect(plan(.icloudPlus, zone: [sub]).staleRecords.isEmpty)
    }

    @Test func addingRecordsKeepsStaleRecords() {
        let old = spfRecord("old", "v=spf1 include:old.example ~all")
        let extra = EmailSetupPlanner.RecordTemplate(type: "TXT", name: "@", content: "verify=abc")
        #expect(plan(.icloudPlus, zone: [old]).adding([extra]).staleRecords == [old])
    }

    // MARK: - Owner-facing copy

    @Test func explanationsUseSkillLanguage() {
        #expect(EmailSetupPlanner.explanation(forRecordType: "MX")
            == "These tell the internet where to deliver your email.")
        #expect(EmailSetupPlanner.explanation(forRecordType: "TXT")
            == "This prevents scammers from sending fake email from your domain.")
        #expect(EmailSetupPlanner.explanation(forRecordType: "TXT", name: "_dmarc")
            == "This tells email providers what to do with messages that fail security checks.")
        #expect(EmailSetupPlanner.explanation(forRecordType: "CNAME")
            == "This adds a digital signature so email providers trust your messages.")
    }

    @Test func providerMetadataIsComplete() {
        for provider in EmailSetupPlanner.Provider.allCases {
            #expect(!provider.displayName.isEmpty)
            #expect(!provider.costSummary.isEmpty)
            #expect(!provider.spfInclude.isEmpty)
        }
    }
}
