import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// Every website setting the build reads is committed right after it's saved, because a publish
/// builds only committed work (#2630). Redirects, licensing and campaign links have their own
/// tests next to their other cases (#1874).
@Suite("PlistEditorModel commits saved settings (#2630)")
@MainActor
struct PlistEditorModelCommitsTests {
    private static let emptyPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict/></plist>
        """

    private actor Spy {
        private(set) var commits: [[String]] = []
        func record(_ paths: [String]) { commits.append(paths) }
    }

    private func makeModel(_ spy: Spy) async throws -> PlistEditorModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlistEditorModelCommitsTests-\(UUID().uuidString)")
        let layoutURL = directory.appendingPathComponent(WebsiteAnalyticsAsset.layoutRelativePath)
        try FileManager.default.createDirectory(
            at: layoutURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "<html><head></head><body><slot /></body></html>\n".write(to: layoutURL, atomically: true, encoding: .utf8)
        let plistURL = directory.appendingPathComponent("Info.plist")
        try Self.emptyPlist.write(to: plistURL, atomically: true, encoding: .utf8)
        let model = PlistEditorModel(
            file: FileRef(url: plistURL, group: .metadata, name: "Info.plist"),
            websiteTitle: "Test Site", sourceDirectory: directory,
            commitSettings: { _, paths, _ in
                await spy.record(paths)
                return "deadbeef"
            })
        await model.load()
        return model
    }

    @Test("the language")
    func language() async throws {
        let spy = Spy()
        let model = try await makeModel(spy)
        model.langSettings = .init(lang: "es")
        await model.saveAllDirty()
        #expect(await spy.commits == [[".site-config"]])
    }

    @Test("email protection")
    func mtaSts() async throws {
        let spy = Spy()
        let model = try await makeModel(spy)
        model.mtaStsSettings = .init(
            mode: .testing, domain: "example.com", mxHosts: "mx.example.com", reportMailbox: "reports@example.com")
        await model.saveAllDirty()
        #expect(await spy.commits == [[".site-config"]])
    }

    @Test("the security contact")
    func securityContact() async throws {
        let spy = Spy()
        let model = try await makeModel(spy)
        model.securityReportingSettings = .init(contacts: "a@example.com", mode: .generated)
        #expect(await model.saveSecurityReporting())
        #expect(await spy.commits == [[".site-config"]])
    }

    @Test("analytics, with the layout it changes")
    func analytics() async throws {
        let spy = Spy()
        let model = try await makeModel(spy)
        model.analyticsSettings.cloudflareToken = "abc123"
        #expect(await model.saveAnalytics())
        #expect(await spy.commits == [[WebsiteAnalyticsAsset.layoutRelativePath, ".site-config"]])
    }

    @Test("typography; leaving the editor waits for its commit")
    func typography() async throws {
        let spy = Spy()
        let model = try await makeModel(spy)
        model.setTypographyEnabled(false)
        model.setTypographyEnabled(true)
        _ = await model.flushBeforeLeaving()
        #expect(await spy.commits == [["anglesite.json"], ["anglesite.json"]])
    }

    @Test("nothing is committed when nothing changed")
    func unchanged() async throws {
        let spy = Spy()
        let model = try await makeModel(spy)
        await model.saveAllDirty()
        #expect(await spy.commits.isEmpty)
    }
}
