import Foundation
import Testing
@testable import AnglesiteCore

/// #2312: the setup task list's statuses come from the site's real state.
@Suite struct SiteSetupTasksTests {
    typealias Facts = SiteSetupTasks.Facts

    static let published = SiteSettings.LastPublished(
        url: URL(string: "https://example.com/")!, date: Date(timeIntervalSince1970: 1_000))
    static let publishedAtWorkersDev = SiteSettings.LastPublished(
        url: URL(string: "https://my-site.someone.workers.dev/")!, date: Date(timeIntervalSince1970: 1_000))

    static func emailRecord(_ type: String, _ name: String, provider: String = "google-workspace") -> DomainConfig.DNSRecord {
        DomainConfig.DNSRecord(type: type, name: name, content: "x", purpose: "email:\(provider)")
    }

    @Test func aNewSiteHasNothingStartedAndEmailWaitsForAnAddress() {
        let statuses = SiteSetupTasks.statuses(facts: Facts())
        #expect(statuses.map(\.task) == [.hosting, .address, .email])
        #expect(statuses.map(\.status) == [.notStarted, .notStarted, .cannotStart(.needsAddress)])
    }

    // MARK: Hosting

    @Test func hostingIsDoneAfterAPublish() {
        #expect(SiteSetupTasks.status(of: .hosting, facts: Facts(lastPublished: Self.publishedAtWorkersDev)) == .done)
    }

    @Test func hostingIsDoneForASitePublishedBeforeTheRecordExisted() {
        #expect(SiteSetupTasks.status(of: .hosting, facts: Facts(hasPublishedBefore: true)) == .done)
    }

    @Test func hostingIsInProgressWhilePublishing() {
        #expect(SiteSetupTasks.status(of: .hosting, facts: Facts(isPublishing: true)) == .inProgress(.publishing))
    }

    // MARK: Address

    @Test func addressIsInProgressUntilTheSiteIsLiveThere() {
        let chosen = Facts(lastPublished: Self.publishedAtWorkersDev, hostname: "example.com")
        #expect(SiteSetupTasks.status(of: .address, facts: chosen) == .inProgress(.addressNotLiveYet))
        let unpublished = Facts(hostname: "example.com")
        #expect(SiteSetupTasks.status(of: .address, facts: unpublished) == .inProgress(.addressNotLiveYet))
    }

    @Test(arguments: ["example.com", "EXAMPLE.com.", " example.com "])
    func addressIsDoneWhenTheLastPublishWentLiveThere(hostname: String) {
        #expect(SiteSetupTasks.status(of: .address, facts: Facts(lastPublished: Self.published, hostname: hostname)) == .done)
    }

    @Test func addressCountsTheWwwHost() {
        let www = SiteSettings.LastPublished(url: URL(string: "https://www.example.com/")!, date: .now)
        #expect(SiteSetupTasks.status(of: .address, facts: Facts(lastPublished: www, hostname: "example.com")) == .done)
    }

    // MARK: Email

    @Test func emailCanStartOnceAnAddressIsChosen() {
        #expect(SiteSetupTasks.status(of: .email, facts: Facts(hostname: "example.com")) == .notStarted)
    }

    @Test func emailWithoutItsMailRecordsIsInProgress() {
        let facts = Facts(hostname: "example.com", emailProvider: "google-workspace")
        #expect(SiteSetupTasks.status(of: .email, facts: facts) == .inProgress(.emailRecordsMissing))
    }

    @Test func emailWithoutTheProvidersSignatureIsInProgress() {
        let facts = Facts(
            hostname: "example.com", emailProvider: "google-workspace",
            managedRecords: [Self.emailRecord("MX", "@"), Self.emailRecord("TXT", "@")])
        #expect(SiteSetupTasks.status(of: .email, facts: facts) == .inProgress(.emailSignatureMissing))
    }

    @Test func emailWithMailAndSignatureRecordsIsDone() {
        let facts = Facts(
            hostname: "example.com", emailProvider: "google-workspace",
            managedRecords: [Self.emailRecord("MX", "@"), Self.emailRecord("TXT", "google._domainkey")])
        #expect(SiteSetupTasks.status(of: .email, facts: facts) == .done)
    }

