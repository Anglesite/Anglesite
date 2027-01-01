import AnglesiteCore
import AnglesiteSiteModel
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteAppCore

/// Which sites get changes from a team. The updates themselves are in `SharedSiteUpdaterTests`.
@Suite("SharedSiteModel")
@MainActor
struct SharedSiteModelTests {
    @Test("only a site with a team shows a team, and only with the hidden setting")
    func start() async throws {
        let root = try makeTempDir(prefix: "shared-site-model")
        defer { try? FileManager.default.removeItem(at: root) }
        let (package, _) = try AnglesitePackage.createSkeleton(at: root.appendingPathComponent("Team.anglesite"), displayName: "Team")
        let site = CurrentSite(SiteStore.Site(id: "team", name: "Team", packageURL: package.url, isValid: true, missingSentinels: []))
        let model = SharedSiteModel()

        model.start(for: site, isEnabled: true, isEditing: { false }, didChange: { _ in })
        #expect(model.status == nil)

        try FileManager.default.createDirectory(at: package.configURL, withIntermediateDirectories: true)
        try Data("{\"open\": {}}".utf8).write(to: package.configURL.appendingPathComponent("shared-site.json"))
        model.start(for: site, isEnabled: false, isEditing: { false }, didChange: { _ in })
        #expect(model.status == nil)

        model.start(for: site, isEnabled: true, isEditing: { false }, didChange: { _ in })
        #expect(model.status != nil)
        // It has no shared copy to read, which is a problem to show and not a crash.
        try await waitUntil("the first check ends") { model.status?.problem != nil }

        await model.publish.open()
        #expect(model.publish.sheetPresented && model.publish.phase == .nothingToSend)
        model.publish.publish()
        #expect(model.publish.isRunning)
        try await waitUntil("the publish ends") { !model.publish.isRunning }
        guard case .failed(let failure) = model.publish.phase else {
            Issue.record("\(model.publish.phase)")
            return
        }
        #expect(failure.detail != nil && model.publish.sheetPresented)

        model.stop()
        #expect(model.status == nil && !model.publish.sheetPresented)
    }
}
