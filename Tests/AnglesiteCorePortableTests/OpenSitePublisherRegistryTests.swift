import Foundation
import Testing
@testable import AnglesiteCore

/// A publish or a site check from Siri, Shortcuts or AppleScript runs in the site's open window (#2616).
@Suite("OpenSitePublisherRegistry (#2616)")
struct OpenSitePublisherRegistryTests {
    private static let url = URL(string: "https://bakery.example")!

    private func operations(_ registry: OpenSitePublisherRegistry) -> SiteOperations {
        SiteOperations(
            store: SiteStore(persistenceURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("OpenSitePublisherRegistryTests-\(UUID().uuidString).json")),
            openSites: registry)
    }

    private let site = SiteStore.Site(
        id: "s1", name: "Bakery", packageURL: URL(fileURLWithPath: "/tmp/no-such-site.anglesite", isDirectory: true),
        isValid: true, missingSentinels: [])

    @Test("an open site is published by its window, which gets the caller's progress handler")
    func openSite() async {
        let registry = OpenSitePublisherRegistry()
        _ = registry.register({ onProgress in
            onProgress?(.deployBuilding)
            return .succeeded(url: Self.url, duration: 1)
        }, for: "s1")
        await confirmation("progress") { reported in
            let result = await operations(registry).deploy(site: site, onProgress: { _ in reported() })
            #expect(result == .succeeded(url: Self.url, duration: 1))
        }
    }

    @Test("a site that isn't open says what to do, and nothing about the runtime")
    func siteNotOpen() async {
        let registry = OpenSitePublisherRegistry()
        _ = registry.register({ _ in .succeeded(url: Self.url, duration: 1) }, for: "another site")
        let result = await operations(registry).deploy(site: site)
        #expect(SiteOperations.dialog(forDeploy: result)
            == "Publishing failed: Bakery isn't open. Open it in Anglesite, wait for its preview to appear, then publish again.")
    }

    @Test("an open site is checked by its window; a site that isn't open says what to do")
    func check() async {
        let report = AuditReport(findings: [], runnersExecuted: [], runnersSkipped: [])
        let registry = OpenSitePublisherRegistry()
        let registration = registry.register(
            { _ in nil }, checker: { _ in .succeeded(report: report, duration: 1) }, for: "s1")
        #expect(await operations(registry).audit(site: site) == .succeeded(report: report, duration: 1))

        registry.unregister(registration)
        #expect(SiteOperations.dialog(forAudit: await operations(registry).audit(site: site))
            == "Anglesite couldn't check this site: Bakery isn't open. Open it in Anglesite, wait for its preview to appear, then check it again.")
    }

    @Test("a window that no longer shows the site counts as not open")
    func windowShowsAnotherSite() async {
        let registry = OpenSitePublisherRegistry()
        _ = registry.register({ _ in nil }, for: "s1")
        let result = await operations(registry).deploy(site: site)
        #expect(result == .failed(reason: SiteOperations.siteNotOpenReason(siteName: "Bakery", next: "publish again"), exitCode: nil))
    }

    @Test("a window that closes late doesn't remove a newer window's publisher")
    func unregister() async {
        let registry = OpenSitePublisherRegistry()
        let first = registry.register({ _ in .failed(reason: "first", exitCode: nil) }, for: "s1")
        let second = registry.register({ _ in .failed(reason: "second", exitCode: nil) }, for: "s1")
        registry.unregister(first)
        #expect(await registry.publish(siteID: "s1", onProgress: nil) == .failed(reason: "second", exitCode: nil))
        registry.unregister(second)
        #expect(await registry.publish(siteID: "s1", onProgress: nil) == nil)
    }
}
