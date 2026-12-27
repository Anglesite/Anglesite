import Testing
@testable import AnglesiteCore

@Suite
struct CMSModeStatusTests {
    @Test("provisioned when activeWorkerIDs includes micropub")
    func provisionedWithMicropub() {
        var settings = SiteSettings()
        settings.activeWorkerIDs = ["indieauth", "micropub", "webmention"]
        #expect(CMSModeStatus.isProvisioned(settings: settings) == true)
    }

    @Test("provisioned when only a worker that needs micropub is on (#1237)")
    func provisionedThroughAnotherWorker() {
        #expect(CMSModeStatus.isProvisioned(settings: SiteSettings(activeWorkerIDs: ["atproto-oauth"])))
        #expect(!CMSModeStatus.isProvisioned(settings: SiteSettings(activeWorkerIDs: ["mastodon-api"])))
    }

    @Test("not provisioned when micropub isn't active")
    func notProvisionedWithoutMicropub() {
        var settings = SiteSettings()
        settings.activeWorkerIDs = ["webmention"]
        #expect(CMSModeStatus.isProvisioned(settings: settings) == false)
    }

    @Test("not provisioned with no active workers at all")
    func notProvisionedEmpty() {
        #expect(CMSModeStatus.isProvisioned(settings: SiteSettings()) == false)
    }
}
