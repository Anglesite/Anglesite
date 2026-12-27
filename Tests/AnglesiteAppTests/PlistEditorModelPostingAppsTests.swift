import Testing
import Foundation
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("PlistEditorModel setting for posting apps (#2686)")
@MainActor
struct PlistEditorModelPostingAppsTests {
    private func makeModel(siteConfig: String) throws -> PlistEditorModel {
        let sourceDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlistEditorModelPostingAppsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try siteConfig.write(to: sourceDir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        return PlistEditorModel(
            file: FileRef(url: sourceDir.appendingPathComponent("Info.plist"), group: .metadata, name: "Info.plist"),
            websiteTitle: "My Test Site",
            sourceDirectory: sourceDir
        )
    }

    private func siteConfig(of model: PlistEditorModel) throws -> String {
        try String(contentsOf: model.sourceDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
    }

    @Test("it is off until the owner turns it on, and each change goes to .site-config")
    func turnOnThenOff() throws {
        let model = try makeModel(siteConfig: "SITE_URL=https://example.com\n")
        defer { try? FileManager.default.removeItem(at: model.sourceDirectory) }
        #expect(!model.allowsMorePostingApps)

        model.setAllowsMorePostingApps(true)
        #expect(model.allowsMorePostingApps)
        let turnedOn = try siteConfig(of: model)
        #expect(turnedOn.hasPrefix("SITE_URL=https://example.com\nINDIEAUTH_BEARER_TOKENS_SINCE="))
        #expect(PostingAppAccess.bearerTokensSince(in: turnedOn) != nil)

        model.setAllowsMorePostingApps(false)
        #expect(!model.allowsMorePostingApps)
        #expect(try siteConfig(of: model) == "SITE_URL=https://example.com\n")
        #expect(model.postingAppsFailure == nil)
    }

    @Test("Mastodon apps only read until the owner lets them make changes")
    func mastodonApps() throws {
        let model = try makeModel(siteConfig: "SITE_URL=https://example.com\n")
        defer { try? FileManager.default.removeItem(at: model.sourceDirectory) }
        #expect(!model.allowsMastodonAppChanges)
        // No feature is on yet, so there is nothing to set.
        #expect(!model.mastodonAppsActive)

        model.setAllowsMastodonAppChanges(true)
        #expect(model.allowsMastodonAppChanges)
        #expect(MastodonAppAccess.writesSince(in: try siteConfig(of: model)) != nil)
        #expect(!model.allowsMorePostingApps)

        model.setAllowsMastodonAppChanges(false)
        #expect(!model.allowsMastodonAppChanges)
        #expect(try siteConfig(of: model) == "SITE_URL=https://example.com\n")
        #expect(model.mastodonAppsFailure == nil)
    }

    @Test("a file that can't be read is left alone, and the switch stays as it was")
    func unreadableFile() throws {
        let model = try makeModel(siteConfig: "")
        defer { try? FileManager.default.removeItem(at: model.sourceDirectory) }
        let file = model.sourceDirectory.appendingPathComponent(".site-config")
        let notText = Data([0xFF, 0xFE, 0xFF])
        try notText.write(to: file)

        model.setAllowsMorePostingApps(true)

        #expect(!model.allowsMorePostingApps)
        #expect(model.postingAppsFailure != nil)

        model.setAllowsMastodonAppChanges(true)
        #expect(!model.allowsMastodonAppChanges)
        #expect(model.mastodonAppsFailure != nil)
        #expect(try Data(contentsOf: file) == notText)
    }
}