    @Test func forwardingThatWaitsForTheMailboxIsInProgress() throws {
        let request = try EmailForwardingSetup.request(
            name: "hello", domain: "example.com", destination: "me@icloud.com").get()
        let config = DomainConfig(domain: .init(hostname: "example.com"))
        let waiting = Facts(settings: SiteSettings(pendingEmailForwarding: request), config: config, isPublishing: false)
        #expect(SiteSetupTasks.status(of: .email, facts: waiting) == .inProgress(.emailMailboxNotConfirmed))
    }

    @Test func forwardingIsDoneWithNoRecordsOfAnglesites() {
        // Cloudflare adds the mail servers itself, so none are in `managedRecords`.
        let facts = Facts(hostname: "example.com", emailProvider: EmailForwardingSetup.providerID)
        #expect(SiteSetupTasks.status(of: .email, facts: facts) == .done)
    }

    @Test func fastmailIsDoneWithTheRecordsAnglesiteAdds() {
        let plan = EmailSetupPlanner.dnsPlan(for: .fastmail, domain: "example.com", dmarcReportEmail: "a@example.com")
        let records = plan.records.map {
            DomainConfig.DNSRecord(type: $0.type, name: $0.name, content: $0.content, purpose: "email:fastmail")
        }
        let facts = Facts(hostname: "example.com", emailProvider: "fastmail", managedRecords: records)
        #expect(SiteSetupTasks.status(of: .email, facts: facts) == .done)
    }

    @Test func fastmailMissingASignatureIsARecordThatFailedToAdd() {
        let facts = Facts(
            hostname: "example.com", emailProvider: "fastmail",
            managedRecords: [Self.emailRecord("MX", "@", provider: "fastmail")])
        #expect(SiteSetupTasks.status(of: .email, facts: facts) == .inProgress(.emailRecordsMissing))
    }

    @Test func recordsForOtherPurposesDontCount() {
        let facts = Facts(
            hostname: "example.com", emailProvider: "google-workspace",
            managedRecords: [DomainConfig.DNSRecord(type: "MX", name: "@", content: ".", purpose: DomainRecordPurpose.Security.nullMX)])
        #expect(SiteSetupTasks.status(of: .email, facts: facts) == .inProgress(.emailRecordsMissing))
    }

    @Test func anEarlierProvidersRecordsDontCountAfterASwitch() {
        // Fastmail first (all its records added), then Google: only Google's MX was added so far.
        let plan = EmailSetupPlanner.dnsPlan(for: .fastmail, domain: "example.com", dmarcReportEmail: "a@example.com")
        let fastmail = plan.records.map {
            DomainConfig.DNSRecord(type: $0.type, name: $0.name, content: $0.content, purpose: "email:fastmail")
        }
        let facts = Facts(
            hostname: "example.com", emailProvider: "google-workspace",
            managedRecords: fastmail + [Self.emailRecord("MX", "@")])
        #expect(SiteSetupTasks.status(of: .email, facts: facts) == .inProgress(.emailSignatureMissing))
    }

    @Test func theMTASTSRecordIsNotAMailRecord() {
        let facts = Facts(
            hostname: "example.com", emailProvider: "google-workspace",
            managedRecords: [DomainConfig.DNSRecord(type: "MX", name: "@", content: ".", purpose: DomainRecordPurpose.Email.mtaSTS)])
        #expect(SiteSetupTasks.status(of: .email, facts: facts) == .inProgress(.emailRecordsMissing))
    }

    @Test func factsFromStoresTreatAMissingStoreAsEmpty() {
        #expect(Facts(settings: nil, config: nil, isPublishing: false) == Facts())
        var settings = SiteSettings()
        settings.lastPublished = Self.published
        settings.workerDeployed = true
        var config = DomainConfig()
        config.domain = DomainConfig.Domain(hostname: "example.com")
        config.email = DomainConfig.Email(provider: "fastmail", dmarcReportEmail: "a@example.com")
        let facts = Facts(settings: settings, config: config, isPublishing: true)
        #expect(facts == Facts(
            lastPublished: Self.published, hasPublishedBefore: true, isPublishing: true,
            hostname: "example.com", emailProvider: "fastmail"))
    }
}
