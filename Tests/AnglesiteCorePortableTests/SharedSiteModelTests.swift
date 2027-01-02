@testable import AnglesiteCore
import AnglesiteSiteModel
import AnglesiteTestSupport
import Foundation
import Testing

/// Which sites get changes from a team. The updates themselves are in `SharedSiteUpdaterTests`.
@Suite("SharedSiteModel")
@MainActor
struct SharedSiteModelTests {
    @Test("only a site with a team shows a team, and a wake of the computer gets the changes")
    func start() async throws {
        let root = try makeTempDir(prefix: "shared-site-model")
        defer { try? FileManager.default.removeItem(at: root) }
        let (package, _) = try AnglesitePackage.createSkeleton(at: root.appendingPathComponent("Team.anglesite"), displayName: "Team")
        var wake: (@MainActor @Sendable () -> Void)?
        let model = SharedSiteModel(publish: SharedSitePublishModel(fallbackMessage: { _ in "Changed" }), observeWake: {
            wake = $0
            return { wake = nil }
        })
        func start() { model.start(siteID: "team", package: package, templateDirectory: nil, isEditing: { false }, didChange: { _ in }) }

        start()
        #expect(model.status == nil && wake == nil)

        try FileManager.default.createDirectory(at: package.configURL, withIntermediateDirectories: true)
        try Data("{\"open\": {}}".utf8).write(to: package.configURL.appendingPathComponent("shared-site.json"))
        start()
        #expect(model.status != nil && wake != nil)
        // It has no shared copy to read, which is a problem to show and not a crash.
        try await waitUntil("the first check ends") { model.status?.problem != nil }

        await model.publish.open()
        #expect(model.publish.sheetPresented && model.publish.phase == .nothingToSend)
        model.publish.publish()
        #expect(model.publish.isRunning)
        try await waitUntil("the publish ends") { !model.publish.isRunning }
        guard case .failed(.notSent(let reason)) = model.publish.phase else {
            Issue.record("\(model.publish.phase)")
            return
        }
        #expect(!reason.isEmpty && model.publish.sheetPresented)

        model.stop()
        #expect(model.status == nil && !model.publish.sheetPresented && wake == nil)
    }
}

#if !canImport(Darwin)
/// On a Mac, only the system knows what is in iCloud Drive.
@Suite("CloudFolder")
struct CloudFolderTests {
    @Test("a folder in one of the OneDrive folders counts, and one next to it doesn't")
    func oneDrive() {
        let environment = ["OneDrive": "", "OneDriveCommercial": "/home/ana/OneDrive - Club"]
        func isCloud(_ path: String) -> Bool { CloudFolder.contains(URL(fileURLWithPath: path), environment: environment) }
        #expect(isCloud("/home/ana/onedrive - club/Sites") && isCloud("/home/ana/OneDrive - Club"))
        #expect(!isCloud("/home/ana/Sites") && !isCloud("/home/ana/OneDrive - Club 2"))
    }
}
#endif
